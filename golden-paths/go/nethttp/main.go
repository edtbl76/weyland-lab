// Golden path — Go / net/http (B153; deep contract v2, B264). The standard library only: no router, no validation
// library. Runnable, ephemeral, extendable.
//
// The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in the stdlib idiom; the framework-neutral half is the shared
// module (weyland.lab/golden/shared):
//
//	C1 routing      http.ServeMux method patterns: GET /items, GET /items/{id}, POST /items
//	C2 validation   by hand (shared.DecodeItem, IntParam, ItemID): a bad body, query, id or JSON is a 422
//	C3 errors       handlers return an error; one adapter writes the envelope (and recovers a panic); "/" is the 404
//	C4 middleware   a func(http.Handler) http.Handler: X-Request-ID + one JSON access-log line per request
//	C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by r.Pattern
//	C6 config       shared.SettingsFrom: an empty GOLDEN_GREETING stops startup
//	C7 DI           newApp(appOptions) closes over the store and settings
//	C8 lifecycle    shared.Serve: listen, open the store, flip /ready; SIGTERM drains (Shutdown), then closes it
//	C9 tests        httptest, one per row (the shared contract harness)
//	C10 OpenAPI     skipped: the standard library produces no document
//	C11 tracing     a server span per request named with r.Pattern, when OTEL_EXPORTER_OTLP_ENDPOINT is set
//
// Scaffold FROM it: scripts/new-service.sh go/nethttp <your-service>.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/otel/trace"

	"weyland.lab/golden/shared"
)

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const serviceName = "golden-go-nethttp"

type appOptions struct {
	settings   shared.Settings
	store      shared.ItemStore
	log        func(string)
	tracing    trace.TracerProvider
	ready      *atomic.Bool
	testRoutes bool
	slow       func() // the drain test's in-flight request
}

type ctxKey int

const (
	ridKey ctxKey = iota
	cellKey
)

// cell carries what the innermost layer learns (the matched pattern, the status) out to the outer middleware; the
// mux sets r.Pattern on the request it routes, which is a copy once a middleware has called WithContext.
type cell struct{ route string }

func rid(r *http.Request) string { s, _ := r.Context().Value(ridKey).(string); return s }

// statusWriter remembers the status for the access log and metrics.
type statusWriter struct {
	http.ResponseWriter
	status int
}

func (w *statusWriter) WriteHeader(code int) { w.status = code; w.ResponseWriter.WriteHeader(code) }

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

// handler is a route that returns its error; handle is C3, the one place an error becomes the envelope.
type handler func(w http.ResponseWriter, r *http.Request) error

func handle(log func(string), h handler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if p := recover(); p != nil {
				log(shared.ErrorLine(rid(r), fmt.Errorf("panic: %v", p)))
				writeJSON(w, 500, shared.Envelope(shared.Internal(), rid(r)))
			}
		}()
		err := h(w, r)
		if err == nil {
			return
		}
		var api *shared.APIError
		if !errors.As(err, &api) {
			log(shared.ErrorLine(rid(r), err))
			api = shared.Internal() // the detail goes to the log, never to the client
		}
		writeJSON(w, api.Status, shared.Envelope(api, rid(r)))
	}
}

func newApp(o appOptions) http.Handler {
	metrics := shared.NewMetrics()
	mux := http.NewServeMux()
	route := func(pattern string, h handler) { mux.Handle(pattern, handle(o.log, h)) }

	route("/", func(_ http.ResponseWriter, r *http.Request) error {
		return shared.NotFound("no route for " + r.Method + " " + r.URL.Path)
	})
	route("GET /health", func(w http.ResponseWriter, _ *http.Request) error {
		writeJSON(w, 200, map[string]string{"status": "ok"})
		return nil
	})
	route("GET /ready", func(w http.ResponseWriter, _ *http.Request) error {
		if !o.ready.Load() {
			return shared.NotReady()
		}
		writeJSON(w, 200, map[string]string{"status": "ready"})
		return nil
	})
	route("GET /hello", func(w http.ResponseWriter, _ *http.Request) error {
		metrics.Hello.Inc()
		writeJSON(w, 200, map[string]string{"service": serviceName, "message": o.settings.Greeting})
		return nil
	})
	mux.Handle("GET /metrics", promhttp.HandlerFor(metrics.Registry, promhttp.HandlerOpts{}))

	route("GET /items", func(w http.ResponseWriter, r *http.Request) error {
		q := r.URL.Query()
		limit, bad := shared.IntParam("limit", q.Get("limit"), q.Has("limit"), 20, 1, 100)
		if bad != nil {
			return bad
		}
		offset, bad := shared.IntParam("offset", q.Get("offset"), q.Has("offset"), 0, 0, 1<<31-1)
		if bad != nil {
			return bad
		}
		items, err := o.store.List(r.Context(), limit, offset)
		if err != nil {
			return err
		}
		writeJSON(w, 200, shared.Page(items, limit, offset))
		return nil
	})
	route("GET /items/{id}", func(w http.ResponseWriter, r *http.Request) error {
		id, bad := shared.ItemID(r.PathValue("id"))
		if bad != nil {
			return bad
		}
		it, ok, err := o.store.Get(r.Context(), id)
		if err != nil {
			return err
		}
		if !ok {
			return shared.NotFound(fmt.Sprintf("item %d not found", id))
		}
		writeJSON(w, 200, it)
		return nil
	})
	route("POST /items", func(w http.ResponseWriter, r *http.Request) error {
		name, tags, bad := shared.DecodeItem(r.Body)
		if bad != nil {
			return bad
		}
		it, err := o.store.Create(r.Context(), name, tags)
		if err != nil {
			return err
		}
		writeJSON(w, 201, it)
		return nil
	})
	if o.testRoutes {
		route("GET /boom", func(http.ResponseWriter, *http.Request) error { return errors.New("secret detail") })
		route("GET /panic", func(http.ResponseWriter, *http.Request) error { panic("deliberate") })
		route("GET /slow", func(w http.ResponseWriter, _ *http.Request) error {
			if o.slow != nil {
				o.slow()
			}
			writeJSON(w, 200, map[string]bool{"done": true})
			return nil
		})
	}

	// innermost: record the pattern the mux matched ("/" is the catch-all, so no route matched)
	var h http.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mux.ServeHTTP(w, r)
		if c, ok := r.Context().Value(cellKey).(*cell); ok && r.Pattern != "/" {
			_, c.route, _ = strings.Cut(r.Pattern, " ")
		}
	})
	// C11: the span is named once routing has said which template matched
	if o.tracing != nil {
		inner := h
		h = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx, span := shared.StartServerSpan(r.Context(), o.tracing, r.Method, "")
			defer span.End()
			inner.ServeHTTP(w, r.WithContext(ctx))
			if c, ok := r.Context().Value(cellKey).(*cell); ok {
				shared.NameServerSpan(span, r.Method, c.route)
			}
		})
	}
	// C4 + C5: the request id first, so everything after (and every response) carries it
	inner := h
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		id := shared.RequestID(r.Header.Get(shared.RequestIDHeader))
		w.Header().Set(shared.RequestIDHeader, id)
		c := &cell{}
		sw := &statusWriter{ResponseWriter: w, status: 200}
		inner.ServeHTTP(sw, r.WithContext(context.WithValue(context.WithValue(r.Context(), ridKey, id), cellKey, c)))
		d := time.Since(start)
		metrics.Observe(c.route, sw.status, d)
		o.log(shared.AccessLine(r.Method, r.URL.Path, sw.status, id, d))
	})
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
