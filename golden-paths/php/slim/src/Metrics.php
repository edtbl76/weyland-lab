<?php
// C5 plus the minimal contract's hello counter: prometheus_client_php on in-memory storage, which lives as long as the
// FrankenPHP worker (one worker, so one registry). Each runtime has its own registry: the tests build many. B266.
declare(strict_types=1);

namespace Golden;

use Prometheus\CollectorRegistry;
use Prometheus\Counter;
use Prometheus\Histogram;
use Prometheus\RenderTextFormat;
use Prometheus\Storage\InMemory;

final class Metrics
{
    public readonly Counter $hello;
    private readonly CollectorRegistry $registry;
    private readonly Counter $requests;
    private readonly Histogram $latency;

    public function __construct()
    {
        $this->registry = new CollectorRegistry(new InMemory(), false);
        $this->hello = $this->registry->registerCounter('golden', 'hello_requests_total', 'Calls to the demo /hello endpoint');
        $this->requests = $this->registry->registerCounter('http', 'requests_total',
            'HTTP requests by route template and status', ['route', 'status']);
        $this->latency = $this->registry->registerHistogram('http', 'request_duration_seconds',
            'HTTP request latency by route template', ['route']);
    }

    /** One request under its route template ("unmatched" when no route matched). */
    public function observe(string $route, int $status, float $seconds): void
    {
        $this->requests->inc([$route, (string) $status]);
        $this->latency->observe($seconds, [$route]);
    }

    public function render(): string
    {
        return (new RenderTextFormat())->render($this->registry->getMetricFamilySamples());
    }
}
