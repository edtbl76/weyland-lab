// GENERATED from golden-paths-shared/rust/shared/src/contract.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! Deep contract v2's test harness for the Rust golden paths (B265): the minimal contract and C1-C8 plus C11, one test
//! per row, against any framework. A path implements `TestApp` over its OWN test client (Axum's `oneshot`, Actix's
//! `test::call_service`, Rocket's local `Client`) and calls `golden_shared::contract_tests!`, which generates the
//! tests with the path's own test attribute. Compiled only with the `contract` feature (a path's dev-dependency), so
//! nothing here reaches a binary.
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh).

use crate::{
    map_env, settings_from, BoxFut, InMemoryItemStore, Item, ItemStore, Settings, StoreError,
    StoreResult,
};
use opentelemetry_sdk::trace::SdkTracerProvider;
use serde_json::Value;
use std::future::Future;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::pin::Pin;
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// A future that need not be Send (Actix's test service is not).
pub type LocalFut<'a, T> = Pin<Box<dyn Future<Output = T> + 'a>>;

/// One request through a path's test client.
pub struct TestRequest {
    pub method: &'static str,
    pub path: String,
    pub body: Option<String>,
    pub request_id: Option<String>,
}

/// Its answer: the status, the trimmed body and the X-Request-ID header.
pub struct TestResponse {
    pub status: u16,
    pub body: String,
    pub request_id: Option<String>,
}

/// A built app: call serves one request; set_ready flips readiness (C8); close stops it (C8: closes the store).
pub trait TestApp {
    fn call(&self, req: TestRequest) -> LocalFut<'_, TestResponse>;
    fn set_ready(&self, ready: bool);
    fn close(&self) -> LocalFut<'_, ()>;
}

pub use crate::Log;

/// What a path's app is built from (C6 settings, C7 store, C11 tracing).
pub struct Options {
    pub settings: Settings,
    pub store: Arc<dyn ItemStore>,
    pub log: Log,
    pub tracing: Option<SdkTracerProvider>,
}

/// A path's builder: a fresh app on these options, its store open and ready.
pub type Build = fn(Options) -> LocalFut<'static, Box<dyn TestApp>>;

const HEALTH: &str = "/health";
const HELLO: &str = "/hello";
const ITEMS: &str = "/items";

struct Harness {
    app: Box<dyn TestApp>,
    lines: Arc<Mutex<Vec<String>>>,
}

impl Harness {
    async fn new(build: Build, mutate: impl FnOnce(&mut Options)) -> Harness {
        let lines = Arc::new(Mutex::new(Vec::new()));
        let sink = lines.clone();
        let mut o = Options {
            settings: settings_from(&map_env(&[])).unwrap(),
            store: Arc::new(InMemoryItemStore::default()),
            log: Arc::new(move |l| sink.lock().unwrap().push(l)),
            tracing: None,
        };
        mutate(&mut o);
        Harness {
            app: build(o).await,
            lines,
        }
    }

    async fn call(
        &self,
        method: &'static str,
        path: &str,
        body: Option<&str>,
        rid: Option<&str>,
    ) -> TestResponse {
        let mut r = self
            .app
            .call(TestRequest {
                method,
                path: path.to_string(),
                body: body.map(str::to_string),
                request_id: rid.map(str::to_string),
            })
            .await;
        r.body = r.body.trim().to_string();
        r
    }

    async fn get(&self, path: &str) -> TestResponse {
        self.call("GET", path, None, None).await
    }

    fn logged(&self) -> String {
        self.lines.lock().unwrap().join("\n")
    }
}

fn json(s: &str) -> Value {
    serde_json::from_str(s).unwrap_or(Value::Null)
}

fn error_code(r: &TestResponse) -> String {
    json(&r.body)["error"]["code"]
        .as_str()
        .unwrap_or_default()
        .to_string()
}

fn names_field(r: &TestResponse, name: &str) -> bool {
    json(&r.body)["error"]["fields"]
        .as_array()
        .is_some_and(|f| f.iter().any(|x| x["field"] == name))
}

