//! Golden path — Rust / Actix Web 4 (B153; deep contract v2, B265). Runnable, ephemeral, extendable.
//!
//! The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
//! (docs/concepts/golden-path-capabilities.md), each row in Actix's own idiom; the framework-neutral half is the shared
//! crate (golden-shared, synced into shared/):
//!
//!   C1 routing      App routes: GET /items?limit&offset, GET /items/{id}, POST /items
//!   C2 validation   the `web::Json<Value>` extractor (its `JsonConfig` error handler is the 422) + `validator` rules
//!   C3 errors       handlers return `Failure`, a `ResponseError`; one `from_fn` middleware writes the envelope (it
//!                   reads the error back off the response) and catches a panic; `default_service` is the 404
//!   C4 middleware   `middleware::from_fn`: X-Request-ID + one JSON access-log line per request
//!   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by `match_pattern()`
//!   C6 config       shared::settings_from: an empty GOLDEN_GREETING stops startup
//!   C7 DI           `web::Data<AppState>`: the store, settings, metrics and log are injected
//!   C8 lifecycle    serve: listen, open the store, flip /ready; SIGTERM drains (`ServerHandle::stop(true)`), then closes
//!   C9 tests        `actix_web::test`, one per row (the shared contract harness)
//!   C10 OpenAPI     skipped: Actix produces no native document
//!   C11 tracing     a server span per request, named with the route pattern once routing has matched
//!
//! Scaffold FROM it: scripts/new-service.sh rust/actix <your-service>.
use actix_web::body::{BoxBody, MessageBody};
use actix_web::dev::{ServiceRequest, ServiceResponse};
use actix_web::http::header::{self, HeaderValue};
use actix_web::http::StatusCode;
use actix_web::middleware::{self, Next};
use actix_web::{web, App, HttpRequest, HttpResponse, HttpServer, ResponseError};
use golden_shared::{
    self as shared, ApiError, Env, ItemStore, Log, Metrics, SdkTracerProvider, Settings, Stop,
    StoreError,
};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;
use tokio::sync::Notify;

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const SERVICE_NAME: &str = "golden-rust-actix";

/// The drain test's in-flight request: the handler signals it entered, then waits to be released.
#[derive(Default)]
struct SlowGate {
    entered: Notify,
    release: Notify,
}

/// C7: everything a handler needs, injected through `web::Data`.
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
#[derive(Debug, Clone)]
struct Failure {
    api: ApiError,
    detail: Option<String>,
}

impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        self.api.fmt(f)
    }
}

impl ResponseError for Failure {
    fn status_code(&self) -> StatusCode {
        StatusCode::from_u16(self.api.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR)
    }

    fn error_response(&self) -> HttpResponse {
        HttpResponse::new(self.status_code())
    }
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
            detail: Some(e.0), // the detail goes to the log, never to the client
        }
    }
}

type Answer = Result<HttpResponse, Failure>;

fn envelope(api: &ApiError, rid: &str) -> HttpResponse {
    HttpResponse::build(
        StatusCode::from_u16(api.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR),
    )
    .json(shared::envelope(api, rid))
}

