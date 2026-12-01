<?php
// The matched route's pattern, carried OUT of Slim's routing to the outer middleware: routing resolves the route on the
// request it passes inward, which the outer middleware never sees, so the request carries this holder and the
// innermost middleware fills it. B266.
declare(strict_types=1);

namespace Golden;

use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\MiddlewareInterface;
use Psr\Http\Server\RequestHandlerInterface;
use Slim\Routing\RouteContext;

final class RouteHolder implements MiddlewareInterface
{
    public const ATTRIBUTE = 'golden.route';

    public ?string $pattern = null;

    /** The innermost middleware (after routing): records the route the request matched into the request's holder. */
    public function process(ServerRequestInterface $request, RequestHandlerInterface $handler): ResponseInterface
    {
        $holder = $request->getAttribute(self::ATTRIBUTE);
        $route = $request->getAttribute(RouteContext::ROUTE);
        if ($holder instanceof self && $route instanceof \Slim\Interfaces\RouteInterface) {
            $holder->pattern = $route->getPattern();
        }
        return $handler->handle($request);
    }
}
