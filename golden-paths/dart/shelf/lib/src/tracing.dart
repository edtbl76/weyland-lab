// C11: OpenTelemetry over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set: one server span per request, renamed
// "METHOD route-template" once the router has matched, with the HTTP attributes. Unset: no tracer at all. B268.
import 'package:opentelemetry/api.dart' as api;
import 'package:opentelemetry/sdk.dart' as sdk;

import 'settings.dart';

class Tracing {
  Tracing._(this._provider) : _tracer = _provider.getTracer(serviceName);

  /// The tracer the env asks for, or null when no endpoint is configured.
  static Tracing? fromEnv(Map<String, String> env) {
    final endpoint = env['OTEL_EXPORTER_OTLP_ENDPOINT'] ?? '';
    if (endpoint.isEmpty) return null;
    final base = endpoint.endsWith('/') ? endpoint.substring(0, endpoint.length - 1) : endpoint;
    return Tracing._(sdk.TracerProviderBase(
        processors: [sdk.BatchSpanProcessor(sdk.CollectorExporter(Uri.parse('$base/v1/traces')))],
        resource: sdk.Resource([api.Attribute.fromString('service.name', env['OTEL_SERVICE_NAME'] ?? serviceName)])));
  }

  final sdk.TracerProviderBase _provider;
  final api.Tracer _tracer;

  api.Span start(String method) => _tracer.startSpan(method, kind: api.SpanKind.server);

  void end(api.Span span, String method, String route, int status) {
    span
      ..setName('$method $route')
      ..setAttributes([
        api.Attribute.fromString('http.request.method', method),
        api.Attribute.fromString('http.route', route),
        api.Attribute.fromInt('http.response.status_code', status),
      ]);
    if (status >= 500) span.setStatus(api.StatusCode.error);
    span.end();
  }

  void shutdown() {
    _provider
      ..forceFlush()
      ..shutdown();
  }
}
