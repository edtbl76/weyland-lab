// GENERATED from golden-paths-shared/rust/shared/src/panic.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! A handler panic is the service's 500, never a dropped connection (C3). Axum and Actix do not catch one on their
//! own; their error middleware wraps the rest of the chain in `catch_unwind`. Std only: the future is pinned in a box,
//! so polling it needs no `unsafe`.
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh).

use std::future::Future;
use std::panic::{self, AssertUnwindSafe};
use std::pin::Pin;
use std::task::{Context, Poll};

/// Runs `fut`, turning a panic while it is polled into `Err(the panic message)`.
pub fn catch_unwind<F: Future>(fut: F) -> CatchUnwind<F> {
    CatchUnwind(Box::pin(fut))
}

pub struct CatchUnwind<F>(Pin<Box<F>>);

impl<F: Future> Future for CatchUnwind<F> {
    type Output = Result<F::Output, String>;

    fn poll(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        let inner = self.0.as_mut();
        match panic::catch_unwind(AssertUnwindSafe(|| inner.poll(cx))) {
            Ok(Poll::Ready(v)) => Poll::Ready(Ok(v)),
            Ok(Poll::Pending) => Poll::Pending,
            Err(p) => Poll::Ready(Err(p
                .downcast_ref::<&str>()
                .map(|s| s.to_string())
                .or_else(|| p.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "a panic with no message".to_string()))),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_panic_becomes_its_message_and_a_value_passes_through() {
        assert_eq!(catch_unwind(async { 7 }).await, Ok(7));
        let r: Result<(), String> = catch_unwind(async { panic!("deliberate") }).await;
        assert_eq!(r, Err("deliberate".to_string()));
        let r: Result<(), String> =
            catch_unwind(async { panic!("{}", String::from("owned")) }).await;
        assert_eq!(r, Err("owned".to_string()));
    }
}
