package Golden::Tracing;

# C11: OpenTelemetry over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set. setup() loads the SDK, which configures
# itself from the OTEL_* env (observed: OTLP/HTTP as gzip-compressed JSON when no protobuf library is installed);
# without an endpoint the SDK is never loaded and the API is a no-op. The server span is started and named by the
# app's around_dispatch hook. shutdown() waits for the exporter to send what is left. B268.
use Mojo::Base -strict, -signatures;
use OpenTelemetry;
use OpenTelemetry::Constants qw(SPAN_KIND_SERVER SPAN_STATUS_ERROR);

my $enabled = 0;

sub setup ($service, $env) {
    return unless length($env->{OTEL_EXPORTER_OTLP_ENDPOINT} // '');
    $ENV{OTEL_SERVICE_NAME} //= $service;
    require OpenTelemetry::SDK;
    OpenTelemetry::SDK->import;
    $enabled = 1;
}

sub shutdown () {
    return unless $enabled;
    my $done = OpenTelemetry->tracer_provider->shutdown;
    $done->get if ref $done && $done->can('get');
}

sub start_server_span ($c) {
    # W3C trace context from the request, under lower-cased names (the default getter reads a hash).
    my $headers = $c->req->headers;
    my %carrier = map { lc($_) => $headers->header($_) } @{$headers->names};
    return OpenTelemetry->tracer_provider->tracer(name => 'golden')->create_span(
        name   => $c->req->method,
        kind   => SPAN_KIND_SERVER,
        parent => OpenTelemetry->propagator->extract(\%carrier),
    );
}

sub end_server_span ($span, $method, $route, $status) {
    $span->set_name("$method $route");
    $span->set_attribute('http.request.method' => $method);
    $span->set_attribute('http.route' => $route);
    $span->set_attribute('http.response.status_code' => $status);
    $span->set_status(SPAN_STATUS_ERROR) if $status >= 500;
    $span->end;
}

1;
