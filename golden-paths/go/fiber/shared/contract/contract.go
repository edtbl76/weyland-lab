// GENERATED from golden-paths-shared/go/shared/contract/contract.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// Package contract is deep contract v2's test harness for the Go golden paths (B264): the minimal contract and C1-C8
// plus C11, one test per row, against any framework. A path supplies NewApp (its own router, wired from Options) and
// calls Run from its _test.go; only test files import this package, so `testing` never reaches a binary. Fiber is not
// net/http-compatible, which is why an App is a Do function (net/http paths use httptest; Fiber uses app.Test).
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package contract

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"go.opentelemetry.io/otel/trace"

	"weyland.lab/golden/shared"
)

// The contract's routes.
const (
	pathHealth  = "/health"
	pathHello   = "/hello"
	pathReady   = "/ready"
	pathMetrics = "/metrics"
	pathItems   = "/items"
	pathItem1   = "/items/1"
)

// Options are what a path's app is built from (C6 settings, C7 store, C11 tracing).
type Options struct {
	Settings shared.Settings
	Store    shared.ItemStore
	Log      func(string)
	Tracing  trace.TracerProvider // nil: no tracing
}

// App is a built app: Do serves one request; SetReady flips readiness (C8); Close stops it (C8: closes the store).
type App struct {
	Do       func(*http.Request) *http.Response
	SetReady func(bool)
	Close    func()
}

type answer struct {
	status int
	body   string
	rid    string
}

type harness struct {
	t     *testing.T
	app   App
	mu    sync.Mutex
	lines []string
}

func (h *harness) log(line string) { h.mu.Lock(); h.lines = append(h.lines, line); h.mu.Unlock() }
func (h *harness) logged() string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return strings.Join(h.lines, "\n")
}

func (h *harness) call(method, path, body, rid string) answer {
	h.t.Helper()
	var r io.Reader
	if body != "" {
		r = strings.NewReader(body)
	}
	req := httptest.NewRequest(method, path, r)
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	if rid != "" {
		req.Header.Set(shared.RequestIDHeader, rid)
	}
	res := h.app.Do(req)
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return answer{res.StatusCode, strings.TrimSpace(string(b)), res.Header.Get(shared.RequestIDHeader)}
}

// Run is the whole contract for one path. service is its SERVICE name; newApp builds a fresh app per test.
func Run(t *testing.T, service string, newApp func(Options) App) {
	s := suite{service: service, newApp: newApp}
	s.minimal(t)
	s.c1(t)
	s.c2(t)
	s.c3(t)
	s.c4(t)
	s.c5(t)
	s.c6(t)
	s.c7(t)
	s.c8(t)
	s.c11(t)
}

// suite is one path's contract run: its service name and how to build a fresh app.
type suite struct {
	service string
	newApp  func(Options) App
}

// fresh is a new app on a new in-memory store (mutate changes the options first); it closes when the test ends.
func (s suite) fresh(t *testing.T, mutate func(*Options)) *harness {
	h := &harness{t: t}
	settings, _ := shared.SettingsFrom(shared.MapEnv(nil))
	o := Options{Settings: settings, Store: shared.NewInMemoryItemStore(), Log: h.log}
	if mutate != nil {
		mutate(&o)
	}
	h.app = s.newApp(o)
	t.Cleanup(h.app.Close)
	return h
}

func expect(t *testing.T, ok bool, format string, args ...any) {
	t.Helper()
	if !ok {
		t.Fatalf(format, args...)
	}
}

// The minimal contract
func (s suite) minimal(t *testing.T) {
	t.Run("health is ok", func(t *testing.T) {
		a := s.fresh(t, nil).call("GET", pathHealth, "", "")
		expect(t, a.status == 200 && a.body == `{"status":"ok"}`, "health: %d %s", a.status, a.body)
	})
	t.Run("hello returns the known payload", func(t *testing.T) {
		a := s.fresh(t, nil).call("GET", pathHello, "", "")
		expect(t, a.body == `{"message":"hello, weyland","service":"`+s.service+`"}`, "hello: %s", a.body)
	})
	t.Run("metrics exposes prometheus", func(t *testing.T) {
		h := s.fresh(t, nil)
		h.call("GET", pathHello, "", "")
		expect(t, strings.Contains(h.call("GET", pathMetrics, "", "").body, "golden_hello_requests_total"), "no hello counter")
	})
}