/// C3 + C4 + C5 + C11: the request id, the span, the envelope for any failure or panic, the access line and metrics.
async fn contract_layer(
    req: ServiceRequest,
    next: Next<impl MessageBody + 'static>,
) -> Result<ServiceResponse<BoxBody>, actix_web::Error> {
    let st = req
        .app_data::<web::Data<AppState>>()
        .expect("AppState is registered")
        .clone();
    let start = Instant::now();
    let rid = shared::request_id(
        req.headers()
            .get(shared::REQUEST_ID_HEADER)
            .and_then(|v| v.to_str().ok()),
    );
    let (method, path) = (req.method().to_string(), req.path().to_string());
    let mut span = st
        .tracing
        .as_ref()
        .map(|p| shared::start_server_span(p, &method, ""));
    // The request is never cloned before routing: actix's router needs it uniquely owned (a clone panics in
    // `match_info_mut`). So an error or a panic below `next` has no request left to answer with: it is returned as an
    // `InternalError` whose response is already the envelope, counted under "unmatched".
    let early = |api: ApiError, detail: String| {
        (st.log)(shared::error_line(&rid, &detail));
        let mut res = envelope(&api, &rid);
        if let Ok(v) = HeaderValue::from_str(&rid) {
            res.headers_mut().insert(
                header::HeaderName::from_static(shared::REQUEST_ID_HEADER),
                v,
            );
        }
        st.metrics.observe("", api.status, start.elapsed());
        (st.log)(shared::access_line(
            &method,
            &path,
            api.status,
            &rid,
            start.elapsed(),
        ));
        actix_web::error::InternalError::from_response(detail, res).into()
    };
    let mut res = match shared::catch_unwind(next.call(req)).await {
        Ok(Ok(res)) => res.map_into_boxed_body(),
        Ok(Err(e)) => return Err(early(shared::internal(), e.to_string())),
        Err(msg) => return Err(early(shared::internal(), format!("panic: {msg}"))),
    };
    let failure = res
        .response()
        .error()
        .and_then(|e| e.as_error::<Failure>())
        .cloned();
    if let Some(failure) = failure {
        if let Some(detail) = &failure.detail {
            (st.log)(shared::error_line(&rid, detail));
        }
        res = ServiceResponse::new(res.request().clone(), envelope(&failure.api, &rid));
    }
    if let Ok(v) = HeaderValue::from_str(&rid) {
        res.headers_mut().insert(
            header::HeaderName::from_static(shared::REQUEST_ID_HEADER),
            v,
        );
    }
    let route = res
        .request()
        .match_pattern()
        .map(|p| shared::template(&p))
        .unwrap_or_default();
    if let (Some(span), false) = (span.as_mut(), route.is_empty()) {
        shared::name_server_span(span, &method, &route);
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
    Ok(res)
}

async fn health() -> HttpResponse {
    HttpResponse::Ok().json(json!({"status": "ok"}))
}

async fn ready(st: web::Data<AppState>) -> Answer {
    if !st.ready.load(Ordering::SeqCst) {
        return Err(shared::not_ready().into());
    }
    Ok(HttpResponse::Ok().json(json!({"status": "ready"})))
}

async fn hello(st: web::Data<AppState>) -> HttpResponse {
    st.metrics.hello.inc();
    HttpResponse::Ok().json(json!({"service": SERVICE_NAME, "message": st.settings.greeting}))
}

async fn metrics(st: web::Data<AppState>) -> HttpResponse {
    let (content_type, text) = st.metrics.render();
    HttpResponse::Ok().content_type(content_type).body(text)
}

async fn list_items(st: web::Data<AppState>, q: web::Query<HashMap<String, String>>) -> Answer {
    let limit = shared::int_param("limit", q.get("limit").map(String::as_str), 20, 1, 100)?;
    let offset = shared::int_param(
        "offset",
        q.get("offset").map(String::as_str),
        0,
        0,
        i64::from(i32::MAX),
    )?;
    let items = st.store.list(limit, offset).await?;
    Ok(HttpResponse::Ok().json(shared::page(&items, limit, offset)))
}

async fn get_item(st: web::Data<AppState>, raw: web::Path<String>) -> Answer {
    let id = shared::item_id(&raw)?;
    match st.store.get(id).await? {
        Some(item) => Ok(HttpResponse::Ok().json(item)),
        None => Err(shared::not_found(format!("item {id} not found")).into()),
    }
}

async fn create_item(st: web::Data<AppState>, body: web::Json<Value>) -> Answer {
    let item = shared::item_in(&body)?;
    let made = st.store.create(&item.name, &item.tags).await?;
    Ok(HttpResponse::Created().json(made))
}

async fn no_route(req: HttpRequest) -> Answer {
    Err(shared::not_found(format!("no route for {} {}", req.method(), req.path())).into())
}

async fn boom() -> Answer {
    Err(StoreError("secret detail".into()).into())
}

async fn deliberate_panic() -> HttpResponse {
    panic!("deliberate")
}

async fn slow(st: web::Data<AppState>) -> HttpResponse {
    if let Some(gate) = &st.slow {
        gate.entered.notify_one();
        gate.release.notified().await;
    }
    HttpResponse::Ok().json(json!({"done": true}))
}

/// The routes, on a config so the server and the tests build the same app.
fn configure(st: AppState, test_routes: bool) -> impl Fn(&mut web::ServiceConfig) + Clone {
    move |cfg: &mut web::ServiceConfig| {
        cfg.app_data(web::Data::new(st.clone()))
            // C2: a body that is not JSON is the 422, not actix's bare 400
            .app_data(
                web::JsonConfig::default()
                    .error_handler(|_, _| Failure::from(shared::malformed_json()).into()),
            )
            .route("/health", web::get().to(health))
            .route("/ready", web::get().to(ready))
            .route("/hello", web::get().to(hello))
            .route("/metrics", web::get().to(metrics))
            .route("/items", web::get().to(list_items))
            .route("/items", web::post().to(create_item))
            .route("/items/{id}", web::get().to(get_item));
        if test_routes {
            cfg.route("/boom", web::get().to(boom))
                .route("/panic", web::get().to(deliberate_panic))
                .route("/slow", web::get().to(slow));
        }
        cfg.default_service(web::to(no_route));
    }
}

/// C8: serve until `stop`; the store opens while the server listens (/ready is 503 until then), and closes after
/// the drain. 0 on a clean stop, 1 if the store could not open or the server failed.
async fn serve(
    listener: std::net::TcpListener,
    st: AppState,
    test_routes: bool,
    stop: Stop,
    err: Log,
) -> i32 {
    let (store, ready) = (st.store.clone(), st.ready.clone());
    let routes = configure(st, test_routes);
    let server = match HttpServer::new(move || {
        App::new()
            .wrap(middleware::from_fn(contract_layer))
            .configure(routes.clone())
    })
    .workers(2)
    .disable_signals() // SIGTERM is `stop`'s job, so the drain is ours
    .shutdown_timeout(20)
    .listen(listener)
    {
        Ok(s) => s.run(),
        Err(e) => {
            err(format!("{SERVICE_NAME} failed to start: {e}"));
            return 1;
        }
    };
    let handle = server.handle();
    let (fail_tx, fail_rx) = tokio::sync::oneshot::channel::<()>();
    let draining = ready.clone();
    let stopper = actix_web::rt::spawn(async move {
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
        handle.stop(true).await;
    });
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
    stopper.abort();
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
    let listener = match std::net::TcpListener::bind(format!("0.0.0.0:{port}")) {
        Ok(l) => l,
        Err(e) => return fail(format!("cannot listen on port {port}: {e}")),
    };
    let addr = listener
        .local_addr()
        .map(|a| a.to_string())
        .unwrap_or_default();
    out(json!({"event": "started", "service": SERVICE_NAME, "addr": addr}).to_string());
    let st = AppState {
        settings,
        store,
        metrics: Arc::new(Metrics::default()),
        log: out.clone(),
        ready: Arc::new(AtomicBool::new(false)),
        tracing: tracing.clone(),
        slow: None,
    };
    let code = serve(listener, st, false, stop, err).await;
    if let Some(provider) = tracing {
        let _ = actix_web::rt::task::spawn_blocking(move || provider.shutdown()).await;
        // flush the last spans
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

#[actix_web::main]
async fn main() {
    let out: Log = Arc::new(|l| println!("{l}"));
    let err: Log = Arc::new(|l| eprintln!("{l}"));
    let code = run(shared::os_env(), out, err, Box::pin(shutdown_signal())).await;
    std::process::exit(code);
}

#[cfg(test)]
mod tests {
    use super::*;
    use actix_web::test as atest;
    use golden_shared::contract::{LocalFut, Options, TestApp, TestRequest, TestResponse};
    use std::io::{Read, Write};
    use std::time::Duration;

    /// This path's app for the shared harness, driven through Actix's own test idiom (`actix_web::test`). Each call
    /// builds the service from the same state (the store, metrics and readiness live in it), so nothing is lost.
    struct ActixApp {
        st: AppState,
    }

    impl TestApp for ActixApp {
        fn call(&self, req: TestRequest) -> LocalFut<'_, TestResponse> {
            let st = self.st.clone();
            Box::pin(async move {
                let app = atest::init_service(
                    App::new()
                        .wrap(middleware::from_fn(contract_layer))
                        .configure(configure(st, true)),
                )
                .await;
                let method = actix_web::http::Method::from_bytes(req.method.as_bytes()).unwrap();
                let mut r = atest::TestRequest::default().method(method).uri(&req.path);
                if let Some(body) = req.body {
                    r = r
                        .insert_header((header::CONTENT_TYPE, "application/json"))
                        .set_payload(body);
                }
                if let Some(rid) = &req.request_id {
                    r = r.insert_header((shared::REQUEST_ID_HEADER, rid.as_str()));
                }
                // try_call_service, as a real server would answer: an Err from the service is its error response
                let res = match atest::try_call_service(&app, r.to_request()).await {
                    Ok(res) => res.into_parts().1,
                    Err(e) => e.error_response(),
                };
                let status = res.status().as_u16();
                let request_id = res
                    .headers()
                    .get(shared::REQUEST_ID_HEADER)
                    .and_then(|v| v.to_str().ok())
                    .map(str::to_string);
                let bytes = actix_web::body::to_bytes(res.into_body())
                    .await
                    .unwrap_or_default();
                TestResponse {
                    status,
                    body: String::from_utf8_lossy(&bytes).to_string(),
                    request_id,
                }
            })
        }

        fn set_ready(&self, ready: bool) {
            self.st.ready.store(ready, Ordering::SeqCst);
        }

        fn close(&self) -> LocalFut<'_, ()> {
            Box::pin(async move {
                let _ = self.st.store.close().await;
            })
        }
    }

    fn test_app(o: Options) -> LocalFut<'static, Box<dyn TestApp>> {
        Box::pin(async move {
            o.store
                .open()
                .await
                .expect("the integration tier: an unreachable backend is a failure");
            let st = AppState {
                settings: o.settings,
                store: o.store,
                metrics: Arc::new(Metrics::default()),
                log: o.log,
                ready: Arc::new(AtomicBool::new(true)),
                tracing: o.tracing,
                slow: None,
            };
            Box::new(ActixApp { st }) as Box<dyn TestApp>
        })
    }

    fn run_boxed(env: Env, out: Log, err: Log, stop: Stop) -> LocalFut<'static, i32> {
        Box::pin(run(env, out, err, stop))
    }

    golden_shared::contract_tests!(
        #[actix_web::test]
        test_app,
        SERVICE_NAME
    );
    golden_shared::run_tests!(
        #[actix_web::test]
        run_boxed
    );
    #[cfg(feature = "backends")]
    golden_shared::integration_tests!(
        #[actix_web::test]
        test_app
    );

    /// C8: SIGTERM (stop) drains an in-flight request before the store closes.
    #[actix_web::test]
    async fn shutdown_drains_an_in_flight_request_before_the_store_closes() {
        let store = Arc::new(shared::InMemoryItemStore::default());
        let gate = Arc::new(SlowGate::default());
        let st = AppState {
            settings: shared::settings_from(&shared::map_env(&[])).unwrap(),
            store: store.clone(),
            metrics: Arc::new(Metrics::default()),
            log: Arc::new(|_| {}),
            ready: Arc::new(AtomicBool::new(false)),
            tracing: None,
            slow: Some(gate.clone()),
        };
        let ready = st.ready.clone();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (stop_tx, stop_rx) = tokio::sync::oneshot::channel::<()>();
        let stop: Stop = Box::pin(async move {
            let _ = stop_rx.await;
        });
        let server = actix_web::rt::spawn(serve(listener, st, true, stop, Arc::new(|_| {})));
        let client = std::thread::spawn(move || {
            let mut s = std::net::TcpStream::connect(addr).unwrap();
            s.set_read_timeout(Some(Duration::from_secs(30))).unwrap();
            write!(
                s,
                "GET /slow HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n"
            )
            .unwrap();
            let mut text = String::new();
            s.read_to_string(&mut text).unwrap();
            text
        });
        let deadline = Duration::from_secs(30); // a broken server fails this test, never hangs it
        tokio::time::timeout(deadline, gate.entered.notified())
            .await
            .expect("the slow request never reached its handler");
        stop_tx.send(()).unwrap(); // SIGTERM
        tokio::time::sleep(Duration::from_millis(100)).await;
        assert!(
            !store.is_closed(),
            "the store closed while a request was in flight"
        );
        assert!(!ready.load(Ordering::SeqCst), "draining is not ready");
        gate.release.notify_one();
        let text = tokio::time::timeout(
            deadline,
            actix_web::rt::task::spawn_blocking(move || client.join().unwrap()),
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
