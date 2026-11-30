// GENERATED from golden-paths-shared/rust/shared/src/http.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! The HTTP-side helpers every Rust path uses whatever its framework: the error envelope (C3), the request id and the
//! JSON access-log line (C4), per-route metrics (C5), and the body, query and id rules (C2, with `validator`).
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh).

use crate::store::Item;
use prometheus::{
    Counter, CounterVec, Encoder, HistogramOpts, HistogramVec, Opts, Registry, TextEncoder,
};
use serde::Serialize;
use serde_json::{json, Value};
use std::time::Duration;
use validator::{Validate, ValidationErrors};

/// One invalid input, named.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct FieldError {
    pub field: String,
    pub message: String,
}

pub fn field(name: &str, message: &str) -> FieldError {
    FieldError {
        field: name.to_string(),
        message: message.to_string(),
    }
}

/// An error the envelope carries as-is.
#[derive(Clone, Debug, PartialEq)]
pub struct ApiError {
    pub status: u16,
    pub code: &'static str,
    pub message: String,
    pub fields: Vec<FieldError>,
}

impl std::fmt::Display for ApiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} {}: {}", self.status, self.code, self.message)
    }
}

impl std::error::Error for ApiError {}

/// C2's 422, naming the fields.
pub fn invalid(fields: Vec<FieldError>) -> ApiError {
    ApiError {
        status: 422,
        code: "validation_failed",
        message: "the request is invalid".into(),
        fields,
    }
}

/// The 404 for an unknown id or route.
pub fn not_found(message: impl Into<String>) -> ApiError {
    ApiError {
        status: 404,
        code: "not_found",
        message: message.into(),
        fields: vec![],
    }
}

/// /ready's 503 before the store is open.
pub fn not_ready() -> ApiError {
    ApiError {
        status: 503,
        code: "not_ready",
        message: "the service is starting".into(),
        fields: vec![],
    }
}

/// A method the route does not take.
pub fn method_not_allowed() -> ApiError {
    ApiError {
        status: 405,
        code: "method_not_allowed",
        message: "method not allowed".into(),
        fields: vec![],
    }
}

/// The 500 for an unhandled error: the detail goes to the log, never to the client.
pub fn internal() -> ApiError {
    ApiError {
        status: 500,
        code: "internal",
        message: "internal error".into(),
        fields: vec![],
    }
}

/// C3's one error shape: {"error": {code, message, request_id[, fields]}}.
pub fn envelope(e: &ApiError, request_id: &str) -> Value {
    let mut body = json!({"code": e.code, "message": e.message, "request_id": request_id});
    if !e.fields.is_empty() {
        body["fields"] = json!(e.fields);
    }
    json!({ "error": body })
}

/// C4's header, echoed when sent and generated when absent.
pub const REQUEST_ID_HEADER: &str = "x-request-id";

/// The id to use: the one sent, or a new 32-hex one.
pub fn request_id(sent: Option<&str>) -> String {
    match sent {
        Some(s) if !s.is_empty() => s.to_string(),
        _ => {
            let mut b = [0u8; 16];
            getrandom::fill(&mut b).expect("the OS random source");
            b.iter().map(|x| format!("{x:02x}")).collect()
        }
    }
}

/// C4's JSON access-log line.
pub fn access_line(method: &str, path: &str, status: u16, request_id: &str, d: Duration) -> String {
    // Built in order (method, path, status, request_id, duration_ms), as every ecosystem's line is; json! sorts keys.
    let q = |v: &str| Value::String(v.to_string()).to_string();
    format!(
        r#"{{"method":{},"path":{},"status":{status},"request_id":{},"duration_ms":{}}}"#,
        q(method),
        q(path),
        q(request_id),
        d.as_secs_f64() * 1000.0
    )
}

/// The log line for an unhandled error (its detail never reaches the client).
pub fn error_line(request_id: &str, err: &str) -> String {
    json!({"event": "unhandled_error", "request_id": request_id, "error": err}).to_string()
}

/// C5 plus the minimal contract's hello counter, on a registry of the app's own (tests build many apps).
pub struct Metrics {
    pub registry: Registry,
    pub hello: Counter,
    requests: CounterVec,
    latency: HistogramVec,
}

