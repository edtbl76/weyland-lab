//! Golden path — Rust / Rocket 0.5 (B153; deep contract v2, B265). Runnable, ephemeral, extendable.
//!
//! The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
//! (docs/concepts/golden-path-capabilities.md), each row in Rocket's own idiom; the framework-neutral half is the
//! shared crate (golden-shared, synced into shared/):
//!
//!   C1 routing      routes: GET /items?<limit>&<offset>, GET /items/<id>, POST /items
//!   C2 validation   the `Json<Value>` data guard (its error is the 422) + `validator` rules (shared::item_in)
//!   C3 errors       handlers return `Failure`, a `Responder` that records itself and forwards its status to a
//!                   catcher; the default catcher writes the envelope (a 500 with no failure recorded is a panic, which
//!                   Rocket catches)
//!   C4 middleware   a fairing (on_request / on_response): X-Request-ID + one JSON access-log line per request
//!   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the matched route's URI
//!   C6 config       shared::settings_from: an empty GOLDEN_GREETING stops startup
//!   C7 DI           managed state (`&State<AppState>`): the store, settings, metrics and log are injected
//!   C8 lifecycle    serve: listen, open the store, flip /ready; SIGTERM drains (`Shutdown` + its grace), then closes
//!   C9 tests        `rocket::local::asynchronous::Client`, one per row (the shared contract harness)
//!   C10 OpenAPI     skipped: Rocket produces no native document
//!   C11 tracing     a server span per request, named with the route once routing has matched
//!
//! Scaffold FROM it: scripts/new-service.sh rust/rocket <your-service>.
use golden_shared::{
    self as shared, ApiError, Env, ItemStore, Log, Metrics, SdkTracerProvider, ServerSpan,
    Settings, Stop, StoreError,
};
use rocket::config::{Config, LogLevel, Shutdown as ShutdownConfig};
use rocket::fairing::{Fairing, Info, Kind};
use rocket::http::{ContentType, Header, Status};
use rocket::request::Request;
use rocket::response::{self, Responder};
use rocket::serde::json::Json;
use rocket::{catch, catchers, get, post, routes, Build, Data, Response, Rocket, State};
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;
use tokio::sync::Notify;

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const SERVICE_NAME: &str = "golden-rust-rocket";

/// The drain test's in-flight request: the handler signals it entered, then waits to be released.
#[derive(Default)]
struct SlowGate {
    entered: Notify,
    release: Notify,
}

/// C7: everything a handler needs, managed by Rocket.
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

/// C3: a handler's failure; it records itself on the request and forwards its status to the catcher.
#[derive(Debug, Clone)]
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
            detail: Some(e.0), // the detail goes to the log, never to the client
        }
    }
}

/// What one request carries through Rocket: its id, start, span and any recorded failure (the request-local cache).
struct RequestCtx {
    rid: String,
    start: Instant,
    span: Mutex<Option<ServerSpan>>,
    failure: Mutex<Option<Failure>>,
}

fn ctx<'r>(req: &'r Request<'_>) -> &'r RequestCtx {
    req.local_cache(|| RequestCtx {
        rid: shared::request_id(req.headers().get_one(shared::REQUEST_ID_HEADER)),
        start: Instant::now(),
        span: Mutex::new(None),
        failure: Mutex::new(None),
    })
}

impl<'r> Responder<'r, 'static> for Failure {
    fn respond_to(self, req: &'r Request<'_>) -> response::Result<'static> {
        let status = Status::from_code(self.api.status).unwrap_or(Status::InternalServerError);
        *ctx(req).failure.lock().unwrap_or_else(|p| p.into_inner()) = Some(self);
        Err(status) // the catcher for this status writes the envelope
    }
}

type Answer<T> = Result<T, Failure>;

