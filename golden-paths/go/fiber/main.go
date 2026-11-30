// Golden path — Go / Fiber v2 (B153; deep contract v2, B264). Fiber runs on fasthttp, not net/http, so its tests
// drive it with app.Test and its drain is Fiber's own. Runnable, ephemeral, extendable.
//
// The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in Fiber's own idiom; the framework-neutral half is the shared
// module (weyland.lab/golden/shared):
//
//	C1 routing      GET /items?limit&offset, GET /items/:id, POST /items
//	C2 validation   c.BodyParser + validator/v10 (shared/bind; Fiber has none built in): bad body/query/id/JSON -> 422
//	C3 errors       handlers return errors; one middleware writes the envelope (and recovers a panic); the router's
//	                fiber.ErrNotFound arrives there too; Config.ErrorHandler is the last resort
//	C4 middleware   fiber.Handler with c.Next(): X-Request-ID + one JSON access-log line per request
//	C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by c.Route().Path
//	C6 config       shared.SettingsFrom: an empty GOLDEN_GREETING stops startup
//	C7 DI           newApp(appOptions) closes over the store and settings
//	C8 lifecycle    serve: listen, open the store, flip /ready; SIGTERM drains (ShutdownWithTimeout), then closes it
//	C9 tests        app.Test, one per row (the shared contract harness)
//	C10 OpenAPI     skipped: Fiber produces no native document
//	C11 tracing     a server span per request named with the route template, when OTEL_EXPORTER_OTLP_ENDPOINT is set
//
// Scaffold FROM it: scripts/new-service.sh go/fiber <your-service>.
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

	"github.com/gofiber/fiber/v2"
	"github.com/gofiber/fiber/v2/middleware/adaptor"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/otel/trace"

	"weyland.lab/golden/shared"
	"weyland.lab/golden/shared/bind"
)

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const serviceName = "golden-go-fiber"

type appOptions struct {
	settings   shared.Settings
	store      shared.ItemStore
	log        func(string)
	tracing    trace.TracerProvider
	ready      *atomic.Bool
	testRoutes bool
	slow       func() // the drain test's in-flight request
}

var validate = bind.New()

func rid(c *fiber.Ctx) string { s, _ := c.Locals("rid").(string); return s }

// route is the matched template in the contract's form. After c.Next() the context holds the route that handled
// the request; still the middleware's own "/" means nothing matched (no real route is "/").
func route(c *fiber.Ctx) string {
	if p := c.Route().Path; p != "/" {
		return shared.Template(p)
	}
	return ""
}

// apiError is the envelope an error becomes: ours as-is, the router's 404/405 by code, anything else a 500.
func apiError(err error, log func(string), requestID string) *shared.APIError {
	var api *shared.APIError
	if errors.As(err, &api) {
		return api
	}
	var fe *fiber.Error
	if errors.As(err, &fe) {
		switch fe.Code {
		case fiber.StatusNotFound:
			return shared.NotFound("no route matches")
		case fiber.StatusMethodNotAllowed:
			return &shared.APIError{Status: 405, Code: "method_not_allowed", Message: "method not allowed"}
		}
	}
	log(shared.ErrorLine(requestID, err))
	return shared.Internal() // the detail goes to the log, never to the client
}

