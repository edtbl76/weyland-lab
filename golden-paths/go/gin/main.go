// Golden path — Go / Gin (B153; deep contract v2, B264). Runnable, ephemeral, extendable.
//
// The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in Gin's own idiom; the framework-neutral half is the shared
// module (weyland.lab/golden/shared):
//
//	C1 routing      GET /items?limit&offset, GET /items/:id, POST /items
//	C2 validation   binding tags (Gin's validator/v10) on shared/bind.ItemIn; a bad body, query, id or JSON is a 422
//	C3 errors       one envelope from an error middleware over c.Errors (and recovered panics); NoRoute is the 404
//	C4 middleware   gin.HandlerFunc: X-Request-ID + one JSON access-log line per request
//	C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by c.FullPath()
//	C6 config       shared.SettingsFrom: an empty GOLDEN_GREETING stops startup
//	C7 DI           a handler struct: newApp(appOptions) closes over the store and settings
//	C8 lifecycle    shared.Serve: listen, open the store, flip /ready; SIGTERM drains (Shutdown), then closes it
//	C9 tests        httptest, one per row (the shared contract harness)
//	C10 OpenAPI     skipped: Gin produces no native document
//	C11 tracing     a server span per request named with c.FullPath(), when OTEL_EXPORTER_OTLP_ENDPOINT is set
//
// Scaffold FROM it: scripts/new-service.sh go/gin <your-service>.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/gin-gonic/gin/binding"
	"github.com/go-playground/validator/v10"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/otel/trace"

	"weyland.lab/golden/shared"
	"weyland.lab/golden/shared/bind"
)

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const serviceName = "golden-go-gin"

type appOptions struct {
	settings   shared.Settings
	store      shared.ItemStore
	log        func(string)
	tracing    trace.TracerProvider
	ready      *atomic.Bool
	testRoutes bool
	slow       func() // the drain test's in-flight request
}

// route is the matched template in the contract's form (/items/{id}; Gin writes /items/:id).
func route(c *gin.Context) string { return shared.Template(c.FullPath()) }

// C2: Gin's bundled validator names a failed field by its JSON name.
func init() {
	gin.SetMode(gin.ReleaseMode)
	if v, ok := binding.Validator.Engine().(*validator.Validate); ok {
		bind.JSONNames(v)
	}
}