func (s suite) c1(t *testing.T) {
	t.Run("C1 create, get and list items", func(t *testing.T) {
		h := s.fresh(t, nil)
		made := h.call("POST", pathItems, `{"name":"widget","tags":["a"]}`, "")
		expect(t, made.status == 201 && made.body == `{"id":1,"name":"widget","tags":["a"]}`, "create: %d %s", made.status, made.body)
		expect(t, h.call("GET", pathItem1, "", "").body == made.body, "get differs")
		page := h.call("GET", pathItems, "", "").body
		expect(t, page == `{"items":[{"id":1,"name":"widget","tags":["a"]}],"limit":20,"offset":0}`, "list: %s", page)
	})
	t.Run("C1 limit and offset page the list", func(t *testing.T) {
		h := s.fresh(t, nil)
		for _, n := range []string{"a", "b", "c"} {
			h.call("POST", pathItems, `{"name":"`+n+`"}`, "")
		}
		page := h.call("GET", "/items?limit=1&offset=1", "", "").body
		expect(t, page == `{"items":[{"id":2,"name":"b","tags":[]}],"limit":1,"offset":1}`, "page: %s", page)
	})
}

func (s suite) c2(t *testing.T) {
	for _, c := range []struct{ body, field string }{
		{`{"name":""}`, "name"}, {`{"name":"` + strings.Repeat("x", 65) + `"}`, "name"}, {`{"tags":[]}`, "name"},
		{`{"name":"ok","tags":["1","2","3","4","5","6"]}`, "tags"}, {`{"name":"ok","tags":[1]}`, "tags"},
		{`{"name":"ok","tags":"not-a-list"}`, "tags"},
	} {
		t.Run("C2 invalid body "+c.body, func(t *testing.T) {
			a := s.fresh(t, nil).call("POST", pathItems, c.body, "")
			expect(t, a.status == 422 && strings.Contains(a.body, `"code":"validation_failed"`) && strings.Contains(a.body, `"field":"`+c.field+`"`),
				"%s -> %d %s (want 422 naming %s)", c.body, a.status, a.body, c.field)
		})
	}
	for _, c := range []struct{ query, field string }{{"limit=0", "limit"}, {"limit=101", "limit"}, {"offset=-1", "offset"}, {"limit=x", "limit"}} {
		t.Run("C2 invalid query "+c.query, func(t *testing.T) {
			a := s.fresh(t, nil).call("GET", "/items?"+c.query, "", "")
			expect(t, a.status == 422 && strings.Contains(a.body, `"field":"`+c.field+`"`), "%s -> %d %s", c.query, a.status, a.body)
		})
	}
	t.Run("C2 a non-integer id is 422", func(t *testing.T) {
		a := s.fresh(t, nil).call("GET", "/items/abc", "", "")
		expect(t, a.status == 422 && strings.Contains(a.body, `"field":"id"`), "%d %s", a.status, a.body)
	})
	t.Run("C2 malformed JSON is 422", func(t *testing.T) {
		a := s.fresh(t, nil).call("POST", pathItems, `{"name":`, "")
		expect(t, a.status == 422 && strings.Contains(a.body, "validation_failed"), "%d %s", a.status, a.body)
	})
}

