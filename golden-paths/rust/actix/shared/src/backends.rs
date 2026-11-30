// GENERATED from golden-paths-shared/rust/shared/src/backends.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! The real backends (B265; per ECOSYSTEM, not per framework), compiled only with the `backends` feature, so the
//! default binary carries no client (owner-approved 2026-11-30: sqlx, redis, rdkafka, aws-sdk-s3). Composed from the
//! env:
//!
//!   GOLDEN_DATABASE_URL     Postgres  -> PostgresItemStore (the source of truth; migrates its table on open)
//!   GOLDEN_VALKEY_URL       Valkey    -> CachedItemStore   (read-through cache for get)
//!   GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> EventingItemStore (publishes item.created to GOLDEN_KAFKA_TOPIC)
//!   GOLDEN_S3_ENDPOINT      MinIO     -> AttachmentStore   (bucket, keys and region are config, never a literal)
//!
//! Proven only against real backends (the `integration` tests below, the integration-rust CI step), never a mock.
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh).

use crate::{BoxFut, Env, Item, ItemStore, StoreError, StoreResult};
use rdkafka::producer::{FutureProducer, FutureRecord};
use redis::AsyncCommands;
use sqlx::postgres::{PgPool, PgPoolOptions};
use std::fmt::Display;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, RwLock};
use std::time::Duration;

/// The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden").
pub const MIGRATION_LOCK: i64 = 0x676F_6C64_656E;

const ITEMS_TABLE: &str = "CREATE TABLE IF NOT EXISTS items (
    id   BIGSERIAL PRIMARY KEY,
    name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
    tags TEXT[] NOT NULL DEFAULT '{}'
)";

fn fail(what: &str, e: impl Display) -> StoreError {
    StoreError(format!("{what}: {e}"))
}

/// The ItemStore on Postgres (sqlx, runtime queries: no database at compile time). A small pool, not a tuning guide.
pub struct PostgresItemStore {
    url: String,
    pool: RwLock<Option<PgPool>>,
}

impl PostgresItemStore {
    pub fn new(url: impl Into<String>) -> Self {
        PostgresItemStore {
            url: url.into(),
            pool: RwLock::new(None),
        }
    }

    fn pool(&self) -> StoreResult<PgPool> {
        self.pool
            .read()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
            .ok_or_else(|| StoreError("postgres: not open".into()))
    }
}

/// Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue
/// behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
pub async fn migrate(pool: &PgPool) -> StoreResult<()> {
    let mut tx = pool.begin().await.map_err(|e| fail("postgres: begin", e))?;
    sqlx::query("SELECT pg_advisory_xact_lock($1)")
        .bind(MIGRATION_LOCK)
        .execute(&mut *tx)
        .await
        .map_err(|e| fail("postgres: lock", e))?;
    sqlx::query(ITEMS_TABLE)
        .execute(&mut *tx)
        .await
        .map_err(|e| fail("postgres: migrate", e))?;
    tx.commit().await.map_err(|e| fail("postgres: commit", e))
}

type Row = (i64, String, Vec<String>);

fn item((id, name, tags): Row) -> Item {
    Item { id, name, tags }
}