func newApp(o appOptions) *gin.Engine {
	metrics := shared.NewMetrics()
	r := gin.New()

	// C4: the request id first, so everything after (and every response) carries it
	r.Use(func(c *gin.Context) {
		rid := shared.RequestID(c.GetHeader(shared.RequestIDHeader))
		c.Set("rid", rid)
		c.Header(shared.RequestIDHeader, rid)
		c.Next()
	})
	// C11
	if o.tracing != nil {
		r.Use(func(c *gin.Context) {
			ctx, span := shared.StartServerSpan(c.Request.Context(), o.tracing, c.Request.Method, route(c))
			defer span.End()
			c.Request = c.Request.WithContext(ctx)
			c.Next()
		})
	}
	// C4 + C5
	r.Use(func(c *gin.Context) {
		start := time.Now()
		c.Next()
		d := time.Since(start)
		metrics.Observe(route(c), c.Writer.Status(), d)
		o.log(shared.AccessLine(c.Request.Method, c.Request.URL.Path, c.Writer.Status(), c.GetString("rid"), d))
	})
	// C3: the envelope for every error a handler recorded, and for a panic
	r.Use(func(c *gin.Context) {
		defer func() {
			if p := recover(); p != nil {
				o.log(shared.ErrorLine(c.GetString("rid"), fmt.Errorf("panic: %v", p)))
				c.AbortWithStatusJSON(500, shared.Envelope(shared.Internal(), c.GetString("rid")))
			}
		}()
		c.Next()
		if len(c.Errors) == 0 {
			return
		}
		var api *shared.APIError
		if err := c.Errors.Last().Err; !errors.As(err, &api) {
			o.log(shared.ErrorLine(c.GetString("rid"), err))
			api = shared.Internal() // the detail goes to the log, never to the client
		}
		c.JSON(api.Status, shared.Envelope(api, c.GetString("rid")))
	})
	fail := func(c *gin.Context, err error) { _ = c.Error(err); c.Abort() }

	r.NoRoute(func(c *gin.Context) {
		fail(c, shared.NotFound("no route for "+c.Request.Method+" "+c.Request.URL.Path))
	})
	r.GET("/health", func(c *gin.Context) { c.JSON(200, gin.H{"status": "ok"}) })
	r.GET("/ready", func(c *gin.Context) {
		if !o.ready.Load() {
			fail(c, shared.NotReady())
			return
		}
		c.JSON(200, gin.H{"status": "ready"})
	})
	r.GET("/hello", func(c *gin.Context) {
		metrics.Hello.Inc()
		c.JSON(200, gin.H{"service": serviceName, "message": o.settings.Greeting})
	})
	r.GET("/metrics", gin.WrapH(promhttp.HandlerFor(metrics.Registry, promhttp.HandlerOpts{})))

	r.GET("/items", func(c *gin.Context) {
		lraw, lok := c.GetQuery("limit")
		limit, err := shared.IntParam("limit", lraw, lok, 20, 1, 100)
		if err != nil {
			fail(c, err)
			return
		}
		oraw, ook := c.GetQuery("offset")
		offset, err := shared.IntParam("offset", oraw, ook, 0, 0, 1<<31-1)
		if err != nil {
			fail(c, err)
			return
		}
		items, serr := o.store.List(c.Request.Context(), limit, offset)
		if serr != nil {
			fail(c, serr)
			return
		}
		c.JSON(200, shared.Page(items, limit, offset))
	})
	r.GET("/items/:id", func(c *gin.Context) {
		id, err := shared.ItemID(c.Param("id"))
		if err != nil {
			fail(c, err)
			return
		}
		it, ok, serr := o.store.Get(c.Request.Context(), id)
		if serr != nil {
			fail(c, serr)
			return
		}
		if !ok {
			fail(c, shared.NotFound(fmt.Sprintf("item %d not found", id)))
			return
		}
		c.JSON(200, it)
	})
	r.POST("/items", func(c *gin.Context) {
		var in bind.ItemIn
		if err := c.ShouldBindJSON(&in); err != nil {
			fail(c, bind.Error(err))
			return
		}
		name, tags := in.Values()
		it, err := o.store.Create(c.Request.Context(), name, tags)
		if err != nil {
			fail(c, err)
			return
		}
		c.JSON(201, it)
	})
	if o.testRoutes {
		r.GET("/boom", func(c *gin.Context) { fail(c, errors.New("secret detail")) })
		r.GET("/panic", func(*gin.Context) { panic("deliberate") })
		r.GET("/slow", func(c *gin.Context) {
			if o.slow != nil {
				o.slow()
			}
			c.JSON(200, gin.H{"done": true})
		})
	}
	return r
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	code := run(ctx, shared.Env, os.Stdout, os.Stderr)
	stop()
	os.Exit(code)
}

// run is the whole service: validated settings (C6), the store (C7), tracing (C11), then serve until ctx ends (C8:
// SIGTERM). 0 on a clean stop, 1 on any failure, said on stderr. main wraps it; the tests run it for real.
func run(ctx context.Context, env func(string) (string, bool), stdout, stderr io.Writer) int {
	fail := func(err error) int { fmt.Fprintln(stderr, serviceName+" failed to start:", err); return 1 }
	settings, err := shared.SettingsFrom(env)
	if err != nil {
		return fail(err)
	}
	store, err := shared.StoreFromEnv(env)
	if err != nil {
		return fail(err)
	}
	tp, err := shared.TracingFrom(env, serviceName)
	if err != nil {
		return fail(err)
	}
	opts := appOptions{settings: settings, store: store, log: func(l string) { fmt.Fprintln(stdout, l) }, ready: &atomic.Bool{}}
	if tp != nil {
		opts.tracing = tp
		defer func() { _ = tp.Shutdown(context.Background()) }()
	}
	port, _ := env("PORT")
	if port == "" {
		port = "8080"
	}
	ln, err := net.Listen("tcp", ":"+port)
	if err != nil {
		return fail(err)
	}
	fmt.Fprintf(stdout, `{"event":"started","service":%q,"addr":%q}`+"\n", serviceName, ln.Addr().String())
	if err := shared.Serve(ctx, ln, newApp(opts), store, opts.ready, 20*time.Second); err != nil {
		fmt.Fprintln(stderr, serviceName+":", err)
		return 1
	}
	return 0
}