func (s suite) c3(t *testing.T) {
	t.Run("C3 an unknown id is a 404 envelope carrying the request id", func(t *testing.T) {
		a := s.fresh(t, nil).call("GET", "/items/999", "", "rid-404")
		expect(t, a.status == 404 && a.body == `{"error":{"code":"not_found","message":"item 999 not found","request_id":"rid-404"}}`, "%d %s", a.status, a.body)
	})
	t.Run("C3 an unknown route is a 404 envelope", func(t *testing.T) {
		a := s.fresh(t, nil).call("GET", "/nope", "", "rid-nope")
		expect(t, a.status == 404 && strings.Contains(a.body, `"code":"not_found"`) && strings.Contains(a.body, "rid-nope"), "%d %s", a.status, a.body)
	})
	t.Run("C3 a panic is a 500 envelope, and the service keeps serving", func(t *testing.T) {
		h := s.fresh(t, nil)
		a := h.call("GET", "/panic", "", "rid-panic")
		expect(t, a.status == 500 && strings.Contains(a.body, `"code":"internal"`) && strings.Contains(a.body, "rid-panic"), "%d %s", a.status, a.body)
		expect(t, strings.Contains(h.logged(), "panic"), "the panic goes to the log")
		expect(t, h.call("GET", pathHealth, "", "").status == 200, "still serving after a panic")
	})
	t.Run("C3 a method the route does not take is an error envelope", func(t *testing.T) {
		a := s.fresh(t, nil).call("DELETE", pathHealth, "", "rid-method")
		expect(t, (a.status == 404 || a.status == 405) && strings.Contains(a.body, `"request_id":"rid-method"`), "%d %s", a.status, a.body)
	})
	t.Run("C3 an unhandled error is a 500 envelope that hides the detail", func(t *testing.T) {
		h := s.fresh(t, nil)
		a := h.call("GET", "/boom", "", "")
		expect(t, a.status == 500 && strings.Contains(a.body, `"code":"internal"`) && !strings.Contains(a.body, "secret detail"), "%d %s", a.status, a.body)
		expect(t, strings.Contains(h.logged(), "secret detail"), "the detail goes to the log")
	})

	t.Run("C3 a store failure is a 500 envelope on every items route, its detail only in the log", func(t *testing.T) {
		h := s.fresh(t, func(o *Options) { o.Store = brokenStore{} })
		for _, r := range [][2]string{{"POST", pathItems}, {"GET", pathItem1}, {"GET", pathItems}} {
			body := ""
			if r[0] == "POST" {
				body = `{"name":"x"}`
			}
			a := h.call(r[0], r[1], body, "")
			expect(t, a.status == 500 && strings.Contains(a.body, `"code":"internal"`) && !strings.Contains(a.body, "store detail"),
				"%s %s -> %d %s", r[0], r[1], a.status, a.body)
		}
		expect(t, strings.Count(h.logged(), "store detail") == 3, "each store failure is logged: %s", h.logged())
	})
}

func (s suite) c4(t *testing.T) {
	t.Run("C4 X-Request-ID is echoed when sent and generated when absent", func(t *testing.T) {
		h := s.fresh(t, nil)
		expect(t, h.call("GET", pathHealth, "", "abc-123").rid == "abc-123", "not echoed")
		expect(t, regexp.MustCompile(`^[0-9a-f]{32}$`).MatchString(h.call("GET", pathHealth, "", "").rid), "not generated")
	})
	t.Run("C4 one JSON access-log line per request", func(t *testing.T) {
		h := s.fresh(t, nil)
		h.call("GET", "/items/42", "", "log-rid")
		var mine []string
		for _, l := range strings.Split(h.logged(), "\n") {
			if strings.Contains(l, `"path":"/items/42"`) {
				mine = append(mine, l)
			}
		}
		expect(t, len(mine) == 1, "lines: %v", mine)
		expect(t, regexp.MustCompile(`^\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+}$`).MatchString(mine[0]), "%s", mine[0])
	})
}

func (s suite) c5(t *testing.T) {
	t.Run("C5 per-route counter and latency histogram by route template", func(t *testing.T) {
		h := s.fresh(t, nil)
		h.call("GET", "/items/12345", "", "")
		text := h.call("GET", pathMetrics, "", "").body
		expect(t, regexp.MustCompile(`http_requests_total\{route="/items/\{id\}",status="404"\} [1-9]`).MatchString(text), "%s", text)
		expect(t, strings.Contains(text, "http_request_duration_seconds_bucket{"), "no latency histogram")
		expect(t, !strings.Contains(text, `route="/items/12345"`), "the template, never the raw path")
	})
}

