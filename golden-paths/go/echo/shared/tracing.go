// GENERATED from golden-paths-shared/go/shared/tracing.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// C11: an OpenTelemetry tracer provider exporting over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set; nil (no
// tracing) otherwise. Each path's small middleware starts a server span per request named with its route template
// (no framework instrumentation module: otelecho is Echo-v4-only and deprecated, otelfiber unmaintained since 2025-05).
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package shared

import (
	"context"
	"strings"

	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracehttp"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/trace"
)

// TracingFrom returns the provider for env's OTEL_EXPORTER_OTLP_ENDPOINT, or nil when it is unset.
func TracingFrom(lookup func(string) (string, bool), service string) (*sdktrace.TracerProvider, error) {
	endpoint, ok := lookup("OTEL_EXPORTER_OTLP_ENDPOINT")
	if !ok || strings.TrimSpace(endpoint) == "" {
		return nil, nil
	}
	exporter, err := otlptracehttp.New(context.Background(), otlptracehttp.WithEndpointURL(strings.TrimSuffix(endpoint, "/")+"/v1/traces"))
	if err != nil {
		return nil, err
	}
	res := resource.NewSchemaless(attribute.String("service.name", service))
	return sdktrace.NewTracerProvider(sdktrace.WithBatcher(exporter), sdktrace.WithResource(res)), nil
}

// StartServerSpan starts the request's server span (name: "METHOD /route/template"); end it when the response is done.
func StartServerSpan(ctx context.Context, tp trace.TracerProvider, method, route string) (context.Context, trace.Span) {
	if route == "" {
		route = "unmatched"
	}
	return tp.Tracer("golden").Start(ctx, method+" "+route, trace.WithSpanKind(trace.SpanKindServer),
		trace.WithAttributes(attribute.String("http.request.method", method), attribute.String("http.route", route)))
}

// NameServerSpan names a span started before routing (net/http, Fiber) once the matched template is known.
func NameServerSpan(span trace.Span, method, route string) {
	if route == "" {
		return
	}
	span.SetName(method + " " + route)
	span.SetAttributes(attribute.String("http.route", route))
}
