// Golden path — Go / Echo v5 (B153; deep contract v2, B264). Runnable, ephemeral, extendable.
//
// The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in Echo's own idiom; the framework-neutral half is the shared
// module (weyland.lab/golden/shared):
//
//	C1 routing      GET /items?limit&offset, GET /items/:id, POST /items
//	C2 validation   c.Bind + c.Validate (e.Validator = validator/v10 via shared/bind); bad body/query/id/JSON -> 422
//	C3 errors       handlers return errors; one middleware writes the envelope (and recovers a panic); the
//	                router's ErrNotFound/ErrMethodNotAllowed arrive there too; HTTPErrorHandler is the last resort
//	C4 middleware   echo.MiddlewareFunc: X-Request-ID + one JSON access-log line per request
//	C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by c.RouteInfo().Path
//	C6 config       shared.SettingsFrom: an empty GOLDEN_GREETING stops startup
//	C7 DI           newApp(appOptions) closes over the store and settings
//	C8 lifecycle    shared.Serve (Echo is an http.Handler): open the store, flip /ready; SIGTERM drains, then closes
//	C9 tests        httptest, one per row (the shared contract harness)
//	C10 OpenAPI     skipped: Echo produces no native document
//	C11 tracing     a server span per request named with the route template, when OTEL_EXPORTER_OTLP_ENDPOINT is set
//
// Scaffold FROM it: scripts/new-service.sh go/echo <your-service>.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/signal"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/labstack/echo/v5"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/otel/trace"

	"weyland.lab/golden/shared"
	"weyland.lab/golden/shared/bind"
)

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const serviceName = "golden-go-echo"

type appOptions struct {
	settings   shared.Settings
	store      shared.ItemStore
	log        func(string)
	tracing    trace.TracerProvider
	ready      *atomic.Bool
	testRoutes bool
	slow       func() // the drain test's in-flight request
}

func rid(c *echo.Context) string { s, _ := c.Get("rid").(string); return s }

// route is the matched template in the contract's form ("" when the router matched nothing).
func route(c *echo.Context) string { return shared.Template(c.RouteInfo().Path) }

func status(c *echo.Context) int {
	if r, err := echo.UnwrapResponse(c.Response()); err == nil && r.Status != 0 {
		return r.Status
	}
	return http.StatusOK
}

// apiError is the envelope an error becomes: ours as-is, the router's 404/405 by status, anything else a 500.
func apiError(err error, log func(string), requestID string) *shared.APIError {
	var api *shared.APIError
	if errors.As(err, &api) {
		return api
	}
	switch echo.StatusCode(err) {
	case http.StatusNotFound:
		return shared.NotFound("no route matches")
	case http.StatusMethodNotAllowed:
		return &shared.APIError{Status: 405, Code: "method_not_allowed", Message: "method not allowed"}
	}
	log(shared.ErrorLine(requestID, err))
	return shared.Internal() // the detail goes to the log, never to the client
}

func newApp(o appOptions) *echo.Echo {
	metrics := shared.NewMetrics()
	e := echo.New()
	e.Validator = bind.New()
	e.HTTPErrorHandler = func(c *echo.Context, err error) { // only what escapes the middleware below
		api := apiError(err, o.log, rid(c))
		_ = c.JSON(api.Status, shared.Envelope(api, rid(c)))
	}

	// C4 + C5: the request id first, so everything after (and every response) carries it
	e.Use(func(next echo.HandlerFunc) echo.HandlerFunc {
		return func(c *echo.Context) error {
			start := time.Now()
			id := shared.RequestID(c.Request().Header.Get(shared.RequestIDHeader))
			c.Set("rid", id)
			c.Response().Header().Set(shared.RequestIDHeader, id)
			err := next(c)
			d := time.Since(start)
			metrics.Observe(route(c), status(c), d)
			o.log(shared.AccessLine(c.Request().Method, c.Request().URL.Path, status(c), id, d))
			return err
		}
	})
	// C11
	if o.tracing != nil {
		e.Use(func(next echo.HandlerFunc) echo.HandlerFunc {
			return func(c *echo.Context) error {
				ctx, span := shared.StartServerSpan(c.Request().Context(), o.tracing, c.Request().Method, route(c))
				defer span.End()
				c.SetRequest(c.Request().WithContext(ctx))
				return next(c)
			}
		})
	}
	// C3: every error, the router's included, becomes the envelope here, so the access log sees its status
	e.Use(func(next echo.HandlerFunc) echo.HandlerFunc {
		return func(c *echo.Context) (err error) {
			defer func() {
				if p := recover(); p != nil {
					err = c.JSON(500, shared.Envelope(apiError(fmt.Errorf("panic: %v", p), o.log, rid(c)), rid(c)))
				}
			}()
			if herr := next(c); herr != nil {
				api := apiError(herr, o.log, rid(c))
				return c.JSON(api.Status, shared.Envelope(api, rid(c)))
			}
			return nil
		}
	})

	e.GET("/health", func(c *echo.Context) error { return c.JSON(200, map[string]string{"status": "ok"}) })
	e.GET("/ready", func(c *echo.Context) error {
		if !o.ready.Load() {
			return shared.NotReady()
		}
		return c.JSON(200, map[string]string{"status": "ready"})
	})
	e.GET("/hello", func(c *echo.Context) error {
		metrics.Hello.Inc()
		return c.JSON(200, map[string]string{"service": serviceName, "message": o.settings.Greeting})
	})
	e.GET("/metrics", echo.WrapHandler(promhttp.HandlerFor(metrics.Registry, promhttp.HandlerOpts{})))

	e.GET("/items", func(c *echo.Context) error {
		q := c.Request().URL.Query()
		limit, bad := shared.IntParam("limit", q.Get("limit"), q.Has("limit"), 20, 1, 100)
		if bad != nil {
			return bad
		}
		offset, bad := shared.IntParam("offset", q.Get("offset"), q.Has("offset"), 0, 0, 1<<31-1)
		if bad != nil {
			return bad
		}
		items, err := o.store.List(c.Request().Context(), limit, offset)
		if err != nil {
			return err
		}
		return c.JSON(200, shared.Page(items, limit, offset))
	})
	e.GET("/items/:id", func(c *echo.Context) error {
		id, bad := shared.ItemID(c.Param("id"))
		if bad != nil {
			return bad
		}
		it, ok, err := o.store.Get(c.Request().Context(), id)
		if err != nil {
			return err
		}
		if !ok {
			return shared.NotFound(fmt.Sprintf("item %d not found", id))
		}
		return c.JSON(200, it)
	})
	e.POST("/items", func(c *echo.Context) error {
		var in bind.ItemIn
		if err := c.Bind(&in); err != nil {
			return bind.Error(err)
		}
		if err := c.Validate(&in); err != nil {
			return bind.Error(err)
		}
		name, tags := in.Values()
		it, err := o.store.Create(c.Request().Context(), name, tags)
		if err != nil {
			return err
		}
		return c.JSON(201, it)
	})
	if o.testRoutes {
		e.GET("/boom", func(*echo.Context) error { return errors.New("secret detail") })
		e.GET("/panic", func(*echo.Context) error { panic("deliberate") })
		e.GET("/slow", func(c *echo.Context) error {
			if o.slow != nil {
				o.slow()
			}
			return c.JSON(200, map[string]bool{"done": true})
		})
	}
	return e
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
