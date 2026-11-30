// GENERATED from golden-paths-shared/go/shared/contract/main.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// RunMain is C6 + C8 at the process level, for every Go path (B264): the path's run(ctx, env, stdout, stderr), the
// whole service its main() wraps, started for real on an ephemeral port and stopped by ending ctx (what SIGTERM does);
// and each startup refusal, which must exit 1 and say why.
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package contract

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"weyland.lab/golden/shared"
)

// Main is a path's run: the service until ctx ends; 0 on a clean stop, 1 on any failure.
type Main func(ctx context.Context, env func(string) (string, bool), stdout, stderr io.Writer) int

// lines is a thread-safe writer that hands each written line to a channel (the server writes from its goroutines).
type lines struct {
	mu  sync.Mutex
	all []string
	ch  chan string
}

func (l *lines) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, s := range strings.Split(strings.TrimRight(string(p), "\n"), "\n") {
		l.all = append(l.all, s)
		select {
		case l.ch <- s:
		default:
		}
	}
	return len(p), nil
}

func (l *lines) String() string { l.mu.Lock(); defer l.mu.Unlock(); return strings.Join(l.all, "\n") }

// RunMain proves run serves until ctx ends, then stops cleanly, and refuses each bad configuration.
func RunMain(t *testing.T, run Main) {
	t.Run("C8 the service serves on its port until the context ends, then exits 0", func(t *testing.T) { serveThenStop(t, run) })
	for _, c := range []struct{ name, key, value, says string }{
		{"an empty greeting", "GOLDEN_GREETING", " ", "GOLDEN_GREETING"},
		{"a backend in a build without backends", "GOLDEN_DATABASE_URL", "postgresql://x", "-tags backends"},
		{"a port that cannot be listened on", "PORT", "not-a-port", "failed to start"},
	} {
		t.Run("C6 startup refuses "+c.name+" and exits 1", func(t *testing.T) {
			errs := &lines{ch: make(chan string, 16)}
			code := run(context.Background(), shared.MapEnv(map[string]string{c.key: c.value}), io.Discard, errs)
			expect(t, code == 1, "exit %d, want 1", code)
			expect(t, strings.Contains(errs.String(), c.says), "stderr %q does not say %q", errs, c.says)
		})
	}
}

// serveThenStop starts run on an ephemeral port (with tracing on, to a local receiver: C11's wiring inside run), waits
// for /ready, ends the context as SIGTERM does, and expects exit 0.
func serveThenStop(t *testing.T, run Main) {
	receiver := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer receiver.Close()
	out := &lines{ch: make(chan string, 256)}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	code := make(chan int, 1)
	env := shared.MapEnv(map[string]string{"PORT": "0", "OTEL_EXPORTER_OTLP_ENDPOINT": receiver.URL})
	go func() { code <- run(ctx, env, out, io.Discard) }()
	_, port, _ := net.SplitHostPort(startedAddr(t, out, code))
	expect(t, becomesReady("http://127.0.0.1:"+port+pathReady), "/ready never answered 200 on port %s", port)
	cancel() // SIGTERM
	select {
	case c := <-code:
		expect(t, c == 0, "a clean stop exited %d: %s", c, out)
	case <-time.After(30 * time.Second):
		t.Fatal("run did not return within 30s of the context ending")
	}
}

// startedAddr is the address in run's {"event":"started"} line; a run that exits first, or says nothing, fails.
func startedAddr(t *testing.T, out *lines, code <-chan int) string {
	t.Helper()
	deadline := time.After(20 * time.Second)
	for {
		select {
		case l := <-out.ch:
			var ev struct{ Event, Addr string }
			if json.Unmarshal([]byte(l), &ev) == nil && ev.Event == "started" {
				return ev.Addr
			}
		case c := <-code:
			t.Fatalf("run exited %d before it started: %s", c, out)
		case <-deadline:
			t.Fatalf("no started line within 20s: %s", out)
		}
	}
}

// becomesReady polls url for a 200 for up to ~5 s.
func becomesReady(url string) bool {
	for i := 0; i < 100; i++ {
		if r, err := http.Get(url); err == nil {
			_ = r.Body.Close()
			if r.StatusCode == 200 {
				return true
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	return false
}