/// C3: every error status ends here, so every error has the one envelope.
#[catch(default)]
fn envelope(status: Status, req: &Request<'_>) -> (Status, Json<Value>) {
    let st = req
        .rocket()
        .state::<AppState>()
        .expect("AppState is managed");
    let c = ctx(req);
    let failure = c.failure.lock().unwrap_or_else(|p| p.into_inner()).take();
    let api = match (failure, status.code) {
        (Some(f), _) => {
            if let Some(detail) = &f.detail {
                (st.log)(shared::error_line(&c.rid, detail));
            }
            f.api
        }
        (None, 404) => shared::not_found(format!(
            "no route for {} {}",
            req.method(),
            req.uri().path()
        )),
        (None, 500) => {
            // Rocket answers a handler panic with a 500; nothing else here produces one without a Failure
            (st.log)(shared::error_line(&c.rid, "panic: a handler panicked"));
            shared::internal()
        }
        (None, 422 | 400) => shared::malformed_json(),
        (None, code) => ApiError {
            status: code,
            code: "http_error",
            message: status.reason_lossy().to_string(),
            fields: vec![],
        },
    };
    (status, Json(shared::envelope(&api, &c.rid)))
}

/// C4 + C5 + C11: the request id, the span, the access line and metrics.
struct Contract;

#[rocket::async_trait]
impl Fairing for Contract {
    fn info(&self) -> Info {
        Info {
            name: "deep contract v2: request id, access log, metrics, tracing",
            kind: Kind::Request | Kind::Response,
        }
    }

    async fn on_request(&self, req: &mut Request<'_>, _: &mut Data<'_>) {
        let c = ctx(req);
        if let Some(provider) = req
            .rocket()
            .state::<AppState>()
            .and_then(|st| st.tracing.as_ref())
        {
            *c.span.lock().unwrap_or_else(|p| p.into_inner()) = Some(shared::start_server_span(
                provider,
                req.method().as_str(),
                "",
            ));
        }
    }

    async fn on_response<'r>(&self, req: &'r Request<'_>, res: &mut Response<'r>) {
        let Some(st) = req.rocket().state::<AppState>() else {
            return;
        };
        let c = ctx(req);
        res.set_header(Header::new(shared::REQUEST_ID_HEADER, c.rid.clone()));
        let route = req
            .route()
            .filter(|r| !r.uri.path().is_empty())
            .map(|r| shared::template(r.uri.path()))
            .unwrap_or_default();
        // a request that ended in a catcher has no route: count it under "unmatched" unless a handler matched
        let route = if res.status().code == 404 && req.route().is_none() {
            String::new()
        } else {
            route
        };
        if let Some(mut span) = c.span.lock().unwrap_or_else(|p| p.into_inner()).take() {
            shared::name_server_span(&mut span, req.method().as_str(), &route);
        } // dropped here: the span ends
        let status = res.status().code;
        st.metrics.observe(&route, status, c.start.elapsed());
        (st.log)(shared::access_line(
            req.method().as_str(),
            req.uri().path().as_str(),
            status,
            &c.rid,
            c.start.elapsed(),
        ));
    }
}

#[get("/health")]
fn health() -> Json<Value> {
    Json(json!({"status": "ok"}))
}

#[get("/ready")]
fn ready(st: &State<AppState>) -> Answer<Json<Value>> {
    if !st.ready.load(Ordering::SeqCst) {
        return Err(shared::not_ready().into());
    }
    Ok(Json(json!({"status": "ready"})))
}

#[get("/hello")]
fn hello(st: &State<AppState>) -> Json<Value> {
    st.metrics.hello.inc();
    Json(json!({"service": SERVICE_NAME, "message": st.settings.greeting}))
}

#[get("/metrics")]
fn metrics(st: &State<AppState>) -> (ContentType, String) {
    let (_, text) = st.metrics.render();
    (
        ContentType::new("text", "plain").with_params(("version", "0.0.4")),
        text,
    )
}

#[get("/items?<limit>&<offset>")]
async fn list_items(
    st: &State<AppState>,
    limit: Option<&str>,
    offset: Option<&str>,
) -> Answer<Json<Value>> {
    let limit = shared::int_param("limit", limit, 20, 1, 100)?;
    let offset = shared::int_param("offset", offset, 0, 0, i64::from(i32::MAX))?;
    let items = st.store.list(limit, offset).await?;
    Ok(Json(shared::page(&items, limit, offset)))
}

