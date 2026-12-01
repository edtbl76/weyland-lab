<?php
// C4 + C5 + C11 as one PSR-15 middleware, the outermost: the request id (echoed or generated, on the response), one
// JSON access-log line, the per-route metrics, and the server span named by the route template. B266.
declare(strict_types=1);

namespace Golden;

use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\MiddlewareInterface;
use Psr\Http\Server\RequestHandlerInterface;

final class RequestMiddleware implements MiddlewareInterface
{
    public const REQUEST_ID_ATTRIBUTE = 'golden.request_id';

    public function __construct(private readonly Runtime $runtime)
    {
    }

    public function process(ServerRequestInterface $request, RequestHandlerInterface $handler): ResponseInterface
    {
        $started = hrtime(true);
        $rid = Http::requestId($request->getHeaderLine(Http::REQUEST_ID));
        $holder = new RouteHolder();
        $span = Tracing::startServerSpan($request);
        try {
            $response = $handler->handle(
                $request->withAttribute(self::REQUEST_ID_ATTRIBUTE, $rid)->withAttribute(RouteHolder::ATTRIBUTE, $holder),
            );
        } finally {
            $seconds = (hrtime(true) - $started) / 1e9;
            $route = Http::template($holder->pattern);
            $status = isset($response) ? $response->getStatusCode() : 500;
            $this->runtime->metrics->observe($route, $status, $seconds);
            $this->runtime->log(Http::accessLine($request->getMethod(), $request->getUri()->getPath(), $status, $rid, $seconds));
            Tracing::endServerSpan($span, $request->getMethod(), $route, $status);
        }
        return $response->withHeader(Http::REQUEST_ID, $rid);
    }
}