impl ItemStore for PostgresItemStore {
    fn open(&self) -> BoxFut<'_, StoreResult<()>> {
        Box::pin(async move {
            let pool = PgPoolOptions::new()
                .max_connections(4)
                .acquire_timeout(Duration::from_secs(10))
                .connect(&self.url)
                .await
                .map_err(|e| fail("postgres: cannot connect", e))?;
            migrate(&pool).await?;
            *self.pool.write().unwrap_or_else(|p| p.into_inner()) = Some(pool);
            Ok(())
        })
    }

    fn close(&self) -> BoxFut<'_, StoreResult<()>> {
        let pool = self.pool.write().unwrap_or_else(|p| p.into_inner()).take();
        Box::pin(async move {
            if let Some(pool) = pool {
                pool.close().await;
            }
            Ok(())
        })
    }

    fn create<'a>(&'a self, name: &'a str, tags: &'a [String]) -> BoxFut<'a, StoreResult<Item>> {
        Box::pin(async move {
            let row: Row = sqlx::query_as(
                "INSERT INTO items (name, tags) VALUES ($1, $2) RETURNING id, name, tags",
            )
            .bind(name)
            .bind(tags)
            .fetch_one(&self.pool()?)
            .await
            .map_err(|e| fail("postgres: create", e))?;
            Ok(item(row))
        })
    }

    fn get(&self, id: i64) -> BoxFut<'_, StoreResult<Option<Item>>> {
        Box::pin(async move {
            let row: Option<Row> = sqlx::query_as("SELECT id, name, tags FROM items WHERE id = $1")
                .bind(id)
                .fetch_optional(&self.pool()?)
                .await
                .map_err(|e| fail("postgres: get", e))?;
            Ok(row.map(item))
        })
    }

    fn list(&self, limit: i64, offset: i64) -> BoxFut<'_, StoreResult<Vec<Item>>> {
        Box::pin(async move {
            let rows: Vec<Row> =
                sqlx::query_as("SELECT id, name, tags FROM items ORDER BY id LIMIT $1 OFFSET $2")
                    .bind(limit)
                    .bind(offset)
                    .fetch_all(&self.pool()?)
                    .await
                    .map_err(|e| fail("postgres: list", e))?;
            Ok(rows.into_iter().map(item).collect())
        })
    }
}

/// A read-through Valkey cache in front of another store (redis-rs speaks Valkey's protocol).
pub struct CachedItemStore {
    inner: Arc<dyn ItemStore>,
    url: String,
    ttl_secs: u64,
    hits: AtomicI64,
    conn: RwLock<Option<redis::aio::MultiplexedConnection>>,
}

impl CachedItemStore {
    pub fn new(inner: Arc<dyn ItemStore>, url: impl Into<String>) -> Self {
        CachedItemStore {
            inner,
            url: url.into(),
            ttl_secs: 60,
            hits: AtomicI64::new(0),
            conn: RwLock::new(None),
        }
    }

    /// Reads served from Valkey.
    pub fn hits(&self) -> i64 {
        self.hits.load(Ordering::SeqCst)
    }

    fn conn(&self) -> StoreResult<redis::aio::MultiplexedConnection> {
        self.conn
            .read()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
            .ok_or_else(|| StoreError("valkey: not open".into()))
    }
}

impl ItemStore for CachedItemStore {
    fn open(&self) -> BoxFut<'_, StoreResult<()>> {
        Box::pin(async move {
            self.inner.open().await?;
            let client =
                redis::Client::open(self.url.as_str()).map_err(|e| fail("valkey: bad URL", e))?;
            let mut conn = client
                .get_multiplexed_async_connection()
                .await
                .map_err(|e| fail("valkey: cannot connect", e))?;
            let _: String = redis::cmd("PING")
                .query_async(&mut conn)
                .await
                .map_err(|e| fail("valkey: ping", e))?; // fail at startup
            *self.conn.write().unwrap_or_else(|p| p.into_inner()) = Some(conn);
            Ok(())
        })
    }

    fn close(&self) -> BoxFut<'_, StoreResult<()>> {
        self.conn.write().unwrap_or_else(|p| p.into_inner()).take();
        self.inner.close()
    }

    fn create<'a>(&'a self, name: &'a str, tags: &'a [String]) -> BoxFut<'a, StoreResult<Item>> {
        self.inner.create(name, tags)
    }

    fn get(&self, id: i64) -> BoxFut<'_, StoreResult<Option<Item>>> {
        Box::pin(async move {
            let mut conn = self.conn()?;
            let key = format!("item:{id}");
            let cached: Option<String> =
                conn.get(&key).await.map_err(|e| fail("valkey: get", e))?;
            if let Some(found) = cached.and_then(|c| serde_json::from_str::<Item>(&c).ok()) {
                self.hits.fetch_add(1, Ordering::SeqCst);
                return Ok(Some(found));
            }
            let found = self.inner.get(id).await?;
            if let Some(it) = &found {
                let body = serde_json::to_string(it).map_err(|e| fail("valkey: encode", e))?;
                let _: () = conn
                    .set_ex(&key, body, self.ttl_secs)
                    .await
                    .map_err(|e| fail("valkey: set", e))?;
            }
            Ok(found)
        })
    }

    fn list(&self, limit: i64, offset: i64) -> BoxFut<'_, StoreResult<Vec<Item>>> {
        self.inner.list(limit, offset)
    }
}

