// Golden-path self-test (Go/net/http): the minimal contract and deep contract v2 (C1-C8, C11), one test per row, from the
// shared harness (weyland.lab/golden/shared/contract) driving this path's engine over httptest; plus the drain.
// C10 (OpenAPI) is skipped for net/http: the standard library produces no document (docs/concepts/golden-path-capabilities.md).
package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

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
	engine := newApp(appOptions{settings: o.Settings, store: o.Store, log: o.Log, tracing: o.Tracing, ready: ready, testRoutes: true})
	return contract.App{
		Do: func(r *http.Request) *http.Response {
			rr := httptest.NewRecorder()
			engine.ServeHTTP(rr, r)
			return rr.Result()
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
	engine := newApp(appOptions{settings: settings, store: store, log: func(string) {}, ready: ready, testRoutes: true,
		slow: func() { close(inHandler); <-release }})
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	ctx, stop := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- shared.Serve(ctx, ln, engine, store, ready, 10*time.Second) }()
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
