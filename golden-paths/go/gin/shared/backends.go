// GENERATED from golden-paths-shared/go/shared/backends.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
//go:build backends

// The real backends (B264; per ECOSYSTEM, not per framework), compiled only with `-tags backends`, so the default
// binary carries no client (owner-approved 2026-11-29: pgx, go-redis, franz-go, minio-go). Composed from the env:
//
//	GOLDEN_DATABASE_URL     Postgres  -> PostgresItemStore (the source of truth; migrates its table on Open)
//	GOLDEN_VALKEY_URL       Valkey    -> CachedItemStore   (read-through cache for Get)
//	GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> EventingItemStore (publishes item.created to GOLDEN_KAFKA_TOPIC)
//	GOLDEN_S3_ENDPOINT      MinIO     -> AttachmentStore   (bucket, keys and region are config, never a literal)
//
// Proven only against real backends (backends_test.go, the integration-go CI step), never a mock.
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package shared

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/minio/minio-go/v7"
	"github.com/minio/minio-go/v7/pkg/credentials"
	"github.com/redis/go-redis/v9"
	"github.com/twmb/franz-go/pkg/kgo"
)

const itemsTable = `CREATE TABLE IF NOT EXISTS items (
    id   BIGSERIAL PRIMARY KEY,
    name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
    tags TEXT[] NOT NULL DEFAULT '{}'
)`

// PostgresItemStore is the ItemStore on Postgres (pgx). One connection: a template, not a pool tuning guide.
type PostgresItemStore struct {
	URL  string
	conn *pgx.Conn
}

func (s *PostgresItemStore) Open(ctx context.Context) error {
	conn, err := pgx.Connect(ctx, s.URL)
	if err != nil {
		return fmt.Errorf("postgres: cannot connect: %w", err)
	}
	s.conn = conn
	return migrate(ctx, conn)
}

// migrationLock is the advisory-lock key the items migration holds (any constant; this one spells "golden").
const migrationLock = 0x676f6c64656e

// migrate creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment
// queue behind one another, because CREATE TABLE IF NOT EXISTS alone races (the second creator fails on pg_type's
// unique index, SQLSTATE 23505). The lock is released when the transaction ends.
func migrate(ctx context.Context, conn *pgx.Conn) error {
	tx, err := conn.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }() // a no-op after Commit
	if _, err := tx.Exec(ctx, "SELECT pg_advisory_xact_lock($1)", migrationLock); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, itemsTable); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s *PostgresItemStore) Close() error {
	if s.conn == nil {
		return nil
	}
	return s.conn.Close(context.Background())
}

func (s *PostgresItemStore) Create(ctx context.Context, name string, tags []string) (Item, error) {
	var it Item
	err := s.conn.QueryRow(ctx, "INSERT INTO items (name, tags) VALUES ($1, $2) RETURNING id, name, tags", name, tags).
		Scan(&it.ID, &it.Name, &it.Tags)
	return it, err
}

func (s *PostgresItemStore) Get(ctx context.Context, id int64) (Item, bool, error) {
	var it Item
	err := s.conn.QueryRow(ctx, "SELECT id, name, tags FROM items WHERE id = $1", id).Scan(&it.ID, &it.Name, &it.Tags)
	if err == pgx.ErrNoRows {
		return Item{}, false, nil
	}
	return it, err == nil, err
}