/// Publishes item.created to Kafka (Redpanda) after each create (rdkafka); an undelivered event is an error on that
/// request, never silent.
pub struct EventingItemStore {
    inner: Arc<dyn ItemStore>,
    bootstrap: String,
    topic: String,
    producer: RwLock<Option<FutureProducer>>,
}

impl EventingItemStore {
    pub fn new(
        inner: Arc<dyn ItemStore>,
        bootstrap: impl Into<String>,
        topic: impl Into<String>,
    ) -> Self {
        EventingItemStore {
            inner,
            bootstrap: bootstrap.into(),
            topic: topic.into(),
            producer: RwLock::new(None),
        }
    }
}

impl ItemStore for EventingItemStore {
    fn open(&self) -> BoxFut<'_, StoreResult<()>> {
        Box::pin(async move {
            self.inner.open().await?;
            let producer: FutureProducer = rdkafka::ClientConfig::new()
                .set("bootstrap.servers", &self.bootstrap)
                .set("acks", "all")
                .set("message.timeout.ms", "15000")
                .create()
                .map_err(|e| fail("kafka: producer", e))?;
            *self.producer.write().unwrap_or_else(|p| p.into_inner()) = Some(producer);
            Ok(())
        })
    }

    fn close(&self) -> BoxFut<'_, StoreResult<()>> {
        self.producer
            .write()
            .unwrap_or_else(|p| p.into_inner())
            .take();
        self.inner.close()
    }

    fn create<'a>(&'a self, name: &'a str, tags: &'a [String]) -> BoxFut<'a, StoreResult<Item>> {
        Box::pin(async move {
            let made = self.inner.create(name, tags).await?;
            let producer = self
                .producer
                .read()
                .unwrap_or_else(|p| p.into_inner())
                .clone()
                .ok_or_else(|| StoreError("kafka: not open".into()))?;
            let value = serde_json::json!({"type": "item.created", "item": made}).to_string();
            let key = made.id.to_string();
            producer
                .send(
                    FutureRecord::to(&self.topic).key(&key).payload(&value),
                    Duration::from_secs(15),
                )
                .await
                .map_err(|(e, _)| {
                    fail(
                        &format!("item.created for {} was not delivered", made.id),
                        e,
                    )
                })?;
            Ok(made)
        })
    }

    fn get(&self, id: i64) -> BoxFut<'_, StoreResult<Option<Item>>> {
        self.inner.get(id)
    }

    fn list(&self, limit: i64, offset: i64) -> BoxFut<'_, StoreResult<Vec<Item>>> {
        self.inner.list(limit, offset)
    }
}

/// An item's attachment in S3 (MinIO), keyed by item id (aws-sdk-s3, configured by hand: no aws-config).
pub struct AttachmentStore {
    bucket: String,
    client: aws_sdk_s3::Client,
}

impl AttachmentStore {
    pub fn new(
        endpoint: &str,
        bucket: &str,
        access_key: &str,
        secret_key: &str,
        region: &str,
    ) -> Self {
        let config = aws_sdk_s3::Config::builder()
            .behavior_version(aws_sdk_s3::config::BehaviorVersion::latest())
            .endpoint_url(endpoint)
            .region(aws_sdk_s3::config::Region::new(region.to_string()))
            .credentials_provider(aws_sdk_s3::config::Credentials::new(
                access_key, secret_key, None, None, "golden",
            ))
            .force_path_style(true)
            .build();
        AttachmentStore {
            bucket: bucket.to_string(),
            client: aws_sdk_s3::Client::from_conf(config),
        }
    }

    pub async fn ensure_bucket(&self) -> StoreResult<()> {
        if self
            .client
            .head_bucket()
            .bucket(&self.bucket)
            .send()
            .await
            .is_ok()
        {
            return Ok(());
        }
        self.client
            .create_bucket()
            .bucket(&self.bucket)
            .send()
            .await
            .map_err(|e| fail("s3: create bucket", e))?;
        Ok(())
    }

