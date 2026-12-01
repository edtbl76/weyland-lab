<?php
// C11: OpenTelemetry over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set, else nothing (a no-op tracer). The server
// span is started and named by RequestMiddleware (OpenTelemetry's Slim auto-instrumentation needs the opentelemetry C
// extension, which the image does not carry). The batch processor exports on its schedule; the worker shuts the
// provider down after the drain, which flushes what is left. B266.
declare(strict_types=1);

namespace Golden;

use OpenTelemetry\API\Trace\NoopTracer;
use OpenTelemetry\API\Trace\SpanInterface;
use OpenTelemetry\API\Trace\SpanKind;
use OpenTelemetry\API\Trace\StatusCode;
use OpenTelemetry\API\Trace\TracerInterface;
use OpenTelemetry\API\Trace\Propagation\TraceContextPropagator;
use OpenTelemetry\Contrib\Otlp\OtlpHttpTransportFactory;
use OpenTelemetry\Contrib\Otlp\SpanExporter;
use OpenTelemetry\SDK\Common\Attribute\Attributes;
use OpenTelemetry\SDK\Resource\ResourceInfo;
use OpenTelemetry\SDK\Resource\ResourceInfoFactory;
use OpenTelemetry\SDK\Trace\SpanProcessor\BatchSpanProcessor;
use OpenTelemetry\SDK\Trace\TracerProvider;
use OpenTelemetry\SDK\Trace\TracerProviderInterface;
use Psr\Http\Message\ServerRequestInterface;

final class Tracing
{
    private static ?TracerProviderInterface $provider = null;
    private static ?TracerInterface $tracer = null;

    /** @param array<string, string> $env */
    public static function init(string $service, array $env): void
    {
        $endpoint = $env['OTEL_EXPORTER_OTLP_ENDPOINT'] ?? '';
        if ($endpoint === '') {
            return;
        }
        $transport = (new OtlpHttpTransportFactory())->create(rtrim($endpoint, '/') . '/v1/traces', 'application/x-protobuf');
        $resource = ResourceInfoFactory::emptyResource()
            ->merge(ResourceInfo::create(Attributes::create(['service.name' => $service])));
        self::$provider = TracerProvider::builder()
            ->addSpanProcessor(BatchSpanProcessor::builder(new SpanExporter($transport))->build())
            ->setResource($resource)
            ->build();
        self::$tracer = self::$provider->getTracer('golden');
    }

    public static function shutdown(): void
    {
        self::$provider?->shutdown();
        self::$provider = null;
        self::$tracer = null;
    }

    public static function startServerSpan(ServerRequestInterface $request): SpanInterface
    {
        $carrier = ['traceparent' => $request->getHeaderLine('traceparent'), 'tracestate' => $request->getHeaderLine('tracestate')];
        return (self::$tracer ?? NoopTracer::getInstance())
            ->spanBuilder($request->getMethod())
            ->setSpanKind(SpanKind::KIND_SERVER)
            ->setParent(TraceContextPropagator::getInstance()->extract(array_filter($carrier)))
            ->startSpan();
    }

    public static function endServerSpan(SpanInterface $span, string $method, string $route, int $status): void
    {
        $span->updateName("$method $route")
            ->setAttribute('http.request.method', $method)
            ->setAttribute('http.route', $route)
            ->setAttribute('http.response.status_code', $status);
        if ($status >= 500) {
            $span->setStatus(StatusCode::STATUS_ERROR);
        }
        $span->end();
    }
}