func (s *PostgresItemStore) List(ctx context.Context, limit, offset int) ([]Item, error) {
	rows, err := s.conn.Query(ctx, "SELECT id, name, tags FROM items ORDER BY id LIMIT $1 OFFSET $2", limit, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Item{}
	for rows.Next() {
		var it Item
		if err := rows.Scan(&it.ID, &it.Name, &it.Tags); err != nil {
			return nil, err
		}
		out = append(out, it)
	}
	return out, rows.Err()
}

// CachedItemStore is a read-through Valkey cache in front of another store (go-redis speaks Valkey's protocol).
type CachedItemStore struct {
	Inner ItemStore
	URL   string
	TTL   time.Duration
	hits  atomic.Int64
	rdb   *redis.Client
}

// Hits counts reads served from Valkey.
func (s *CachedItemStore) Hits() int64 { return s.hits.Load() }

func (s *CachedItemStore) Open(ctx context.Context) error {
	if err := s.Inner.Open(ctx); err != nil {
		return err
	}
	opts, err := redis.ParseURL(s.URL)
	if err != nil {
		return err
	}
	s.rdb = redis.NewClient(opts)
	return s.rdb.Ping(ctx).Err() // fail at startup, not on the first request
}

func (s *CachedItemStore) Close() error {
	if s.rdb != nil {
		_ = s.rdb.Close()
	}
	return s.Inner.Close()
}

func (s *CachedItemStore) Create(ctx context.Context, name string, tags []string) (Item, error) {
	return s.Inner.Create(ctx, name, tags)
}

func (s *CachedItemStore) Get(ctx context.Context, id int64) (Item, bool, error) {
	key := "item:" + strconv.FormatInt(id, 10)
	if cached, err := s.rdb.Get(ctx, key).Bytes(); err == nil {
		var it Item
		if json.Unmarshal(cached, &it) == nil {
			s.hits.Add(1)
			return it, true, nil
		}
	}
	it, ok, err := s.Inner.Get(ctx, id)
	if ok && err == nil {
		b, _ := json.Marshal(it)
		ttl := s.TTL
		if ttl == 0 {
			ttl = time.Minute
		}
		s.rdb.Set(ctx, key, b, ttl)
	}
	return it, ok, err
}

func (s *CachedItemStore) List(ctx context.Context, limit, offset int) ([]Item, error) {
	return s.Inner.List(ctx, limit, offset)
}

// EventingItemStore publishes item.created to Kafka (Redpanda) after each create (franz-go); an undelivered event is
// an error on that request, never silent.
type EventingItemStore struct {
	Inner     ItemStore
	Bootstrap string
	Topic     string
	client    *kgo.Client
}

func (s *EventingItemStore) Open(ctx context.Context) error {
	if err := s.Inner.Open(ctx); err != nil {
		return err
	}
	c, err := kgo.NewClient(kgo.SeedBrokers(strings.Split(s.Bootstrap, ",")...), kgo.DefaultProduceTopic(s.Topic),
		kgo.AllowAutoTopicCreation(), kgo.RequiredAcks(kgo.AllISRAcks()))
	if err != nil {
		return err
	}
	s.client = c
	return nil
}

func (s *EventingItemStore) Close() error {
	if s.client != nil {
		s.client.Close()
	}
	return s.Inner.Close()
}

func (s *EventingItemStore) Create(ctx context.Context, name string, tags []string) (Item, error) {
	it, err := s.Inner.Create(ctx, name, tags)
	if err != nil {
		return it, err
	}
	value, _ := json.Marshal(map[string]any{"type": "item.created", "item": it})
	pctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if err := s.client.ProduceSync(pctx, &kgo.Record{Key: []byte(strconv.FormatInt(it.ID, 10)), Value: value}).FirstErr(); err != nil {
		return it, fmt.Errorf("item.created for %d was not delivered: %w", it.ID, err)
	}
	return it, nil
}

func (s *EventingItemStore) Get(ctx context.Context, id int64) (Item, bool, error) {
	return s.Inner.Get(ctx, id)
}

func (s *EventingItemStore) List(ctx context.Context, limit, offset int) ([]Item, error) {
	return s.Inner.List(ctx, limit, offset)
}

// AttachmentStore is an item's attachment in S3 (MinIO), keyed by item id (minio-go).
type AttachmentStore struct {
	bucket string
	client *minio.Client
}

func NewAttachmentStore(endpoint, bucket, accessKey, secretKey, region string) (*AttachmentStore, error) {
	u, err := url.Parse(endpoint)
	if err != nil {
		return nil, err
	}
	c, err := minio.New(u.Host, &minio.Options{Creds: credentials.NewStaticV4(accessKey, secretKey, ""),
		Secure: u.Scheme == "https", Region: region})
	if err != nil {
		return nil, err
	}
	return &AttachmentStore{bucket: bucket, client: c}, nil
}

func (a *AttachmentStore) EnsureBucket(ctx context.Context) error {
	exists, err := a.client.BucketExists(ctx, a.bucket)
	if err != nil || exists {
		return err
	}
	return a.client.MakeBucket(ctx, a.bucket, minio.MakeBucketOptions{})
}

func (a *AttachmentStore) Put(ctx context.Context, id int64, data []byte) error {
	_, err := a.client.PutObject(ctx, a.bucket, "items/"+strconv.FormatInt(id, 10), bytes.NewReader(data), int64(len(data)),
		minio.PutObjectOptions{})
	return err
}

func (a *AttachmentStore) Get(ctx context.Context, id int64) ([]byte, error) {
	obj, err := a.client.GetObject(ctx, a.bucket, "items/"+strconv.FormatInt(id, 10), minio.GetObjectOptions{})
	if err != nil {
		return nil, err
	}
	defer obj.Close()
	return io.ReadAll(obj)
}

// StoreFromEnv is the composed store the env asks for; the in-memory store when no backend is configured.
func StoreFromEnv(lookup func(string) (string, bool)) (ItemStore, error) {
	db, _ := lookup("GOLDEN_DATABASE_URL")
	if db == "" {
		return NewInMemoryItemStore(), nil
	}
	var store ItemStore = &PostgresItemStore{URL: db}
	if v, _ := lookup("GOLDEN_VALKEY_URL"); v != "" {
		store = &CachedItemStore{Inner: store, URL: v}
	}
	if b, _ := lookup("GOLDEN_KAFKA_BOOTSTRAP"); b != "" {
		topic, _ := lookup("GOLDEN_KAFKA_TOPIC")
		if topic == "" {
			topic = "items"
		}
		store = &EventingItemStore{Inner: store, Bootstrap: b, Topic: topic}
	}
	return store, nil
}