    pub async fn put(&self, id: i64, data: Vec<u8>) -> StoreResult<()> {
        self.client
            .put_object()
            .bucket(&self.bucket)
            .key(format!("items/{id}"))
            .body(data.into())
            .send()
            .await
            .map_err(|e| fail("s3: put", e))?;
        Ok(())
    }

    pub async fn get(&self, id: i64) -> StoreResult<Vec<u8>> {
        let object = self
            .client
            .get_object()
            .bucket(&self.bucket)
            .key(format!("items/{id}"))
            .send()
            .await
            .map_err(|e| fail("s3: get", e))?;
        let bytes = object
            .body
            .collect()
            .await
            .map_err(|e| fail("s3: read", e))?;
        Ok(bytes.into_bytes().to_vec())
    }
}

/// The composed store the env asks for, on Postgres (store_from_env calls this when GOLDEN_DATABASE_URL is set).
pub fn compose(database_url: String, env: &Env) -> Arc<dyn ItemStore> {
    let mut store: Arc<dyn ItemStore> = Arc::new(PostgresItemStore::new(database_url));
    if let Some(url) = env("GOLDEN_VALKEY_URL").filter(|v| !v.is_empty()) {
        store = Arc::new(CachedItemStore::new(store, url));
    }
    if let Some(bootstrap) = env("GOLDEN_KAFKA_BOOTSTRAP").filter(|v| !v.is_empty()) {
        let topic = env("GOLDEN_KAFKA_TOPIC")
            .filter(|v| !v.is_empty())
            .unwrap_or_else(|| "items".into());
        store = Arc::new(EventingItemStore::new(store, bootstrap, topic));
    }
    store
}

/// Deep contract v2, integration tier: the adapters against REAL Postgres, Valkey, Redpanda and MinIO. A missing
/// backend setting FAILS the run: an unchecked backend is never "passed".
#[cfg(test)]
mod integration {
    use super::*;
    use rdkafka::consumer::{Consumer, StreamConsumer};
    use rdkafka::Message;

    const REQUIRED: [&str; 6] = [
        "GOLDEN_DATABASE_URL",
        "GOLDEN_VALKEY_URL",
        "GOLDEN_KAFKA_BOOTSTRAP",
        "GOLDEN_S3_ENDPOINT",
        "GOLDEN_S3_ACCESS_KEY",
        "GOLDEN_S3_SECRET_KEY",
    ];

    fn setting(key: &str) -> String {
        let missing: Vec<&str> = REQUIRED
            .iter()
            .copied()
            .filter(|k| std::env::var(k).map_or(true, |v| v.is_empty()))
            .collect();
        assert!(missing.is_empty(), "integration tier: backend settings missing {missing:?}; refusing to run (an unchecked backend is never 'passed')");
        std::env::var(key).unwrap_or_default()
    }

    fn database() -> String {
        setting("GOLDEN_DATABASE_URL")
    }

    fn unique(prefix: &str) -> String {
        format!(
            "{prefix}{}",
            crate::request_id(None).get(..8).unwrap_or("x")
        )
    }

    #[tokio::test]
    async fn postgres_stores_items_across_a_reopen() {
        let store = PostgresItemStore::new(database());
        store.open().await.unwrap();
        let made = store.create("pg-item", &["x".to_string()]).await.unwrap();
        assert_eq!(store.get(made.id).await.unwrap(), Some(made.clone()));
        store.close().await.unwrap();
        let again = PostgresItemStore::new(database());
        again.open().await.unwrap();
        assert_eq!(again.get(made.id).await.unwrap(), Some(made));
        again.close().await.unwrap();
    }

    #[tokio::test]
    async fn valkey_serves_the_second_read() {
        let store = CachedItemStore::new(
            Arc::new(PostgresItemStore::new(database())),
            setting("GOLDEN_VALKEY_URL"),
        );
        store.open().await.unwrap();
        let made = store
            .create("cached", &["a".to_string(), "b".to_string()])
            .await
            .unwrap();
        assert_eq!(
            (store.get(made.id).await.unwrap(), store.hits()),
            (Some(made.clone()), 0)
        ); // Postgres, then cached
        assert_eq!(
            (store.get(made.id).await.unwrap(), store.hits()),
            (Some(made), 1)
        ); // Valkey
        store.close().await.unwrap();
    }