impl Default for Metrics {
    fn default() -> Self {
        let registry = Registry::new();
        let hello = Counter::new(
            "golden_hello_requests_total",
            "Calls to the demo /hello endpoint",
        )
        .unwrap();
        let requests = CounterVec::new(
            Opts::new(
                "http_requests_total",
                "HTTP requests by route template and status",
            ),
            &["route", "status"],
        )
        .unwrap();
        let latency = HistogramVec::new(
            HistogramOpts::new(
                "http_request_duration_seconds",
                "HTTP request latency by route template",
            ),
            &["route"],
        )
        .unwrap();
        registry.register(Box::new(hello.clone())).unwrap();
        registry.register(Box::new(requests.clone())).unwrap();
        registry.register(Box::new(latency.clone())).unwrap();
        Metrics {
            registry,
            hello,
            requests,
            latency,
        }
    }
}

impl Metrics {
    /// One request under its route template ("unmatched" when no route matched).
    pub fn observe(&self, route: &str, status: u16, d: Duration) {
        let route = if route.is_empty() { "unmatched" } else { route };
        self.requests
            .with_label_values(&[route, &status.to_string()])
            .inc();
        self.latency
            .with_label_values(&[route])
            .observe(d.as_secs_f64());
    }

    /// The Prometheus text exposition and its content type.
    pub fn render(&self) -> (&'static str, String) {
        let mut buf = Vec::new();
        TextEncoder::new()
            .encode(&self.registry.gather(), &mut buf)
            .unwrap();
        (
            "text/plain; version=0.0.4",
            String::from_utf8(buf).unwrap_or_default(),
        )
    }
}

/// A framework's route in the contract's form: Axum writes /items/{id} already, Rocket /items/<id>, others :id.
pub fn template(route: &str) -> String {
    route
        .split('/')
        .map(|seg| {
            if let Some(name) = seg.strip_prefix(':') {
                format!("{{{name}}}")
            } else if seg.starts_with('<') && seg.ends_with('>') {
                format!("{{{}}}", &seg[1..seg.len() - 1])
            } else {
                seg.to_string()
            }
        })
        .collect::<Vec<_>>()
        .join("/")
}

/// C2's rule for a query parameter: the default when absent, else an int in [lo, hi] or a 422 naming it.
pub fn int_param(
    name: &str,
    raw: Option<&str>,
    default: i64,
    lo: i64,
    hi: i64,
) -> Result<i64, ApiError> {
    let Some(raw) = raw else { return Ok(default) };
    let v: i64 = raw
        .parse()
        .map_err(|_| invalid(vec![field(name, "must be an integer")]))?;
    if v < lo || v > hi {
        return Err(invalid(vec![field(
            name,
            &format!("must be between {lo} and {hi}"),
        )]));
    }
    Ok(v)
}

/// C2's rule for the path id: a positive integer or a 422 naming it.
pub fn item_id(raw: &str) -> Result<i64, ApiError> {
    match raw.parse::<i64>() {
        Ok(id) if id >= 1 => Ok(id),
        _ => Err(invalid(vec![field("id", "must be a positive integer")])),
    }
}

/// C2's typed body, its rules declared with `validator` (name 1-64 characters, at most 5 tags).
#[derive(Debug, Validate)]
pub struct ItemIn {
    #[validate(length(min = 1, max = 64))]
    pub name: String,
    #[validate(length(max = 5))]
    pub tags: Vec<String>,
}

/// C2 from a decoded JSON body: the shape by hand (so a 422 names the field serde would not), then the rules.
pub fn item_in(body: &Value) -> Result<ItemIn, ApiError> {
    let Some(obj) = body.as_object() else {
        return Err(invalid(vec![field("body", "must be a JSON object")]));
    };
    let name = match obj.get("name") {
        Some(Value::String(s)) => s.clone(),
        Some(_) => return Err(invalid(vec![field("name", "must be a string")])),
        None => return Err(invalid(vec![field("name", "is required")])),
    };
    let tags = match obj.get("tags") {
        None | Some(Value::Null) => vec![],
        Some(Value::Array(a)) if a.iter().all(Value::is_string) => a
            .iter()
            .map(|v| v.as_str().unwrap_or_default().to_string())
            .collect(),
        Some(_) => return Err(invalid(vec![field("tags", "must be a list of strings")])),
    };
    let item = ItemIn { name, tags };
    item.validate().map_err(|e| validation(&e))?;
    Ok(item)
}