#[get("/items/<id>")]
async fn get_item(st: &State<AppState>, id: &str) -> Answer<Json<Value>> {
    let id = shared::item_id(id)?;
    match st.store.get(id).await? {
        Some(item) => Ok(Json(json!(item))),
        None => Err(shared::not_found(format!("item {id} not found")).into()),
    }
}

#[post("/items", data = "<body>")]
async fn create_item(
    st: &State<AppState>,
    body: Result<Json<Value>, rocket::serde::json::Error<'_>>,
) -> Answer<(Status, Json<Value>)> {
    let Json(body) = body.map_err(|_| Failure::from(shared::malformed_json()))?;
    let item = shared::item_in(&body)?;
    let made = st.store.create(&item.name, &item.tags).await?;
    Ok((Status::Created, Json(json!(made))))
}

#[get("/boom")]
fn boom() -> Answer<Json<Value>> {
    Err(StoreError("secret detail".into()).into())
}

#[get("/panic")]
fn deliberate_panic() -> Json<Value> {
    panic!("deliberate")
}

#[get("/slow")]
async fn slow(st: &State<AppState>) -> Json<Value> {
    if let Some(gate) = &st.slow {
        gate.entered.notify_one();
        gate.release.notified().await;
    }
    Json(json!({"done": true}))
}

/// The app: routes, the catcher, the fairing and the managed state, on `config`.
fn app(st: AppState, config: Config, test_routes: bool) -> Rocket<Build> {
    let mut r = rocket::custom(config)
        .manage(st)
        .attach(Contract)
        .register("/", catchers![envelope])
        .mount(
            "/",
            routes![
                health,
                ready,
                hello,
                metrics,
                list_items,
                get_item,
                create_item
            ],
        );
    if test_routes {
        r = r.mount("/", routes![boom, deliberate_panic, slow]);
    }
    r
}

/// Rocket's config: the port, no logging of its own (the access line is the log), and the drain's grace period.
fn config(port: u16) -> Config {
    Config {
        address: std::net::Ipv4Addr::UNSPECIFIED.into(),
        port,
        log_level: LogLevel::Off,
        cli_colors: false,
        shutdown: ShutdownConfig {
            ctrlc: false,
            #[cfg(unix)]
            signals: Default::default(), // SIGTERM is `stop`'s job, so the drain is ours
            grace: 20,
            mercy: 5,
            ..ShutdownConfig::default()
        },
        ..Config::release_default()
    }
}