// ── the minimal contract ─────────────────────────────────────────────────────────────────────────────────────────

pub async fn health_is_ok(build: Build) {
    let r = Harness::new(build, |_| {}).await.get(HEALTH).await;
    assert_eq!(
        (r.status, json(&r.body)),
        (200, serde_json::json!({"status": "ok"})),
        "{}",
        r.body
    );
}

pub async fn hello_returns_the_known_payload(build: Build, service: &str) {
    let r = Harness::new(build, |_| {}).await.get(HELLO).await;
    assert_eq!(
        json(&r.body),
        serde_json::json!({"message": "hello, weyland", "service": service}),
        "{}",
        r.body
    );
}

pub async fn metrics_exposes_prometheus(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    h.get(HELLO).await;
    assert!(h
        .get("/metrics")
        .await
        .body
        .contains("golden_hello_requests_total"));
}

// ── C1 routing ───────────────────────────────────────────────────────────────────────────────────────────────────

pub async fn c1_create_get_and_list(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    let made = h
        .call(
            "POST",
            ITEMS,
            Some(r#"{"name":"widget","tags":["a"]}"#),
            None,
        )
        .await;
    assert_eq!(made.status, 201, "{}", made.body);
    assert_eq!(
        json(&made.body),
        serde_json::json!({"id": 1, "name": "widget", "tags": ["a"]})
    );
    assert_eq!(json(&h.get("/items/1").await.body), json(&made.body));
    let page = json(&h.get(ITEMS).await.body);
    assert_eq!(
        page,
        serde_json::json!({"items": [{"id": 1, "name": "widget", "tags": ["a"]}], "limit": 20, "offset": 0})
    );
}

pub async fn c1_limit_and_offset_page_the_list(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    for n in ["a", "b", "c"] {
        h.call("POST", ITEMS, Some(&format!(r#"{{"name":"{n}"}}"#)), None)
            .await;
    }
    let page = json(&h.get("/items?limit=1&offset=1").await.body);
    assert_eq!(
        page,
        serde_json::json!({"items": [{"id": 2, "name": "b", "tags": []}], "limit": 1, "offset": 1})
    );
}

// ── C2 validation ────────────────────────────────────────────────────────────────────────────────────────────────

pub async fn c2_an_invalid_body_is_a_422_naming_the_field(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    let long = format!(r#"{{"name":"{}"}}"#, "x".repeat(65));
    let cases = [
        (r#"{"name":""}"#, "name"),
        (long.as_str(), "name"),
        (r#"{"tags":[]}"#, "name"),
        (r#"{"name":"ok","tags":["1","2","3","4","5","6"]}"#, "tags"),
        (r#"{"name":"ok","tags":[1]}"#, "tags"),
        (r#"{"name":"ok","tags":"not-a-list"}"#, "tags"),
    ];
    for (body, field) in cases {
        let r = h.call("POST", ITEMS, Some(body), None).await;
        assert!(
            r.status == 422 && error_code(&r) == "validation_failed" && names_field(&r, field),
            "{body} -> {} {} (want 422 naming {field})",
            r.status,
            r.body
        );
    }
}

pub async fn c2_an_invalid_query_or_id_is_a_422_naming_it(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    for (path, field) in [
        ("/items?limit=0", "limit"),
        ("/items?limit=101", "limit"),
        ("/items?offset=-1", "offset"),
        ("/items?limit=x", "limit"),
        ("/items/abc", "id"),
    ] {
        let r = h.get(path).await;
        assert!(
            r.status == 422 && names_field(&r, field),
            "{path} -> {} {}",
            r.status,
            r.body
        );
    }
}

pub async fn c2_malformed_json_is_a_422(build: Build) {
    let r = Harness::new(build, |_| {})
        .await
        .call("POST", ITEMS, Some(r#"{"name":"#), None)
        .await;
    assert!(
        r.status == 422 && error_code(&r) == "validation_failed",
        "{} {}",
        r.status,
        r.body
    );
}

// ── C3 errors ────────────────────────────────────────────────────────────────────────────────────────────────────

pub async fn c3_an_unknown_id_is_a_404_envelope_with_the_request_id(build: Build) {
    let r = Harness::new(build, |_| {})
        .await
        .call("GET", "/items/999", None, Some("rid-404"))
        .await;
    assert_eq!(r.status, 404, "{}", r.body);
    assert_eq!(
        json(&r.body),
        serde_json::json!({"error": {"code": "not_found", "message": "item 999 not found",
                                                           "request_id": "rid-404"}})
    );
}

pub async fn c3_an_unknown_route_is_a_404_envelope(build: Build) {
    let r = Harness::new(build, |_| {})
        .await
        .call("GET", "/nope", None, Some("rid-nope"))
        .await;
    assert!(
        r.status == 404 && error_code(&r) == "not_found" && r.body.contains("rid-nope"),
        "{} {}",
        r.status,
        r.body
    );
}

pub async fn c3_a_method_the_route_does_not_take_is_an_envelope(build: Build) {
    let r = Harness::new(build, |_| {})
        .await
        .call("DELETE", HEALTH, None, Some("rid-method"))
        .await;
    assert!(
        (r.status == 404 || r.status == 405) && r.body.contains(r#""request_id":"rid-method""#),
        "{} {}",
        r.status,
        r.body
    );
}

pub async fn c3_an_unhandled_error_is_a_500_that_hides_the_detail(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    let r = h.get("/boom").await;
    assert!(
        r.status == 500 && error_code(&r) == "internal" && !r.body.contains("secret detail"),
        "{} {}",
        r.status,
        r.body
    );
    assert!(
        h.logged().contains("secret detail"),
        "the detail goes to the log"
    );
}

pub async fn c3_a_panic_is_a_500_envelope_and_the_service_keeps_serving(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    let r = h.call("GET", "/panic", None, Some("rid-panic")).await;
    assert!(
        r.status == 500 && error_code(&r) == "internal" && r.body.contains("rid-panic"),
        "{} {}",
        r.status,
        r.body
    );
    assert!(h.logged().contains("panic"), "the panic goes to the log");
    assert_eq!(
        h.get(HEALTH).await.status,
        200,
        "still serving after a panic"
    );
}

pub async fn c3_a_store_failure_is_a_500_on_every_items_route(build: Build) {
    let h = Harness::new(build, |o| o.store = Arc::new(BrokenStore)).await;
    for (method, path, body) in [
        ("POST", ITEMS, Some(r#"{"name":"x"}"#)),
        ("GET", "/items/1", None),
        ("GET", ITEMS, None),
    ] {
        let r = h.call(method, path, body, None).await;
        assert!(
            r.status == 500 && error_code(&r) == "internal" && !r.body.contains("store detail"),
            "{method} {path} -> {} {}",
            r.status,
            r.body
        );
    }
    assert_eq!(
        h.logged().matches("store detail").count(),
        3,
        "each store failure is logged: {}",
        h.logged()
    );
}

// ── C4 middleware ────────────────────────────────────────────────────────────────────────────────────────────────

pub async fn c4_the_request_id_is_echoed_or_generated(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    assert_eq!(
        h.call("GET", HEALTH, None, Some("abc-123"))
            .await
            .request_id
            .as_deref(),
        Some("abc-123")
    );
    let made = h.get(HEALTH).await.request_id.unwrap_or_default();
    assert!(
        made.len() == 32 && made.chars().all(|c| c.is_ascii_hexdigit()),
        "generated: {made}"
    );
}

pub async fn c4_one_json_access_log_line_per_request(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    h.call("GET", "/items/42", None, Some("log-rid")).await;
    let logged = h.logged();
    let mine: Vec<&str> = logged
        .lines()
        .filter(|l| l.contains(r#""path":"/items/42""#))
        .collect();
    assert_eq!(mine.len(), 1, "{mine:?}");
    assert!(mine[0].starts_with(r#"{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":"#),
        "{}", mine[0]);
}

// ── C5 metrics ───────────────────────────────────────────────────────────────────────────────────────────────────

pub async fn c5_per_route_counter_and_histogram_by_template(build: Build) {
    let h = Harness::new(build, |_| {}).await;
    h.get("/items/12345").await;
    let text = h.get("/metrics").await.body;
    assert!(
        text.contains(r#"http_requests_total{route="/items/{id}",status="404"} 1"#),
        "{text}"
    );
    assert!(
        text.contains("http_request_duration_seconds_bucket{"),
        "no latency histogram"
    );
    assert!(
        !text.contains(r#"route="/items/12345""#),
        "the template, never the raw path"
    );
}

// ── C6, C7, C8 ───────────────────────────────────────────────────────────────────────────────────────────────────

pub async fn c6_the_greeting_shapes_hello(build: Build) {
    let greeted = settings_from(&map_env(&[("GOLDEN_GREETING", "hi there")])).unwrap();
    let h = Harness::new(build, |o| o.settings = greeted).await;
    assert!(h.get(HELLO).await.body.contains("hi there"));
}

pub async fn c7_the_injected_store_serves_the_routes(build: Build) {
    let store = Arc::new(InMemoryItemStore::default());
    store
        .create("pre-seeded", &["di".to_string()])
        .await
        .unwrap();
    let h = Harness::new(build, |o| o.store = store).await;
    assert!(h
        .get("/items/1")
        .await
        .body
        .contains(r#""name":"pre-seeded""#));
}

pub async fn c8_ready_is_503_until_ready_and_closing_closes_the_store(build: Build) {
    let store = Arc::new(InMemoryItemStore::default());
    let h = Harness::new(build, |o| o.store = store.clone()).await;
    assert_eq!(h.get("/ready").await.status, 200);
    h.app.set_ready(false);
    let r = h.get("/ready").await;
    assert!(
        r.status == 503 && error_code(&r) == "not_ready",
        "{} {}",
        r.status,
        r.body
    );
    h.app.close().await;
    assert!(store.is_closed(), "close closes the store");
}

// ── C11 tracing ──────────────────────────────────────────────────────────────────────────────────────────────────

/// One HTTP/1.1 request off a stream: its head (lower-cased) and its body (by content-length).
fn read_request(stream: &mut std::net::TcpStream) -> Option<(String, Vec<u8>)> {
    let mut buf = Vec::new();
    let mut chunk = [0u8; 8192];
    let head_end = loop {
        let n = stream.read(&mut chunk).ok().filter(|n| *n > 0)?;
        buf.extend_from_slice(&chunk[..n]);
        if let Some(i) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            break i + 4;
        }
    };
    let head = String::from_utf8_lossy(&buf[..head_end]).to_lowercase();
    let len: usize = head
        .lines()
        .find_map(|l| l.strip_prefix("content-length:"))
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(0);
    while buf.len() < head_end + len {
        let n = stream.read(&mut chunk).ok().filter(|n| *n > 0)?;
        buf.extend_from_slice(&chunk[..n]);
    }
    Some((head, buf[head_end..].to_vec()))
}

/// A one-shot OTLP/HTTP receiver: the first body POSTed to /v1/traces arrives on the channel.
pub fn otlp_receiver() -> (String, mpsc::Receiver<Vec<u8>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for mut stream in listener.incoming().flatten() {
            let request = read_request(&mut stream);
            let _ = stream
                .write_all(b"HTTP/1.1 200 OK\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
            if let Some((_, body)) = request.filter(|(head, _)| head.contains("/v1/traces")) {
                let _ = tx.send(body);
            }
        }
    });
    (url, rx)
}

pub async fn c11_no_endpoint_is_no_tracing(service: &str) {
    assert!(crate::tracing_from(&map_env(&[]), service)
        .unwrap()
        .is_none());
}

pub async fn c11_a_request_exports_a_server_span(build: Build, service: &str) {
    let (url, received) = otlp_receiver();
    let provider = crate::tracing_from(&map_env(&[("OTEL_EXPORTER_OTLP_ENDPOINT", &url)]), service)
        .unwrap()
        .unwrap();
    let h = Harness::new(build, |o| o.tracing = Some(provider.clone())).await;
    assert_eq!(h.get(HEALTH).await.status, 200);
    let flushed = std::thread::spawn(move || {
        let _ = provider.force_flush();
        provider
    });
    let body = received
        .recv_timeout(Duration::from_secs(20))
        .expect("no OTLP trace export within 20s");
    let text = String::from_utf8_lossy(&body);
    assert!(text.contains(service), "the span carries the service name");
    assert!(
        text.contains("GET /health"),
        "a server span named for the route"
    );
    let _ = flushed.join().map(|p| p.shutdown());
}

// ── a store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash) ──────────────

struct BrokenStore;

fn broken<T: Send + 'static>() -> BoxFut<'static, StoreResult<T>> {
    Box::pin(async { Err(StoreError("store detail: connection reset".into())) })
}

impl ItemStore for BrokenStore {
    fn open(&self) -> BoxFut<'_, StoreResult<()>> {
        Box::pin(async { Ok(()) })
    }
    fn close(&self) -> BoxFut<'_, StoreResult<()>> {
        Box::pin(async { Ok(()) })
    }
    fn create<'a>(&'a self, _: &'a str, _: &'a [String]) -> BoxFut<'a, StoreResult<Item>> {
        broken()
    }
    fn get(&self, _: i64) -> BoxFut<'_, StoreResult<Option<Item>>> {
        broken()
    }
    fn list(&self, _: i64, _: i64) -> BoxFut<'_, StoreResult<Vec<Item>>> {
        broken()
    }
}

/// Generates the whole contract as tests in the calling crate, with that framework's test attribute:
/// `golden_shared::contract_tests!(#[tokio::test] test_app, SERVICE_NAME);`
#[macro_export]
macro_rules! contract_tests {
    (#[$attr:meta] $build:path, $service:expr) => {
        mod golden_contract {
            use super::*;
            use $crate::contract as c;
            #[$attr]
            async fn health_is_ok() {
                c::health_is_ok($build).await
            }
            #[$attr]
            async fn hello_returns_the_known_payload() {
                c::hello_returns_the_known_payload($build, $service).await
            }
            #[$attr]
            async fn metrics_exposes_prometheus() {
                c::metrics_exposes_prometheus($build).await
            }
            #[$attr]
            async fn c1_create_get_and_list() {
                c::c1_create_get_and_list($build).await
            }
            #[$attr]
            async fn c1_limit_and_offset_page_the_list() {
                c::c1_limit_and_offset_page_the_list($build).await
            }
            #[$attr]
            async fn c2_an_invalid_body_is_a_422_naming_the_field() {
                c::c2_an_invalid_body_is_a_422_naming_the_field($build).await
            }
            #[$attr]
            async fn c2_an_invalid_query_or_id_is_a_422_naming_it() {
                c::c2_an_invalid_query_or_id_is_a_422_naming_it($build).await
            }
            #[$attr]
            async fn c2_malformed_json_is_a_422() {
                c::c2_malformed_json_is_a_422($build).await
            }
            #[$attr]
            async fn c3_an_unknown_id_is_a_404_envelope_with_the_request_id() {
                c::c3_an_unknown_id_is_a_404_envelope_with_the_request_id($build).await
            }
            #[$attr]
            async fn c3_an_unknown_route_is_a_404_envelope() {
                c::c3_an_unknown_route_is_a_404_envelope($build).await
            }
            #[$attr]
            async fn c3_a_method_the_route_does_not_take_is_an_envelope() {
                c::c3_a_method_the_route_does_not_take_is_an_envelope($build).await
            }
            #[$attr]
            async fn c3_an_unhandled_error_is_a_500_that_hides_the_detail() {
                c::c3_an_unhandled_error_is_a_500_that_hides_the_detail($build).await
            }
            #[$attr]
            async fn c3_a_panic_is_a_500_envelope_and_the_service_keeps_serving() {
                c::c3_a_panic_is_a_500_envelope_and_the_service_keeps_serving($build).await
            }
            #[$attr]
            async fn c3_a_store_failure_is_a_500_on_every_items_route() {
                c::c3_a_store_failure_is_a_500_on_every_items_route($build).await
            }
            #[$attr]
            async fn c4_the_request_id_is_echoed_or_generated() {
                c::c4_the_request_id_is_echoed_or_generated($build).await
            }
            #[$attr]
            async fn c4_one_json_access_log_line_per_request() {
                c::c4_one_json_access_log_line_per_request($build).await
            }
            #[$attr]
            async fn c5_per_route_counter_and_histogram_by_template() {
                c::c5_per_route_counter_and_histogram_by_template($build).await
            }
            #[$attr]
            async fn c6_the_greeting_shapes_hello() {
                c::c6_the_greeting_shapes_hello($build).await
            }
            #[$attr]
            async fn c7_the_injected_store_serves_the_routes() {
                c::c7_the_injected_store_serves_the_routes($build).await
            }
            #[$attr]
            async fn c8_ready_is_503_until_ready_and_closing_closes_the_store() {
                c::c8_ready_is_503_until_ready_and_closing_closes_the_store($build).await
            }
            #[$attr]
            async fn c11_no_endpoint_is_no_tracing() {
                c::c11_no_endpoint_is_no_tracing($service).await
            }
            #[$attr]
            async fn c11_a_request_exports_a_server_span() {
                c::c11_a_request_exports_a_server_span($build, $service).await
            }
        }
    };
}

// ── the process: a path's run(), started for real and stopped as SIGTERM would ───────────────────────────────────

pub use crate::Stop;

/// A path's whole service: settings, store, tracing, then serve until `stop`; 0 on a clean stop, 1 on a failure.
pub type Run = fn(crate::Env, Log, Log, Stop) -> LocalFut<'static, i32>;

fn sink() -> (Log, Arc<Mutex<Vec<String>>>) {
    let lines = Arc::new(Mutex::new(Vec::new()));
    let l = lines.clone();
    (Arc::new(move |s| l.lock().unwrap().push(s)), lines)
}

/// GET url's status with a blocking std client on its own thread (no HTTP client crate needed).
fn status_of(addr: String, path: &'static str) -> mpsc::Receiver<u16> {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let status = std::net::TcpStream::connect(&addr).ok().and_then(|mut s| {
            s.set_read_timeout(Some(Duration::from_secs(5))).ok()?;
            write!(
                s,
                "GET {path} HTTP/1.1\r\nhost: {addr}\r\nconnection: close\r\n\r\n"
            )
            .ok()?;
            let mut head = [0u8; 12];
            s.read_exact(&mut head).ok()?;
            String::from_utf8_lossy(&head[9..12]).parse().ok()
        });
        let _ = tx.send(status.unwrap_or(0));
    });
    rx
}

pub async fn c8_the_service_serves_until_stopped_then_exits_0(run: Run) {
    let (url, _received) = otlp_receiver(); // C11's wiring inside run: tracing on, to a local receiver
    let (out, lines) = sink();
    let (err, errs) = sink();
    let (stop_tx, stop_rx) = tokio::sync::oneshot::channel::<()>();
    let env = map_env(&[("PORT", "0"), ("OTEL_EXPORTER_OTLP_ENDPOINT", &url)]);
    let stop: Stop = Box::pin(async move {
        let _ = stop_rx.await;
    });
    let driver = async {
        let mut addr = None;
        for _ in 0..400 {
            addr = lines.lock().unwrap().iter().find_map(|l| {
                let ev = json(l);
                (ev["event"] == "started")
                    .then(|| ev["addr"].as_str().unwrap_or_default().to_string())
            });
            if addr.is_some() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let addr = addr.expect("no started line within 20s");
        let port = addr.rsplit(':').next().unwrap_or_default().to_string();
        let mut ready = false;
        for _ in 0..100 {
            let rx = status_of(format!("127.0.0.1:{port}"), "/ready");
            loop {
                match rx.try_recv() {
                    Ok(s) => {
                        ready = s == 200;
                        break;
                    }
                    Err(mpsc::TryRecvError::Empty) => {
                        tokio::time::sleep(Duration::from_millis(20)).await
                    }
                    Err(_) => break,
                }
            }
            if ready {
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let _ = stop_tx.send(()); // SIGTERM
        ready
    };
    let (code, ready) = tokio::join!(
        tokio::time::timeout(Duration::from_secs(60), run(env, out, err, stop)),
        driver
    );
    assert!(
        ready,
        "/ready never answered 200: {:?}",
        lines.lock().unwrap()
    );
    assert_eq!(
        code.expect("run did not return within 60s"),
        0,
        "a clean stop: {:?}",
        errs.lock().unwrap()
    );
}

pub async fn c6_startup_refuses_bad_configuration_and_exits_1(run: Run) {
    for (key, value, says) in [
        ("GOLDEN_GREETING", " ", "GOLDEN_GREETING"),
        (
            "GOLDEN_DATABASE_URL",
            "postgresql://x",
            "--features backends",
        ),
        ("PORT", "not-a-port", "failed to start"),
    ] {
        let (out, _) = sink();
        let (err, errs) = sink();
        let never: Stop = Box::pin(std::future::pending());
        let code = tokio::time::timeout(
            Duration::from_secs(30),
            run(map_env(&[(key, value)]), out, err, never),
        )
        .await;
        assert_eq!(code.ok(), Some(1), "{key}={value:?} must exit 1");
        let said = errs.lock().unwrap().join("\n");
        assert!(
            said.contains(says),
            "{key}={value:?}: stderr {said:?} does not say {says:?}"
        );
    }
}

/// Generates the process-level tests: `golden_shared::run_tests!(#[tokio::test] run);`
#[macro_export]
macro_rules! run_tests {
    (#[$attr:meta] $run:path) => {
        mod golden_run {
            use super::*;
            use $crate::contract as c;
            #[$attr]
            async fn c8_the_service_serves_until_stopped_then_exits_0() {
                c::c8_the_service_serves_until_stopped_then_exits_0($run).await
            }
            #[$attr]
            async fn c6_startup_refuses_bad_configuration_and_exits_1() {
                c::c6_startup_refuses_bad_configuration_and_exits_1($run).await
            }
        }
    };
}

// ── the integration tier: this path's own API on a REAL Postgres (the backends feature) ──────────────────────────

/// Creates an item through the API, then reads it back through a NEW app on a NEW connection: the API is on the
/// database, not on memory. A missing GOLDEN_DATABASE_URL fails the test (an unchecked backend is never "passed").
#[cfg(feature = "backends")]
pub async fn integration_api_on_postgres(build: Build) {
    let url = std::env::var("GOLDEN_DATABASE_URL")
        .ok()
        .filter(|u| !u.is_empty())
        .expect("integration tier: GOLDEN_DATABASE_URL is not set; refusing to run (an unchecked backend is never 'passed')");
    let postgres =
        |u: String| -> Arc<dyn ItemStore> { Arc::new(crate::backends::PostgresItemStore::new(u)) };
    let first = Harness::new(build, |o| o.store = postgres(url.clone())).await;
    let made = first
        .call(
            "POST",
            ITEMS,
            Some(r#"{"name":"api-postgres","tags":["it"]}"#),
            None,
        )
        .await;
    let id = json(&made.body)["id"].as_i64().unwrap_or(0);
    assert!(
        made.status == 201 && id >= 1,
        "create through the API: {} {}",
        made.status,
        made.body
    );
    first.app.close().await;
    let second = Harness::new(build, |o| o.store = postgres(url)).await;
    let got = second.get(&format!("/items/{id}")).await;
    assert_eq!(
        (got.status, json(&got.body)),
        (200, json(&made.body)),
        "after a new app on a new connection"
    );
    second.app.close().await;
}

/// Generates the integration tier's API test (invoke it under `#[cfg(feature = "backends")]`):
/// `golden_shared::integration_tests!(#[tokio::test] test_app);`
#[macro_export]
macro_rules! integration_tests {
    (#[$attr:meta] $build:path) => {
        mod golden_integration {
            use super::*;
            #[$attr]
            async fn api_on_postgres() {
                $crate::contract::integration_api_on_postgres($build).await
            }
        }
    };
}
