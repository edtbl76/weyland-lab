// GENERATED from golden-paths-shared/rust/shared/src/store.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! C7: the `ItemStore` the routes are injected with, and its in-memory default.
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh).

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fmt;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

/// A boxed future, so the store can be a trait object (`Arc<dyn ItemStore>`) shared by every framework.
pub type BoxFut<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// A store failure: its detail goes to the log, never to the client (C3).
#[derive(Debug, Clone, PartialEq)]
pub struct StoreError(pub String);

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for StoreError {}

pub type StoreResult<T> = Result<T, StoreError>;

/// What the store holds; each framework validates a request and hands the store already-valid values.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Item {
    pub id: i64,
    pub name: String,
    pub tags: Vec<String>,
}

pub trait ItemStore: Send + Sync {
    /// Connect (and migrate) before the first request; /ready is 503 until then.
    fn open(&self) -> BoxFut<'_, StoreResult<()>>;
    fn close(&self) -> BoxFut<'_, StoreResult<()>>;
    fn create<'a>(&'a self, name: &'a str, tags: &'a [String]) -> BoxFut<'a, StoreResult<Item>>;
    fn get(&self, id: i64) -> BoxFut<'_, StoreResult<Option<Item>>>;
    fn list(&self, limit: i64, offset: i64) -> BoxFut<'_, StoreResult<Vec<Item>>>;
}

/// The default store: no backend, so the template runs anywhere.
#[derive(Default)]
pub struct InMemoryItemStore {
    items: Mutex<(BTreeMap<i64, Item>, i64)>,
    closed: AtomicBool,
}

impl InMemoryItemStore {
    /// Whether close has been called (the lifecycle tests).
    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }
}

impl ItemStore for InMemoryItemStore {
    fn open(&self) -> BoxFut<'_, StoreResult<()>> {
        self.closed.store(false, Ordering::SeqCst);
        Box::pin(async { Ok(()) })
    }

    fn close(&self) -> BoxFut<'_, StoreResult<()>> {
        self.closed.store(true, Ordering::SeqCst);
        Box::pin(async { Ok(()) })
    }

    fn create<'a>(&'a self, name: &'a str, tags: &'a [String]) -> BoxFut<'a, StoreResult<Item>> {
        let mut guard = self.items.lock().unwrap_or_else(|p| p.into_inner());
        guard.1 += 1;
        let item = Item {
            id: guard.1,
            name: name.to_string(),
            tags: tags.to_vec(),
        };
        guard.0.insert(item.id, item.clone());
        Box::pin(async move { Ok(item) })
    }

    fn get(&self, id: i64) -> BoxFut<'_, StoreResult<Option<Item>>> {
        let found = self
            .items
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .0
            .get(&id)
            .cloned();
        Box::pin(async move { Ok(found) })
    }

    fn list(&self, limit: i64, offset: i64) -> BoxFut<'_, StoreResult<Vec<Item>>> {
        let page: Vec<Item> = self
            .items
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .0
            .values()
            .skip(offset.max(0) as usize)
            .take(limit.max(0) as usize)
            .cloned()
            .collect();
        Box::pin(async move { Ok(page) })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn the_in_memory_store_creates_gets_pages_and_closes() {
        let s = InMemoryItemStore::default();
        s.open().await.unwrap();
        let a = s.create("a", &["x".to_string()]).await.unwrap();
        let b = s.create("b", &[]).await.unwrap();
        assert_eq!((a.id, b.id), (1, 2));
        assert_eq!(s.get(1).await.unwrap(), Some(a.clone()));
        assert_eq!(s.get(9).await.unwrap(), None);
        assert_eq!(s.list(1, 1).await.unwrap(), vec![b]);
        assert!(!s.is_closed());
        s.close().await.unwrap();
        assert!(s.is_closed());
        assert_eq!(StoreError("x".into()).to_string(), "x");
    }
}