    #[tokio::test]
    async fn redpanda_receives_item_created() {
        let bootstrap = setting("GOLDEN_KAFKA_BOOTSTRAP");
        let topic = unique("items-");
        let store = EventingItemStore::new(
            Arc::new(PostgresItemStore::new(database())),
            bootstrap.clone(),
            topic.clone(),
        );
        store.open().await.unwrap();
        let made = store.create("evented", &[]).await.unwrap();
        store.close().await.unwrap();
        let consumer: StreamConsumer = rdkafka::ClientConfig::new()
            .set("bootstrap.servers", &bootstrap)
            .set("group.id", unique("golden-test-"))
            .set("auto.offset.reset", "earliest")
            .create()
            .unwrap();
        consumer.subscribe(&[&topic]).unwrap();
        let message = tokio::time::timeout(Duration::from_secs(30), consumer.recv())
            .await
            .expect("no item.created event within 30s")
            .unwrap();
        let got: serde_json::Value =
            serde_json::from_slice(message.payload().unwrap_or_default()).unwrap();
        assert_eq!(
            got,
            serde_json::json!({"type": "item.created", "item": made})
        );
    }

    #[tokio::test]
    async fn minio_stores_and_returns_an_attachment() {
        let bucket = std::env::var("GOLDEN_S3_BUCKET")
            .ok()
            .filter(|b| !b.is_empty())
            .unwrap_or_else(|| "golden-items".into());
        let region = std::env::var("GOLDEN_S3_REGION")
            .ok()
            .filter(|r| !r.is_empty())
            .unwrap_or_else(|| "us-east-1".into());
        let att = AttachmentStore::new(
            &setting("GOLDEN_S3_ENDPOINT"),
            &bucket,
            &setting("GOLDEN_S3_ACCESS_KEY"),
            &setting("GOLDEN_S3_SECRET_KEY"),
            &region,
        );
        att.ensure_bucket().await.unwrap();
        att.put(7, b"attachment-bytes".to_vec()).await.unwrap();
        assert_eq!(att.get(7).await.unwrap(), b"attachment-bytes".to_vec());
    }

    #[tokio::test]
    async fn the_composed_store_comes_from_env() {
        let env = crate::os_env();
        database();
        assert!(crate::store_from_env(&env).is_ok());
        assert!(crate::store_from_env(&crate::map_env(&[])).is_ok());
    }

    /// Replicas open the store at the same moment: proven on a database of its own (the race starts from no table).
    #[tokio::test(flavor = "multi_thread", worker_threads = 8)]
    async fn concurrent_opens_migrate_the_table_once() {
        use sqlx::Connection;
        let url = database();
        let mut admin = sqlx::PgConnection::connect(&url).await.unwrap();
        // A constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first.
        sqlx::query("DROP DATABASE IF EXISTS golden_race_rust WITH (FORCE)")
            .execute(&mut admin)
            .await
            .unwrap();
        sqlx::query("CREATE DATABASE golden_race_rust")
            .execute(&mut admin)
            .await
            .unwrap();
        let base = url
            .rsplit_once('/')
            .map(|(b, _)| b.to_string())
            .unwrap_or(url.clone());
        let race_url = format!("{base}/golden_race_rust");
        let opens = (0..8).map(|_| {
            let u = race_url.clone();
            tokio::spawn(async move {
                let store = PostgresItemStore::new(u);
                let r = store.open().await;
                let _ = store.close().await;
                r
            })
        });
        let results: Vec<_> = futures_join_all(opens).await;
        sqlx::query("DROP DATABASE golden_race_rust WITH (FORCE)")
            .execute(&mut admin)
            .await
            .unwrap();
        for r in results {
            r.unwrap().expect("a concurrent open failed");
        }
    }

    async fn futures_join_all<T>(
        handles: impl Iterator<Item = tokio::task::JoinHandle<T>>,
    ) -> Vec<Result<T, tokio::task::JoinError>> {
        let mut out = Vec::new();
        for h in handles.collect::<Vec<_>>() {
            out.push(h.await);
        }
        out
    }
}