func newApp(o appOptions) *fiber.App {
	metrics := shared.NewMetrics()
	app := fiber.New(fiber.Config{
		DisableStartupMessage: true,
		ErrorHandler: func(c *fiber.Ctx, err error) error { // only what escapes the middleware below
			api := apiError(err, o.log, rid(c))
			return c.Status(api.Status).JSON(shared.Envelope(api, rid(c)))
		},
	})

	// C4 + C5: the request id first, so everything after (and every response) carries it
	app.Use(func(c *fiber.Ctx) error {
		start := time.Now()
		id := shared.RequestID(c.Get(shared.RequestIDHeader))
		c.Locals("rid", id)
		c.Set(shared.RequestIDHeader, id)
		err := c.Next()
		d := time.Since(start)
		metrics.Observe(route(c), c.Response().StatusCode(), d)
		o.log(shared.AccessLine(c.Method(), c.Path(), c.Response().StatusCode(), id, d))
		return err
	})
	// C11: the span is named once routing has said which template matched
	if o.tracing != nil {
		app.Use(func(c *fiber.Ctx) error {
			ctx, span := shared.StartServerSpan(c.UserContext(), o.tracing, c.Method(), "")
			defer span.End()
			c.SetUserContext(ctx)
			err := c.Next()
			shared.NameServerSpan(span, c.Method(), route(c))
			return err
		})
	}
	// C3: every error, the router's included, becomes the envelope here, so the access log sees its status
	app.Use(func(c *fiber.Ctx) (err error) {
		defer func() {
			if p := recover(); p != nil {
				api := apiError(fmt.Errorf("panic: %v", p), o.log, rid(c))
				err = c.Status(api.Status).JSON(shared.Envelope(api, rid(c)))
			}
		}()
		if herr := c.Next(); herr != nil {
			api := apiError(herr, o.log, rid(c))
			return c.Status(api.Status).JSON(shared.Envelope(api, rid(c)))
		}
		return nil
	})

	app.Get("/health", func(c *fiber.Ctx) error { return c.JSON(fiber.Map{"status": "ok"}) })
	app.Get("/ready", func(c *fiber.Ctx) error {
		if !o.ready.Load() {
			return shared.NotReady()
		}
		return c.JSON(fiber.Map{"status": "ready"})
	})
	app.Get("/hello", func(c *fiber.Ctx) error {
		metrics.Hello.Inc()
		return c.JSON(fiber.Map{"service": serviceName, "message": o.settings.Greeting})
	})
	app.Get("/metrics", adaptor.HTTPHandler(promhttp.HandlerFor(metrics.Registry, promhttp.HandlerOpts{})))

	app.Get("/items", func(c *fiber.Ctx) error {
		q := c.Context().QueryArgs()
		limit, bad := shared.IntParam("limit", c.Query("limit"), q.Has("limit"), 20, 1, 100)
		if bad != nil {
			return bad
		}
		offset, bad := shared.IntParam("offset", c.Query("offset"), q.Has("offset"), 0, 0, 1<<31-1)
		if bad != nil {
			return bad
		}
		items, err := o.store.List(c.UserContext(), limit, offset)
		if err != nil {
			return err
		}
		return c.JSON(shared.Page(items, limit, offset))
	})
	app.Get("/items/:id", func(c *fiber.Ctx) error {
		id, bad := shared.ItemID(c.Params("id"))
		if bad != nil {
			return bad
		}
		it, ok, err := o.store.Get(c.UserContext(), id)
		if err != nil {
			return err
		}
		if !ok {
			return shared.NotFound(fmt.Sprintf("item %d not found", id))
		}
		return c.JSON(it)
	})
	app.Post("/items", func(c *fiber.Ctx) error {
		var in bind.ItemIn
		if err := c.BodyParser(&in); err != nil {
			return bind.Error(err)
		}
		if err := validate.Validate(&in); err != nil {
			return bind.Error(err)
		}
		name, tags := in.Values()
		it, err := o.store.Create(c.UserContext(), name, tags)
		if err != nil {
			return err
		}
		return c.Status(201).JSON(it)
	})
	if o.testRoutes {
		app.Get("/boom", func(*fiber.Ctx) error { return errors.New("secret detail") })
		app.Get("/panic", func(*fiber.Ctx) error { panic("deliberate") })
		app.Get("/slow", func(c *fiber.Ctx) error {
			if o.slow != nil {
				o.slow()
			}
			return c.JSON(fiber.Map{"done": true})
		})
	}
	return app
}

// serve is C8 in Fiber's idiom: listen, then open the store and flip /ready (so /ready answers 503 while it opens);
// when ctx ends (SIGTERM), stop being ready, let in-flight requests finish (ShutdownWithTimeout), then close the store.
func serve(ctx context.Context, ln net.Listener, app *fiber.App, store shared.ItemStore, ready *atomic.Bool, grace time.Duration) error {
	served := make(chan error, 1)
	go func() { served <- app.Listener(ln) }()
	if err := store.Open(ctx); err != nil {
		_ = app.Shutdown()
		return err
	}
	ready.Store(true)
	select {
	case err := <-served:
		ready.Store(false)
		_ = store.Close()
		return err
	case <-ctx.Done():
	}
	ready.Store(false)
	err := app.ShutdownWithTimeout(grace) // waits for in-flight requests (up to grace)
	if cerr := store.Close(); err == nil {
		err = cerr
	}
	return err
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
	if err := serve(ctx, ln, newApp(opts), store, opts.ready, 20*time.Second); err != nil {
		fmt.Fprintln(stderr, serviceName+":", err)
		return 1
	}
	return 0
}
