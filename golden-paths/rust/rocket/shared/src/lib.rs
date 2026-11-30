// GENERATED from golden-paths-shared/rust/shared/src/lib.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! Deep contract v2's framework-neutral half for the Rust golden paths (B265): the `ItemStore` and its in-memory
//! default (C7), validated settings (C6), the error envelope (C3), the request id and access-log line (C4), per-route
//! metrics (C5), the body rules (C2) and tracing (C11). Each path does routing, extraction and middleware in its own
//! framework's idiom and calls this crate. The real backends need the `backends` feature; the test harness, `contract`.
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh); edit the source.

pub mod http;
pub mod panic;
pub mod store;
pub mod tracing;

#[cfg(feature = "backends")]
pub mod backends;
#[cfg(feature = "contract")]
pub mod contract;

pub use crate::http::*;
pub use crate::panic::catch_unwind;
pub use crate::store::*;
pub use crate::tracing::*;

use std::collections::HashMap;
use std::sync::Arc;

/// Where a service writes its log lines (stdout in a service, a capture in a test).
pub type Log = Arc<dyn Fn(String) + Send + Sync>;

/// What stops a running service: SIGTERM in main, a channel in the tests.
pub type Stop = std::pin::Pin<Box<dyn std::future::Future<Output = ()> + Send>>;

/// The environment a service reads: `os_env()` in a service, `map_env(..)` in a test.
pub type Env = Arc<dyn Fn(&str) -> Option<String> + Send + Sync>;

pub fn os_env() -> Env {
    Arc::new(|k: &str| std::env::var(k).ok())
}

pub fn map_env(pairs: &[(&str, &str)]) -> Env {
    let map: HashMap<String, String> = pairs
        .iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
    Arc::new(move |k: &str| map.get(k).cloned())
}

/// /hello's message when GOLDEN_GREETING is unset.
pub const DEFAULT_GREETING: &str = "hello, weyland";

/// C6: read and VALIDATED once, at startup, so a bad value stops the service before it serves.
#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    pub greeting: String,
}

/// The startup failure for an empty GOLDEN_GREETING.
pub const EMPTY_GREETING: &str = "GOLDEN_GREETING must not be empty";

pub fn settings_from(env: &Env) -> Result<Settings, String> {
    let greeting = env("GOLDEN_GREETING").unwrap_or_else(|| DEFAULT_GREETING.to_string());
    if greeting.trim().is_empty() {
        return Err(EMPTY_GREETING.to_string());
    }
    Ok(Settings { greeting })
}

/// The refusal when GOLDEN_DATABASE_URL is set in a build without the `backends` feature.
pub const BUILT_WITHOUT_BACKENDS: &str =
    "GOLDEN_DATABASE_URL is set but this binary was built without backends: build with --features backends";

/// The store the env asks for: in-memory when no backend is configured. Without the `backends` feature a configured
/// backend is a startup failure, never a silent fallback to memory.
pub fn store_from_env(env: &Env) -> Result<Arc<dyn ItemStore>, String> {
    match env("GOLDEN_DATABASE_URL").filter(|u| !u.is_empty()) {
        None => Ok(Arc::new(InMemoryItemStore::default())),
        #[cfg(feature = "backends")]
        Some(url) => Ok(backends::compose(url, env)),
        #[cfg(not(feature = "backends"))]
        Some(_) => Err(BUILT_WITHOUT_BACKENDS.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_default_validate_and_refuse_an_empty_greeting() {
        assert_eq!(
            settings_from(&map_env(&[])).unwrap().greeting,
            DEFAULT_GREETING
        );
        assert_eq!(
            settings_from(&map_env(&[("GOLDEN_GREETING", "hi")]))
                .unwrap()
                .greeting,
            "hi"
        );
        assert_eq!(
            settings_from(&map_env(&[("GOLDEN_GREETING", " ")])).unwrap_err(),
            EMPTY_GREETING
        );
    }

    #[cfg(not(feature = "backends"))]
    #[test]
    fn a_backend_in_a_build_without_backends_is_refused() {
        assert!(store_from_env(&map_env(&[])).is_ok());
        let err = store_from_env(&map_env(&[("GOLDEN_DATABASE_URL", "postgresql://x")]))
            .err()
            .unwrap();
        assert_eq!(err, BUILT_WITHOUT_BACKENDS);
    }
}
