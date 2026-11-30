// GENERATED from golden-paths-shared/go/shared/backends_test.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
//go:build backends

// Deep contract v2, integration tier (B264): the shared adapters against REAL Postgres, Valkey, Redpanda and MinIO.
// Behind the `backends` tag, and named TestIntegration*, so only `go test -tags backends -run Integration` (the
// integration-go CI step) runs them. A missing backend setting FAILS the run: an unchecked backend is never "passed".
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package shared

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"net/url"
	"os"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/twmb/franz-go/pkg/kgo"
)

var required = []string{"GOLDEN_DATABASE_URL", "GOLDEN_VALKEY_URL", "GOLDEN_KAFKA_BOOTSTRAP", "GOLDEN_S3_ENDPOINT",
	"GOLDEN_S3_ACCESS_KEY", "GOLDEN_S3_SECRET_KEY"}

func backendsConfigured(t *testing.T) {
	t.Helper()
	var missing []string
	for _, k := range required {
		if os.Getenv(k) == "" {
			missing = append(missing, k)
		}
	}
	if len(missing) > 0 {
		t.Fatalf("integration tier: backend settings missing %v; refusing to run (an unchecked backend is never 'passed')", missing)
	}
}

func or(v, def string) string {
	if v == "" {
		return def
	}
	return v
}

func TestIntegrationPostgresStoresItemsAcrossAReopen(t *testing.T) {
	backendsConfigured(t)
	ctx := context.Background()
	store := &PostgresItemStore{URL: os.Getenv("GOLDEN_DATABASE_URL")}
	if err := store.Open(ctx); err != nil {
		t.Fatal(err)
	}
	made, err := store.Create(ctx, "pg-item", []string{"x"})
	if err != nil {
		t.Fatal(err)
	}
	if got, ok, _ := store.Get(ctx, made.ID); !ok || !reflect.DeepEqual(got, made) {
		t.Fatalf("get = %v %v, want %v", got, ok, made)
	}
	_ = store.Close()
	again := &PostgresItemStore{URL: os.Getenv("GOLDEN_DATABASE_URL")}
	if err := again.Open(ctx); err != nil {
		t.Fatal(err)
	}
	defer again.Close()
	if got, ok, _ := again.Get(ctx, made.ID); !ok || !reflect.DeepEqual(got, made) {
		t.Fatalf("after a reopen, get = %v %v, want %v", got, ok, made)
	}
}

func TestIntegrationValkeyServesTheSecondRead(t *testing.T) {
	backendsConfigured(t)
	ctx := context.Background()
	store := &CachedItemStore{Inner: &PostgresItemStore{URL: os.Getenv("GOLDEN_DATABASE_URL")}, URL: os.Getenv("GOLDEN_VALKEY_URL")}
	if err := store.Open(ctx); err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	made, _ := store.Create(ctx, "cached", []string{"a", "b"})
	if got, _, _ := store.Get(ctx, made.ID); !reflect.DeepEqual(got, made) || store.Hits() != 0 {
		t.Fatalf("first read: %v hits=%d", got, store.Hits()) // Postgres, then cached
	}
	if got, _, _ := store.Get(ctx, made.ID); !reflect.DeepEqual(got, made) || store.Hits() != 1 {
		t.Fatalf("second read: %v hits=%d", got, store.Hits()) // Valkey
	}
}