/// C8: serve until `stop`; the store opens while the server listens (/ready is 503 until then), and closes after
/// the drain. 0 on a clean stop, 1 if the store could not open or the server failed.
async fn serve(
    rocket: Rocket<Build>,
    store: Arc<dyn ItemStore>,
    ready: Arc<AtomicBool>,
    stop: Stop,
    err: Log,
) -> i32 {
    let ignited = match rocket.ignite().await {
        Ok(r) => r,
        Err(e) => {
            err(format!("{SERVICE_NAME} failed to start: {e}"));
            return 1;
        }
    };
    let shutdown = ignited.shutdown();
    let (fail_tx, fail_rx) = tokio::sync::oneshot::channel::<()>();
    let draining = ready.clone();
    let stopper = tokio::spawn(async move {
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
        shutdown.notify();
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
    let (served, opened) = tokio::join!(ignited.launch(), opening);
    stopper.abort();
    let closed = store.close().await;
    match (served, opened, closed) {
        (Ok(_), true, Ok(())) => 0,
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

/// A port to listen on: PORT, or 8080; "0" asks the OS for a free one (Rocket 0.5 reports only the configured port).
fn port_from(env: &Env) -> Result<u16, String> {
    let raw = env("PORT")
        .filter(|p| !p.is_empty())
        .unwrap_or_else(|| "8080".into());
    let port: u16 = raw
        .parse()
        .map_err(|e| format!("cannot listen on port {raw}: {e}"))?;
    if port != 0 {
        return Ok(port);
    }
    let probe =
        std::net::TcpListener::bind("127.0.0.1:0").map_err(|e| format!("no free port: {e}"))?;
    probe
        .local_addr()
        .map(|a| a.port())
        .map_err(|e| format!("no free port: {e}"))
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
    let port = match port_from(&env) {
        Ok(p) => p,
        Err(e) => return fail(e),
    };
    out(
        json!({"event": "started", "service": SERVICE_NAME, "addr": format!("0.0.0.0:{port}")})
            .to_string(),
    );
    let st = AppState {
        settings,
        store: store.clone(),
        metrics: Arc::new(Metrics::default()),
        log: out.clone(),
        ready: Arc::new(AtomicBool::new(false)),
        tracing: tracing.clone(),
        slow: None,
    };
    let ready = st.ready.clone();
    let code = serve(app(st, config(port), false), store, ready, stop, err).await;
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

#[rocket::main]
async fn main() {
    let out: Log = Arc::new(|l| println!("{l}"));
    let err: Log = Arc::new(|l| eprintln!("{l}"));
    let code = run(shared::os_env(), out, err, Box::pin(shutdown_signal())).await;
    std::process::exit(code);
}

#[cfg(test)]
mod tests {
    use super::*;
    use golden_shared::contract::{LocalFut, Options, TestApp, TestRequest, TestResponse};
    use rocket::local::asynchronous::Client;
    use std::io::{Read, Write};
    use std::time::Duration;

    /// This path's app for the shared harness, driven through Rocket's own test idiom (the local `Client`).
    struct RocketApp {
        client: Client,
        st: AppState,
    }

    impl TestApp for RocketApp {
        fn call(&self, req: TestRequest) -> LocalFut<'_, TestResponse> {
            Box::pin(async move {
                let method: rocket::http::Method =
                    req.method.parse().unwrap_or(rocket::http::Method::Get);
                let mut r = self.client.req(method, req.path);
                if let Some(body) = req.body {
                    r = r.header(ContentType::JSON).body(body);
                }
                if let Some(rid) = req.request_id {
                    r = r.header(Header::new(shared::REQUEST_ID_HEADER, rid));
                }
                let res = r.dispatch().await;
                let status = res.status().code;
                let request_id = res
                    .headers()
                    .get_one(shared::REQUEST_ID_HEADER)
                    .map(str::to_string);
                TestResponse {
                    status,
                    body: res.into_string().await.unwrap_or_default(),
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
            let client = Client::untracked(app(st.clone(), config(0), true))
                .await
                .expect("a valid rocket");
            Box::new(RocketApp { client, st }) as Box<dyn TestApp>
        })
    }

    fn run_boxed(env: Env, out: Log, err: Log, stop: Stop) -> LocalFut<'static, i32> {
        Box::pin(run(env, out, err, stop))
    }

    golden_shared::contract_tests!(
        #[rocket::async_test]
        test_app,
        SERVICE_NAME
    );
    golden_shared::run_tests!(
        #[rocket::async_test]
        run_boxed
    );
    #[cfg(feature = "backends")]
    golden_shared::integration_tests!(
        #[rocket::async_test]
        test_app
    );

    /// C8: SIGTERM (stop) drains an in-flight request before the store closes.
    #[rocket::async_test]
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
        let port = port_from(&shared::map_env(&[("PORT", "0")])).unwrap();
        let (stop_tx, stop_rx) = tokio::sync::oneshot::channel::<()>();
        let stop: Stop = Box::pin(async move {
            let _ = stop_rx.await;
        });
        let server = tokio::spawn(serve(
            app(st, config(port), true),
            store.clone(),
            ready.clone(),
            stop,
            Arc::new(|_| {}),
        ));
        let deadline = Duration::from_secs(30); // a broken server fails this test, never hangs it

        // Ready only after the store opens, which happens while the server listens: so one connect, no retry. (A
        // connect-and-retry loop here made the coverage figure depend on whether the first attempt won the race with
        // liftoff: 61.45% or 61.02%, CI #782 vs #788 on the same toolchain.)
        tokio::time::timeout(deadline, async {
            while !ready.load(Ordering::SeqCst) {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("the server never became ready");
        let client = std::thread::spawn(move || {
            let mut s =
                std::net::TcpStream::connect(("127.0.0.1", port)).expect("ready, so listening");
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