/// The 422 for `validator`'s errors, one field each.
pub fn validation(e: &ValidationErrors) -> ApiError {
    let mut fields: Vec<FieldError> = e
        .field_errors()
        .iter()
        .map(|(name, errs)| {
            field(
                name,
                &format!(
                    "fails {}",
                    errs.first().map(|x| x.code.as_ref()).unwrap_or("rule")
                ),
            )
        })
        .collect();
    fields.sort_by(|a, b| a.field.cmp(&b.field));
    invalid(fields)
}

/// The 422 for a body that is not JSON at all.
pub fn malformed_json() -> ApiError {
    invalid(vec![field("body", "malformed JSON")])
}

/// GET /items' answer.
pub fn page(items: &[Item], limit: i64, offset: i64) -> Value {
    json!({"items": items, "limit": limit, "offset": offset})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn templates_normalise_every_framework_form() {
        assert_eq!(template("/items/:id"), "/items/{id}");
        assert_eq!(template("/items/<id>"), "/items/{id}");
        assert_eq!(template("/items/{id}"), "/items/{id}");
    }

    #[test]
    fn a_request_id_is_echoed_or_generated_as_32_hex() {
        assert_eq!(request_id(Some("abc")), "abc");
        let id = request_id(None);
        assert!(id.len() == 32 && id.chars().all(|c| c.is_ascii_hexdigit()));
        assert_eq!(request_id(Some("")).len(), 32);
    }

    #[test]
    fn the_body_rules_name_their_field() {
        let name_of = |v: Value| item_in(&v).unwrap_err().fields[0].field.clone();
        assert_eq!(name_of(json!({"name": ""})), "name");
        assert_eq!(name_of(json!({"tags": []})), "name");
        assert_eq!(name_of(json!({"name": 1})), "name");
        assert_eq!(name_of(json!({"name": "x", "tags": [1]})), "tags");
        assert_eq!(
            name_of(json!({"name": "x", "tags": ["1", "2", "3", "4", "5", "6"]})),
            "tags"
        );
        assert_eq!(name_of(json!([1])), "body");
        assert_eq!(
            item_in(&json!({"name": "ok", "tags": null})).unwrap().tags,
            Vec::<String>::new()
        );
    }

    #[test]
    fn query_and_id_rules() {
        assert_eq!(int_param("limit", None, 20, 1, 100), Ok(20));
        assert_eq!(
            int_param("limit", Some("x"), 20, 1, 100)
                .unwrap_err()
                .fields[0]
                .field,
            "limit"
        );
        assert_eq!(
            int_param("limit", Some("101"), 20, 1, 100)
                .unwrap_err()
                .status,
            422
        );
        assert_eq!(item_id("0").unwrap_err().fields[0].field, "id");
        assert_eq!(item_id("7"), Ok(7));
    }

    #[test]
    fn envelopes_and_lines() {
        let e = envelope(&not_found("gone"), "rid");
        assert_eq!(
            e,
            json!({"error": {"code": "not_found", "message": "gone", "request_id": "rid"}})
        );
        assert!(envelope(&malformed_json(), "r")["error"]["fields"].is_array());
        assert_eq!(method_not_allowed().status, 405);
        assert_eq!(not_ready().status, 503);
        assert_eq!(internal().to_string(), "500 internal: internal error");
        assert!(
            access_line("GET", "/x", 200, "r", Duration::from_millis(2)).starts_with(
                r#"{"method":"GET","path":"/x","status":200,"request_id":"r","duration_ms":"#
            )
        );
        assert!(error_line("r", "boom").contains("unhandled_error"));
        let m = Metrics::default();
        m.observe("", 404, Duration::from_millis(1));
        assert!(m.render().1.contains("route=\"unmatched\""));
    }
}