func TestIntegrationRedpandaReceivesItemCreated(t *testing.T) {
	backendsConfigured(t)
	ctx := context.Background()
	b := make([]byte, 4)
	_, _ = rand.Read(b)
	topic := "items-" + hex.EncodeToString(b)
	store := &EventingItemStore{Inner: &PostgresItemStore{URL: os.Getenv("GOLDEN_DATABASE_URL")}, Bootstrap: os.Getenv("GOLDEN_KAFKA_BOOTSTRAP"), Topic: topic}
	if err := store.Open(ctx); err != nil {
		t.Fatal(err)
	}
	made, err := store.Create(ctx, "evented", []string{})
	_ = store.Close()
	if err != nil {
		t.Fatal(err)
	}
	consumer, err := kgo.NewClient(kgo.SeedBrokers(strings.Split(os.Getenv("GOLDEN_KAFKA_BOOTSTRAP"), ",")...),
		kgo.ConsumeTopics(topic), kgo.ConsumeResetOffset(kgo.NewOffset().AtStart()))
	if err != nil {
		t.Fatal(err)
	}
	defer consumer.Close()
	pctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	fetches := consumer.PollFetches(pctx)
	if errs := fetches.Errors(); len(errs) > 0 {
		t.Fatalf("no item.created event arrived: %v", errs)
	}
	var got map[string]any
	_ = json.Unmarshal(fetches.Records()[0].Value, &got)
	want, _ := json.Marshal(map[string]any{"type": "item.created", "item": made})
	var wantMap map[string]any
	_ = json.Unmarshal(want, &wantMap)
	if !reflect.DeepEqual(got, wantMap) {
		t.Fatalf("event = %v, want %v", got, wantMap)
	}
}

func TestIntegrationMinioStoresAndReturnsAnAttachment(t *testing.T) {
	backendsConfigured(t)
	ctx := context.Background()
	att, err := NewAttachmentStore(os.Getenv("GOLDEN_S3_ENDPOINT"), or(os.Getenv("GOLDEN_S3_BUCKET"), "golden-items"),
		os.Getenv("GOLDEN_S3_ACCESS_KEY"), os.Getenv("GOLDEN_S3_SECRET_KEY"), or(os.Getenv("GOLDEN_S3_REGION"), "us-east-1"))
	if err != nil {
		t.Fatal(err)
	}
	if err := att.EnsureBucket(ctx); err != nil {
		t.Fatal(err)
	}
	if err := att.Put(ctx, 7, []byte("attachment-bytes")); err != nil {
		t.Fatal(err)
	}
	if got, err := att.Get(ctx, 7); err != nil || string(got) != "attachment-bytes" {
		t.Fatalf("get = %q %v", got, err)
	}
}

func TestIntegrationTheComposedStoreComesFromEnv(t *testing.T) {
	backendsConfigured(t)
	if s, _ := StoreFromEnv(Env); reflect.TypeOf(s).String() != "*shared.EventingItemStore" {
		t.Fatalf("composed store = %T", s)
	}
	if s, _ := StoreFromEnv(MapEnv(nil)); reflect.TypeOf(s).String() != "*shared.InMemoryItemStore" {
		t.Fatalf("empty env store = %T", s)
	}
}

// Replicas (and go test's parallel packages) open the store at the same moment: the migration must be safe under
// concurrency. CREATE TABLE IF NOT EXISTS alone is not (a racing second creator fails on pg_type's unique index), so
// it runs under an advisory lock. Proven on a database of its own, so the race starts from no table at all.
func TestIntegrationConcurrentOpensMigrateTheTableOnce(t *testing.T) {
	backendsConfigured(t)
	ctx := context.Background()
	admin, err := pgx.Connect(ctx, os.Getenv("GOLDEN_DATABASE_URL"))
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close(ctx)
	b := make([]byte, 4)
	_, _ = rand.Read(b)
	db := "golden_race_" + hex.EncodeToString(b)
	if _, err := admin.Exec(ctx, "CREATE DATABASE "+db); err != nil {
		t.Fatal(err)
	}
	defer func() { _, _ = admin.Exec(ctx, "DROP DATABASE "+db+" WITH (FORCE)") }()
	u, _ := url.Parse(os.Getenv("GOLDEN_DATABASE_URL"))
	u.Path = "/" + db
	var wg sync.WaitGroup
	errs := make(chan error, 8)
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			store := &PostgresItemStore{URL: u.String()}
			errs <- store.Open(ctx)
			_ = store.Close()
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Fatalf("a concurrent open failed: %v", err)
		}
	}
}
