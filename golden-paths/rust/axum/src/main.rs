//! Golden path — Rust / Axum 0.8 (B153; deep contract v2, B265). Runnable, ephemeral, extendable.
//!
//! The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
//! (docs/concepts/golden-path-capabilities.md), each row in Axum's own idiom; the framework-neutral half is the shared
//! crate (golden-shared, synced into shared/):
//!
//!   C1 routing      Router: GET /items?limit&offset, GET /items/{id}, POST /items
//!   C2 validation   the `Json<Value>` extractor (its rejection is the 422) + `validator` rules (shared::item_in)
//!   C3 errors       handlers return `Failure`, an `IntoResponse` carrying the ApiError; one middleware writes the
//!                   envelope and catches a panic; `fallback` / `method_not_allowed_fallback` are the 404 / 405
//!   C4 middleware   `middleware::from_fn_with_state`: X-Request-ID + one JSON access-log line per request
//!   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by `MatchedPath`
//!   C6 config       shared::settings_from: an empty GOLDEN_GREETING stops startup
//!   C7 DI           `State<AppState>`: the store, settings, metrics and log are injected
//!   C8 lifecycle    serve: listen, open the store, flip /ready; SIGTERM drains (`with_graceful_shutdown`), then closes
//!   C9 tests        `tower::ServiceExt::oneshot`, one per row (the shared contract harness)
//!   C10 OpenAPI     skipped: Axum produces no native document
//!   C11 tracing     a server span per request named with `MatchedPath`, when OTEL_EXPORTER_OTLP_ENDPOINT is set
//!
//! Scaffold FROM it: scripts/new-service.sh rust/axum <your-service>.
use axum::extract::rejection::JsonRejection;
use axum::extract::{MatchedPath, Path, Query, Request, State};
use axum::http::{header, HeaderValue, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use golden_shared::{
    self as shared, ApiError, Env, ItemStore, Log, Metrics, SdkTracerProvider, Settings, Stop,
    StoreError,
};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;
use tokio::net::TcpListener;
use tokio::sync::Notify;

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const SERVICE_NAME: &str = "golden-rust-axum";

/// The drain test's in-flight request: the handler signals it entered, then waits to be released.
#[derive(Default)]
struct SlowGate {
    entered: Notify,
    release: Notify,
}

/// C7: everything a handler needs, injected through `State`.
#[derive(Clone)]
struct AppState {
    settings: Settings,
    store: Arc<dyn ItemStore>,
    metrics: Arc<Metrics>,
    log: Log,
    ready: Arc<AtomicBool>,
    tracing: Option<SdkTracerProvider>,
    slow: Option<Arc<SlowGate>>,
}

/// C3: a handler's failure; the middleware turns it into the envelope (it alone knows the request id).
#[derive(Clone)]
struct Failure {
    api: ApiError,
    detail: Option<String>,
}

impl From<ApiError> for Failure {
    fn from(api: ApiError) -> Self {
        Failure { api, detail: None }
    }
}

impl From<StoreError> for Failure {
    fn from(e: StoreError) -> Self {
        Failure {
            api: shared::internal(),
            detail: Some(e.0),
        } // the detail goes to the log, never to the client
    }
}

impl IntoResponse for Failure {
    fn into_response(self) -> Response {
        let mut res = StatusCode::from_u16(self.api.status)
            .unwrap_or(StatusCode::INTERNAL_SERVER_ERROR)
            .into_response();
        res.extensions_mut().insert(self);
        res
    }
}

type Answer = Result<Response, Failure>;

fn envelope(api: &ApiError, rid: &str) -> Response {
    let status = StatusCode::from_u16(api.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    (status, Json(shared::envelope(api, rid))).into_response()
}

/// C3 + C4 + C5 + C11: the request id, the span, the envelope for any failure or panic, the access line and metrics.
async fn contract_layer(State(st): State<AppState>, req: Request, next: Next) -> Response {
    let start = Instant::now();
    let rid = shared::request_id(
        req.headers()
            .get(shared::REQUEST_ID_HEADER)
            .and_then(|v| v.to_str().ok()),
    );
    let route = req
        .extensions()
        .get::<MatchedPath>()
        .map(|m| shared::template(m.as_str()))
        .unwrap_or_default();
    let (method, path) = (req.method().to_string(), req.uri().path().to_string());
    let span = st
        .tracing
        .as_ref()
        .map(|p| shared::start_server_span(p, &method, &route));
    let mut res = match shared::catch_unwind(next.run(req)).await {
        Ok(res) => res,
        Err(msg) => {
            (st.log)(shared::error_line(&rid, &format!("panic: {msg}")));
            envelope(&shared::internal(), &rid)
        }
    };
    if let Some(failure) = res.extensions_mut().remove::<Failure>() {
        if let Some(detail) = &failure.detail {
            (st.log)(shared::error_line(&rid, detail));
        }
        res = envelope(&failure.api, &rid);
    }
    if let Ok(v) = HeaderValue::from_str(&rid) {
        res.headers_mut().insert(shared::REQUEST_ID_HEADER, v);
    }
    let status = res.status().as_u16();
    st.metrics.observe(&route, status, start.elapsed());
    (st.log)(shared::access_line(
        &method,
        &path,
        status,
        &rid,
        start.elapsed(),
    ));
    drop(span); // ends the span
    res
}

async fn health() -> Json<Value> {
    Json(json!({"status": "ok"}))
}

async fn ready(State(st): State<AppState>) -> Answer {
    if !st.ready.load(Ordering::SeqCst) {
        return Err(shared::not_ready().into());
    }
    Ok(Json(json!({"status": "ready"})).into_response())
}

async fn hello(State(st): State<AppState>) -> Json<Value> {
    st.metrics.hello.inc();
    Json(json!({"service": SERVICE_NAME, "message": st.settings.greeting}))
}

async fn metrics(State(st): State<AppState>) -> Response {
    let (content_type, text) = st.metrics.render();
    ([(header::CONTENT_TYPE, content_type)], text).into_response()
}

async fn list_items(
    State(st): State<AppState>,
    Query(q): Query<HashMap<String, String>>,
) -> Answer {
    let limit = shared::int_param("limit", q.get("limit").map(String::as_str), 20, 1, 100)?;
    let offset = shared::int_param(
        "offset",
        q.get("offset").map(String::as_str),
        0,
        0,
        i64::from(i32::MAX),
    )?;
    let items = st.store.list(limit, offset).await?;
    Ok(Json(shared::page(&items, limit, offset)).into_response())
}

async fn get_item(State(st): State<AppState>, Path(raw): Path<String>) -> Answer {
    let id = shared::item_id(&raw)?;
    match st.store.get(id).await? {
        Some(item) => Ok(Json(item).into_response()),
        None => Err(shared::not_found(format!("item {id} not found")).into()),
    }
}

async fn create_item(
    State(st): State<AppState>,
    body: Result<Json<Value>, JsonRejection>,
) -> Answer {
    let Json(body) = body.map_err(|_| Failure::from(shared::malformed_json()))?;
    let item = shared::item_in(&body)?;
    let made = st.store.create(&item.name, &item.tags).await?;
    Ok((StatusCode::CREATED, Json(made)).into_response())
}

async fn no_route(req: Request) -> Failure {
    shared::not_found(format!(
        "no route for {} {}",
        req.method(),
        req.uri().path()
    ))
    .into()
}

async fn wrong_method() -> Failure {
    shared::method_not_allowed().into()
}

async fn boom() -> Answer {
    Err(StoreError("secret detail".into()).into())
}

async fn deliberate_panic() -> Response {
    panic!("deliberate")
}

async fn slow(State(st): State<AppState>) -> Json<Value> {
    if let Some(gate) = &st.slow {
        gate.entered.notify_one();
        gate.release.notified().await;
    }
    Json(json!({"done": true}))
}

fn app(st: AppState, test_routes: bool) -> Router {
    let mut r = Router::new()
        .route("/health", get(health))
        .route("/ready", get(ready))
        .route("/hello", get(hello))
        .route("/metrics", get(metrics))
        .route("/items", get(list_items).post(create_item))
        .route("/items/{id}", get(get_item));
    if test_routes {
        r = r
            .route("/boom", get(boom))
            .route("/panic", get(deliberate_panic))
            .route("/slow", get(slow));
    }
    r.fallback(no_route)
        .method_not_allowed_fallback(wrong_method)
        .layer(middleware::from_fn_with_state(st.clone(), contract_layer))
        .with_state(st)
}

/// C8: serve until `stop`; the store opens while the server listens (/ready is 503 until then), and closes after
/// the drain. 0 on a clean stop, 1 if the store could not open or the server failed.
async fn serve(
    listener: TcpListener,
    app: Router,
    store: Arc<dyn ItemStore>,
    ready: Arc<AtomicBool>,
    stop: Stop,
    err: Log,
) -> i32 {
    let (fail_tx, fail_rx) = tokio::sync::oneshot::channel::<()>();
    let draining = ready.clone();
    let shutdown = async move {
        tokio::select! {
            _ = stop => {}
            // Only a sent failure stops the server: a successful open DROPS the sender, which also completes the
            // receiver (with an error), and that must not read as "shut down".
            _ = async {
                if fail_rx.await.is_err() {
                    std::future::pending::<()>().await;
                }
            } => {}
        }
        draining.store(false, Ordering::SeqCst); // stop being ready, then drain
    };
    let server = std::future::IntoFuture::into_future(
        axum::serve(listener, app).with_graceful_shutdown(shutdown),
    );
    let opening = async {
        match store.open().await {
            Ok(()) => {
                ready.store(true, Ordering::SeqCst);
                true
            }
            Err(e) => {
                err(format!("{SERVICE_NAME} failed to start: {e}"));
                let _ = fail_tx.send(());
                false
            }
        }
    };
    let (served, opened) = tokio::join!(server, opening);
    let closed = store.close().await;
    match (served, opened, closed) {
        (Ok(()), true, Ok(())) => 0,
        (served, _, closed) => {
            if let Err(e) = served {
                err(format!("{SERVICE_NAME}: {e}"));
            }
            if let Err(e) = closed {
                err(format!("{SERVICE_NAME}: {e}"));
            }
            1
        }
    }
}

/// The whole service: validated settings (C6), the store (C7), tracing (C11), then serve until `stop` (C8).
async fn run(env: Env, out: Log, err: Log, stop: Stop) -> i32 {
    let fail = |e: String| {
        err(format!("{SERVICE_NAME} failed to start: {e}"));
        1
    };
    let settings = match shared::settings_from(&env) {
        Ok(s) => s,
        Err(e) => return fail(e),
    };
    let store = match shared::store_from_env(&env) {
        Ok(s) => s,
        Err(e) => return fail(e),
    };
    let tracing = match shared::tracing_from(&env, SERVICE_NAME) {
        Ok(t) => t,
        Err(e) => return fail(e),
    };
    let port = env("PORT")
        .filter(|p| !p.is_empty())
        .unwrap_or_else(|| "8080".into());
    let listener = match TcpListener::bind(format!("0.0.0.0:{port}")).await {
        Ok(l) => l,
        Err(e) => return fail(format!("cannot listen on port {port}: {e}")),
    };
    let addr = listener
        .local_addr()
        .map(|a| a.to_string())
        .unwrap_or_default();
    out(json!({"event": "started", "service": SERVICE_NAME, "addr": addr}).to_string());
    let ready = Arc::new(AtomicBool::new(false));
    let st = AppState {
        settings,
        store: store.clone(),
        metrics: Arc::new(Metrics::default()),
        log: out.clone(),
        ready: ready.clone(),
        tracing: tracing.clone(),
        slow: None,
    };
    let code = serve(listener, app(st, false), store, ready, stop, err).await;
    if let Some(provider) = tracing {
        let _ = tokio::task::spawn_blocking(move || provider.shutdown()).await; // flush the last spans
    }
    code
}

async fn shutdown_signal() {
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        .expect("a SIGTERM handler");
    tokio::select! {
        _ = term.recv() => {}
        _ = tokio::signal::ctrl_c() => {}
    }
}

#[tokio::main]
async fn main() {
    let out: Log = Arc::new(|l| println!("{l}"));
    let err: Log = Arc::new(|l| eprintln!("{l}"));
    let code = run(shared::os_env(), out, err, Box::pin(shutdown_signal())).await;
    std::process::exit(code);
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use golden_shared::contract::{LocalFut, Options, TestApp, TestRequest, TestResponse};
    use http_body_util::BodyExt;
    use std::io::{Read, Write};
    use tower::ServiceExt; // for `oneshot`

    /// This path's app for the shared harness, driven through Axum's own test idiom (`oneshot`).
    struct AxumApp {
        router: Router,
        ready: Arc<AtomicBool>,
        store: Arc<dyn ItemStore>,
    }

    impl TestApp for AxumApp {
        fn call(&self, req: TestRequest) -> LocalFut<'_, TestResponse> {
            let router = self.router.clone();
            Box::pin(async move {
                let mut b = axum::http::Request::builder()
                    .method(req.method)
                    .uri(&req.path);
                if req.body.is_some() {
                    b = b.header(header::CONTENT_TYPE, "application/json");
                }
                if let Some(rid) = &req.request_id {
                    b = b.header(shared::REQUEST_ID_HEADER, rid);
                }
                let res = router
                    .oneshot(b.body(Body::from(req.body.unwrap_or_default())).unwrap())
                    .await
                    .unwrap();
                let status = res.status().as_u16();
                let request_id = res
                    .headers()
                    .get(shared::REQUEST_ID_HEADER)
                    .and_then(|v| v.to_str().ok())
                    .map(str::to_string);
                let bytes = res.into_body().collect().await.unwrap().to_bytes();
                TestResponse {
                    status,
                    body: String::from_utf8_lossy(&bytes).to_string(),
                    request_id,
                }
            })
        }

        fn set_ready(&self, ready: bool) {
            self.ready.store(ready, Ordering::SeqCst);
        }

        fn close(&self) -> LocalFut<'_, ()> {
            Box::pin(async move {
                let _ = self.store.close().await;
            })
        }
    }

    fn test_app(o: Options) -> LocalFut<'static, Box<dyn TestApp>> {
        Box::pin(async move {
            o.store
                .open()
                .await
                .expect("the integration tier: an unreachable backend is a failure");
            let ready = Arc::new(AtomicBool::new(true));
            let st = AppState {
                settings: o.settings,
                store: o.store.clone(),
                metrics: Arc::new(Metrics::default()),
                log: o.log,
                ready: ready.clone(),
                tracing: o.tracing,
                slow: None,
            };
            Box::new(AxumApp {
                router: app(st, true),
                ready,
                store: o.store,
            }) as Box<dyn TestApp>
        })
    }

    fn run_boxed(env: Env, out: Log, err: Log, stop: Stop) -> LocalFut<'static, i32> {
        Box::pin(run(env, out, err, stop))
    }

    golden_shared::contract_tests!(
        #[tokio::test]
        test_app,
        SERVICE_NAME
    );
    golden_shared::run_tests!(
        #[tokio::test]
        run_boxed
    );
    #[cfg(feature = "backends")]
    golden_shared::integration_tests!(
        #[tokio::test]
        test_app
    );

    /// C8: SIGTERM (stop) drains an in-flight request before the store closes.
    #[tokio::test]
    async fn shutdown_drains_an_in_flight_request_before_the_store_closes() {
        let store = Arc::new(shared::InMemoryItemStore::default());
        let gate = Arc::new(SlowGate::default());
        let ready = Arc::new(AtomicBool::new(false));
        let st = AppState {
            settings: shared::settings_from(&shared::map_env(&[])).unwrap(),
            store: store.clone(),
            metrics: Arc::new(Metrics::default()),
            log: Arc::new(|_| {}),
            ready: ready.clone(),
            tracing: None,
            slow: Some(gate.clone()),
        };
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (stop_tx, stop_rx) = tokio::sync::oneshot::channel::<()>();
        let stop: Stop = Box::pin(async move {
            let _ = stop_rx.await;
        });
        let server = tokio::spawn(serve(
            listener,
            app(st, true),
            store.clone(),
            ready.clone(),
            stop,
            Arc::new(|_| {}),
        ));
        let client = std::thread::spawn(move || {
            let mut s = std::net::TcpStream::connect(addr).unwrap();
            s.set_read_timeout(Some(std::time::Duration::from_secs(30)))
                .unwrap();
            write!(
                s,
                "GET /slow HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n"
            )
            .unwrap();
            let mut text = String::new();
            s.read_to_string(&mut text).unwrap();
            text
        });
        let deadline = std::time::Duration::from_secs(30); // a broken server fails this test, never hangs it
        tokio::time::timeout(deadline, gate.entered.notified())
            .await
            .expect("the slow request never reached its handler");
        stop_tx.send(()).unwrap(); // SIGTERM
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        assert!(
            !store.is_closed(),
            "the store closed while a request was in flight"
        );
        assert!(!ready.load(Ordering::SeqCst), "draining is not ready");
        gate.release.notify_one();
        let text = tokio::time::timeout(
            deadline,
            tokio::task::spawn_blocking(move || client.join().unwrap()),
        )
        .await
        .expect("the in-flight request never finished")
        .unwrap();
        assert!(
            text.starts_with("HTTP/1.1 200") && text.ends_with(r#"{"done":true}"#),
            "{text}"
        );
        assert_eq!(
            tokio::time::timeout(deadline, server)
                .await
                .expect("serve never returned")
                .unwrap(),
            0
        );
        assert!(store.is_closed(), "the store closes after the drain");
    }

    /// The rust lane self-check runs `cargo test -- --ignored`: `#[ignore]` keeps it out of a normal run.
    #[test]
    #[ignore]
    fn deliberate_failure() {
        panic!("selfcheck: the golden-path rust lane must surface this failure (exit non-zero)");
    }
}
