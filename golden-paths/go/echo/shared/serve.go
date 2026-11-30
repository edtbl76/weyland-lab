// GENERATED from golden-paths-shared/go/shared/serve.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// C8 for the net/http-compatible Go paths (net/http, Gin, Echo): listen, then open the store and flip /ready (so
// /ready answers 503 while it opens); when ctx ends (SIGTERM), stop being ready, let in-flight requests finish
// (http.Server.Shutdown, up to grace), then close the store. Fiber has its own server and does the same in its idiom.
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package shared

import (
	"context"
	"errors"
	"net"
	"net/http"
	"sync/atomic"
	"time"
)

// Serve runs handler on ln until ctx is done; the returned error is the server's, the store's or nil.
func Serve(ctx context.Context, ln net.Listener, handler http.Handler, store ItemStore, ready *atomic.Bool, grace time.Duration) error {
	srv := &http.Server{Handler: handler, ReadHeaderTimeout: 10 * time.Second}
	served := make(chan error, 1)
	go func() { served <- srv.Serve(ln) }()
	if err := store.Open(ctx); err != nil {
		_ = srv.Close()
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
	sctx, cancel := context.WithTimeout(context.Background(), grace)
	defer cancel()
	err := srv.Shutdown(sctx) // waits for in-flight requests (up to grace)
	if cerr := store.Close(); err == nil {
		err = cerr
	}
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}