func (s suite) c6(t *testing.T) {
	t.Run("C6 greeting shapes hello and an empty one fails startup", func(t *testing.T) {
		greeted, _ := shared.SettingsFrom(shared.MapEnv(map[string]string{"GOLDEN_GREETING": "hi there"}))
		h := s.fresh(t, func(o *Options) { o.Settings = greeted })
		expect(t, strings.Contains(h.call("GET", pathHello, "", "").body, "hi there"), "greeting not used")
		_, err := shared.SettingsFrom(shared.MapEnv(map[string]string{"GOLDEN_GREETING": " "}))
		expect(t, err == shared.ErrEmptyGreeting, "empty greeting: %v", err)
	})
}

func (s suite) c7(t *testing.T) {
	t.Run("C7 the injected store serves the routes", func(t *testing.T) {
		store := shared.NewInMemoryItemStore()
		_, _ = store.Create(context.Background(), "pre-seeded", []string{"di"})
		h := s.fresh(t, func(o *Options) { o.Store = store })
		expect(t, strings.Contains(h.call("GET", pathItem1, "", "").body, `"name":"pre-seeded"`), "store not injected")
	})
}

func (s suite) c8(t *testing.T) {
	t.Run("C8 ready is 503 until the store is open, and closing closes the store", func(t *testing.T) {
		store := shared.NewInMemoryItemStore()
		h := s.fresh(t, func(o *Options) { o.Store = store })
		expect(t, h.call("GET", pathReady, "", "").status == 200, "ready after open")
		h.app.SetReady(false)
		a := h.call("GET", pathReady, "", "")
		expect(t, a.status == 503 && strings.Contains(a.body, `"code":"not_ready"`), "%d %s", a.status, a.body)
		h.app.Close()
		expect(t, store.Closed(), "Close closes the store")
	})
}

func (s suite) c11(t *testing.T) {
	t.Run("C11 no endpoint is no tracing", func(t *testing.T) {
		tp, err := shared.TracingFrom(shared.MapEnv(nil), s.service)
		expect(t, tp == nil && err == nil, "tracing without an endpoint: %v %v", tp, err)
	})
	t.Run("C11 a request exports a server span over OTLP/HTTP", func(t *testing.T) {
		exported := make(chan string, 1)
		receiver := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			b, _ := io.ReadAll(r.Body)
			if r.URL.Path == "/v1/traces" {
				select {
				case exported <- string(b):
				default:
				}
			}
			w.WriteHeader(200)
		}))
		defer receiver.Close()
		tp, err := shared.TracingFrom(shared.MapEnv(map[string]string{"OTEL_EXPORTER_OTLP_ENDPOINT": receiver.URL}), s.service)
		expect(t, err == nil && tp != nil, "tracing: %v", err)
		h := s.fresh(t, func(o *Options) { o.Tracing = tp })
		expect(t, h.call("GET", pathHealth, "", "").status == 200, "health")
		_ = tp.ForceFlush(context.Background())
		select {
		case body := <-exported:
			expect(t, strings.Contains(body, s.service), "the span carries the service name")
			expect(t, strings.Contains(body, "GET /health"), "a server span named for the route")
		case <-time.After(20 * time.Second):
			t.Fatal("no OTLP trace export arrived within 20s")
		}
		_ = tp.Shutdown(context.Background())
	})
}

// JSONBody is a test helper for a path's own tests: the decoded body of a response.
func JSONBody(res *http.Response) map[string]any {
	var m map[string]any
	_ = json.NewDecoder(res.Body).Decode(&m)
	return m
}

// brokenStore is a store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash).
type brokenStore struct{}

var errStore = errors.New("store detail: connection reset")

func (brokenStore) Open(context.Context) error { return nil }
func (brokenStore) Close() error               { return nil }
func (brokenStore) Create(context.Context, string, []string) (shared.Item, error) {
	return shared.Item{}, errStore
}
func (brokenStore) Get(context.Context, int64) (shared.Item, bool, error) {
	return shared.Item{}, false, errStore
}
func (brokenStore) List(context.Context, int, int) ([]shared.Item, error) { return nil, errStore }
