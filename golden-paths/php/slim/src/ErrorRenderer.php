<?php
// C3: Slim's error middleware hands every error here, and every error leaves as the one envelope: an ApiError as it is,
// Slim's no-route and wrong-method errors as 404 and 405, anything else as a 500 whose detail goes to the log only.
// B266.
declare(strict_types=1);

namespace Golden;

use Psr\Http\Message\ResponseFactoryInterface;
use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Slim\Exception\HttpMethodNotAllowedException;
use Slim\Exception\HttpNotFoundException;

final class ErrorRenderer
{
    public function __construct(private readonly Runtime $runtime, private readonly ResponseFactoryInterface $responses)
    {
    }

    public function __invoke(ServerRequestInterface $request, \Throwable $error): ResponseInterface
    {
        $rid = (string) $request->getAttribute(RequestMiddleware::REQUEST_ID_ATTRIBUTE, '');
        $api = match (true) {
            $error instanceof ApiError => $error,
            $error instanceof HttpNotFoundException => ApiError::notFound(
                sprintf('no route for %s %s', $request->getMethod(), $request->getUri()->getPath())),
            $error instanceof HttpMethodNotAllowedException => ApiError::methodNotAllowed(),
            default => null,
        };
        if ($api === null) {
            $this->runtime->log(Http::errorLine($rid, $error));
            $api = ApiError::internal();
        }
        $response = $this->responses->createResponse($api->status);
        $response->getBody()->write(Http::envelope($api, $rid));
        return $response->withHeader('Content-Type', 'application/json');
    }
}
