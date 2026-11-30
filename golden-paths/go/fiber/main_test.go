// Golden-path self-test (Go/Fiber): the minimal contract and deep contract v2 (C1-C8, C11), one test per row, from
// the shared harness (weyland.lab/golden/shared/contract) driving this path's app with app.Test (Fiber is fasthttp,
// not net/http, so httptest cannot serve it); plus the drain over a real listener.
// C10 (OpenAPI) is skipped for Fiber: no native document (docs/concepts/golden-path-capabilities.md).
package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gofiber/fiber/v2"
	"github.com/valyala/fasthttp"

	"weyland.lab/golden/shared"
	"weyland.lab/golden/shared/contract"
)

// testApp builds this path's app for the shared harness (the unit contract and the integration tier).
func testApp(o contract.Options) contract.App {
	ready := &atomic.Bool{}
	if err := o.Store.Open(context.Background()); err != nil {
		panic(err) // the integration tier: an unreachable backend is a failure, never a skipped open
	}
	ready.Store(true)
	app := newApp(appOptions{settings: o.Settings, store: o.Store, log: o.Log, tracing: o.Tracing, ready: ready, testRoutes: true})
	return contract.App{
		Do: func(r *http.Request) *http.Response {
			res, err := app.Test(r, -1) // -1: no test timeout (the OTLP export test waits on a flush)
			if err != nil {
				panic(err)
			}
			return res
		},
		SetReady: ready.Store,
		Close:    func() { _ = o.Store.Close() },
	}
}

func TestContract(t *testing.T) { contract.Run(t, serviceName, testApp) }

func TestRun(t *testing.T) { contract.RunMain(t, run) }

// C8: SIGTERM (the context ending) drains an in-flight request before the store closes.
func TestShutdownDrainsAnInFlightRequestBeforeTheStoreCloses(t *testing.T) {
	store := shared.NewInMemoryItemStore()
	settings, _ := shared.SettingsFrom(shared.MapEnv(nil))
	ready := &atomic.Bool{}
	inHandler, release := make(chan struct{}), make(chan struct{})
	app := newApp(appOptions{settings: settings, store: store, log: func(string) {}, ready: ready, testRoutes: true,
		slow: func() { close(inHandler); <-release }})
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	ctx, stop := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- serve(ctx, ln, app, store, ready, 10*time.Second) }()
	resp := make(chan *http.Response, 1)
	go func() {
		for !ready.Load() {
			time.Sleep(10 * time.Millisecond)
		}
		r, err := http.Get("http://" + ln.Addr().String() + "/slow")
		if err == nil {
			resp <- r
		}
	}()
	<-inHandler
	stop() // SIGTERM
	time.Sleep(100 * time.Millisecond)
	if store.Closed() {
		t.Fatal("the store closed while a request was in flight")
	}
	close(release)
	r := <-resp
	body, _ := io.ReadAll(r.Body)
	if r.StatusCode != 200 || strings.TrimSpace(string(body)) != `{"done":true}` {
		t.Fatalf("in-flight request: %d %s", r.StatusCode, body)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if !store.Closed() {
		t.Fatal("the store did not close after the drain")
	}
}

// openFails is a store whose Open fails: the service must not become ready, and serve must return the error.
type openFails struct{ shared.ItemStore }

func (openFails) Open(context.Context) error { return errors.New("postgres: cannot connect") }

// C8: a store that cannot open stops startup; /ready never turns 200 and the listener is released.
func TestServeReturnsAStoreThatCannotOpenAndNeverBecomesReady(t *testing.T) {
	settings, _ := shared.SettingsFrom(shared.MapEnv(nil))
	ready := &atomic.Bool{}
	app := newApp(appOptions{settings: settings, store: openFails{}, log: func(string) {}, ready: ready})
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	err := serve(context.Background(), ln, app, openFails{}, ready, time.Second)
	if err == nil || !strings.Contains(err.Error(), "cannot connect") || ready.Load() {
		t.Fatalf("serve = %v, ready = %v", err, ready.Load())
	}
}

// C3: an error that escapes the envelope middleware still gets the envelope from Fiber's last-resort ErrorHandler.
func TestTheLastResortErrorHandlerWritesTheEnvelope(t *testing.T) {
	settings, _ := shared.SettingsFrom(shared.MapEnv(nil))
	app := newApp(appOptions{settings: settings, store: shared.NewInMemoryItemStore(), log: func(string) {}, ready: &atomic.Bool{}})
	c := app.AcquireCtx(&fasthttp.RequestCtx{})
	defer app.ReleaseCtx(c)
	c.Locals("rid", "rid-last")
	if err := app.Config().ErrorHandler(c, fiber.ErrMethodNotAllowed); err != nil {
		t.Fatal(err)
	}
	body := string(c.Response().Body())
	if c.Response().StatusCode() != 405 || !strings.Contains(body, `"code":"method_not_allowed"`) || !strings.Contains(body, "rid-last") {
		t.Fatalf("%d %s", c.Response().StatusCode(), body)
	}
}
