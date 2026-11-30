// GENERATED from golden-paths-shared/rust/shared/src/tracing.rs by scripts/sync-golden-shared.sh: edit the source, not this copy.
//! C11: an OpenTelemetry tracer provider exporting over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set; none (no
//! tracing) otherwise. Each path's middleware starts a server span per request and names it with the route template
//! once routing has matched.
//!
//! SOURCE: golden-paths-shared/rust/. Each path holds a synced copy (scripts/sync-golden-shared.sh).

use crate::Env;
use opentelemetry::trace::{Span, SpanKind, Tracer, TracerProvider};
use opentelemetry::KeyValue;
use opentelemetry_otlp::{SpanExporter, WithExportConfig};
pub use opentelemetry_sdk::trace::SdkTracerProvider;
use opentelemetry_sdk::Resource;

pub use opentelemetry_sdk::trace::Span as ServerSpan;

/// The provider for the env's OTEL_EXPORTER_OTLP_ENDPOINT, or None when it is unset.
pub fn tracing_from(env: &Env, service: &str) -> Result<Option<SdkTracerProvider>, String> {
    let Some(endpoint) = env("OTEL_EXPORTER_OTLP_ENDPOINT").filter(|e| !e.trim().is_empty()) else {
        return Ok(None);
    };
    let exporter = SpanExporter::builder()
        .with_http()
        .with_endpoint(format!("{}/v1/traces", endpoint.trim_end_matches('/')))
        .build()
        .map_err(|e| format!("OTLP exporter: {e}"))?;
    let resource = Resource::builder()
        .with_service_name(service.to_string())
        .build();
    Ok(Some(
        SdkTracerProvider::builder()
            .with_batch_exporter(exporter)
            .with_resource(resource)
            .build(),
    ))
}

/// The request's server span ("METHOD /route/template"); "unmatched" until routing names it.
pub fn start_server_span(provider: &SdkTracerProvider, method: &str, route: &str) -> ServerSpan {
    let route = if route.is_empty() { "unmatched" } else { route };
    provider
        .tracer("golden")
        .span_builder(format!("{method} {route}"))
        .with_kind(SpanKind::Server)
        .with_attributes(vec![
            KeyValue::new("http.request.method", method.to_string()),
            KeyValue::new("http.route", route.to_string()),
        ])
        .start(&provider.tracer("golden"))
}

/// Names a span started before routing (Actix, Rocket) once the matched template is known.
pub fn name_server_span(span: &mut ServerSpan, method: &str, route: &str) {
    if route.is_empty() {
        return;
    }
    span.update_name(format!("{method} {route}"));
    span.set_attribute(KeyValue::new("http.route", route.to_string()));
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::map_env;

    #[test]
    fn no_endpoint_is_no_tracing() {
        assert!(tracing_from(&map_env(&[]), "svc").unwrap().is_none());
        assert!(
            tracing_from(&map_env(&[("OTEL_EXPORTER_OTLP_ENDPOINT", " ")]), "svc")
                .unwrap()
                .is_none()
        );
    }
}
