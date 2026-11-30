// GENERATED from golden-paths-shared/go/shared/store.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// Package shared is deep contract v2's framework-neutral half for the Go golden paths (B264): the ItemStore and its
// in-memory default (C7), the validated settings (C6), the error envelope (C3), the request id and access-log line
// (C4), the per-route metrics (C5) and the tracing setup (C11). Each path does routing, binding and middleware in its
// own framework's idiom and calls this package. The real backends live behind the `backends` build tag.
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source.
package shared

import (
	"context"
	"errors"
	"os"
	"sort"
	"strings"
	"sync"
)

// Item is what the store holds; each framework validates a request and hands the store already-valid values.
type Item struct {
	ID   int64    `json:"id"`
	Name string   `json:"name"`
	Tags []string `json:"tags"`
}

// ItemStore is the C7 interface the routes are injected with.
type ItemStore interface {
	Open(ctx context.Context) error // connect (and migrate) before the first request; /ready is 503 until then
	Close() error
	Create(ctx context.Context, name string, tags []string) (Item, error)
	Get(ctx context.Context, id int64) (Item, bool, error)
	List(ctx context.Context, limit, offset int) ([]Item, error)
}

// InMemoryItemStore is the default store: no backend, so the template runs anywhere.
type InMemoryItemStore struct {
	mu     sync.Mutex
	items  map[int64]Item
	next   int64
	closed bool
}

func NewInMemoryItemStore() *InMemoryItemStore { return &InMemoryItemStore{items: map[int64]Item{}} }

func (s *InMemoryItemStore) Open(context.Context) error {
	s.mu.Lock()
	s.closed = false
	s.mu.Unlock()
	return nil
}
func (s *InMemoryItemStore) Close() error { s.mu.Lock(); s.closed = true; s.mu.Unlock(); return nil }

// Closed reports whether Close has been called (the lifecycle tests).
func (s *InMemoryItemStore) Closed() bool { s.mu.Lock(); defer s.mu.Unlock(); return s.closed }

func (s *InMemoryItemStore) Create(_ context.Context, name string, tags []string) (Item, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.next++
	it := Item{ID: s.next, Name: name, Tags: append([]string{}, tags...)}
	s.items[it.ID] = it
	return it, nil
}

func (s *InMemoryItemStore) Get(_ context.Context, id int64) (Item, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	it, ok := s.items[id]
	return it, ok, nil
}

func (s *InMemoryItemStore) List(_ context.Context, limit, offset int) ([]Item, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	ids := make([]int64, 0, len(s.items))
	for id := range s.items {
		ids = append(ids, id)
	}
	sort.Slice(ids, func(i, j int) bool { return ids[i] < ids[j] })
	out := []Item{}
	for i := offset; i < len(ids) && len(out) < limit; i++ {
		out = append(out, s.items[ids[i]])
	}
	return out, nil
}

// DefaultGreeting is /hello's message when GOLDEN_GREETING is unset.
const DefaultGreeting = "hello, weyland"

// Settings is C6: read and VALIDATED once, at startup, so a bad value stops the service before it serves.
type Settings struct{ Greeting string }

// ErrEmptyGreeting is the startup failure for an empty GOLDEN_GREETING.
var ErrEmptyGreeting = errors.New("GOLDEN_GREETING must not be empty")

// SettingsFrom validates the settings in env (lookup is os.LookupEnv in a service, a map in a test).
func SettingsFrom(lookup func(string) (string, bool)) (Settings, error) {
	g, ok := lookup("GOLDEN_GREETING")
	if !ok {
		g = DefaultGreeting
	}
	if strings.TrimSpace(g) == "" {
		return Settings{}, ErrEmptyGreeting
	}
	return Settings{Greeting: g}, nil
}

// Env is an os.LookupEnv for SettingsFrom and StoreFromEnv; MapEnv is a test's.
func Env(key string) (string, bool) { return os.LookupEnv(key) }

func MapEnv(m map[string]string) func(string) (string, bool) {
	return func(k string) (string, bool) { v, ok := m[k]; return v, ok }
}
