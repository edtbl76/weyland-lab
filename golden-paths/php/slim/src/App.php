<?php
// Golden path — PHP / Slim 4 (B160; deep contract v2, B266) on FrankenPHP worker mode. Runnable, ephemeral,
// extendable. The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in Slim's idiom:
//
//   C1 routing      GET /items?limit&offset, GET /items/{id}, POST /items
//   C2 validation   respect/validation rules per field: a bad body, query, id or JSON is a 422 naming the field
//   C3 errors       Slim's error middleware with one handler (ErrorRenderer): every error leaves as the envelope
//   C4 middleware   RequestMiddleware (PSR-15): X-Request-ID + one JSON access-log line per request
//   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the route pattern
//   C6 config       Settings::fromEnv when the worker boots: an empty GOLDEN_GREETING stops startup
//   C7 DI           PHP-DI (the Slim bridge): routes declare the ItemStore, Settings and Metrics they need
//   C8 lifecycle    public/index.php: the store opens before the worker serves; Caddy drains on SIGTERM, then it closes
//   C9 tests        the app in-process (tests/ContractTest.php), and FrankenPHP for real (tests/ProcessTest.php)
//   C10 OpenAPI     skipped: Slim produces no native document
//   C11 tracing     OpenTelemetry over OTLP/HTTP, when the endpoint is set (src/Tracing.php)
//
// Scaffold FROM it: scripts/new-service.sh php/slim <your-service>.
declare(strict_types=1);

namespace Golden;

use DI\Bridge\Slim\Bridge;
use DI\ContainerBuilder;
use Psr\Http\Message\ResponseInterface as Response;
use Psr\Http\Message\ServerRequestInterface as Request;
use Respect\Validation\Exceptions\NestedValidationException;
use Respect\Validation\Validator as v;
use Slim\App as SlimApp;

final class App
{
    // The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
    public const SERVICE_NAME = 'golden-php-slim';

    /**
     * @param bool $testRoutes the tests' routes: an unhandled error and an in-flight request
     * @return SlimApp<\Psr\Container\ContainerInterface>
     */
    public static function create(Runtime $runtime, bool $testRoutes = false): SlimApp
    {
        $container = (new ContainerBuilder())->addDefinitions([
            Runtime::class => $runtime,
            ItemStore::class => $runtime->store,
            Settings::class => $runtime->settings,
            Metrics::class => $runtime->metrics,
        ])->build();
        $app = Bridge::create($container);

        $app->add(new RouteHolder());
        $app->addRoutingMiddleware();
        $app->addErrorMiddleware(false, false, false)
            ->setDefaultErrorHandler(new ErrorRenderer($runtime, $app->getResponseFactory()));
        $app->add(new RequestMiddleware($runtime));

        $app->get('/health', static fn (Response $response): Response => self::json($response, ['status' => 'ok']));
        $app->get('/ready', static function (Response $response, Runtime $runtime): Response {
            if (!$runtime->ready()) {
                throw ApiError::notReady();
            }
            return self::json($response, ['status' => 'ready']);
        });
        $app->get('/hello', static function (Response $response, Settings $settings, Metrics $metrics): Response {
            $metrics->hello->inc();
            return self::json($response, ['service' => self::SERVICE_NAME, 'message' => $settings->greeting]);
        });
        $app->get('/metrics', static function (Response $response, Metrics $metrics): Response {
            $response->getBody()->write($metrics->render());
            return $response->withHeader('Content-Type', 'text/plain; version=0.0.4');
        });
        $app->get('/items', static function (Request $request, Response $response, ItemStore $store): Response {
            $query = $request->getQueryParams();
            $limit = Http::intParam('limit', $query['limit'] ?? null, 20, 1, 100);
            $offset = Http::intParam('offset', $query['offset'] ?? null, 0, 0, 2 ** 31 - 1);
            return self::json($response, ['items' => $store->list($limit, $offset), 'limit' => $limit, 'offset' => $offset]);
        });
        $app->get('/items/{id}', static function (Response $response, ItemStore $store, string $id): Response {
            $itemId = Http::itemId($id);
            $item = $store->get($itemId) ?? throw ApiError::notFound("item $itemId not found");
            return self::json($response, $item);
        });
        $app->post('/items', static function (Request $request, Response $response, ItemStore $store): Response {
            $body = self::itemBody(Http::jsonBody((string) $request->getBody()));
            return self::json($response->withStatus(201), $store->create($body['name'], $body['tags']));
        });

        if ($testRoutes) {
            $app->get('/boom', static fn (): Response => throw new \RuntimeException('secret detail'));
            $app->get('/slow', static function (Response $response): Response {
                $gate = (string) getenv('GOLDEN_SLOW_GATE');
                touch("$gate/entered");
                while (!file_exists("$gate/release")) {
                    usleep(50_000);
                }
                return self::json($response, ['done' => true]);
            });
        }
        return $app;
    }

    /**
     * C2: the body's rules (name 1-64 characters, at most 5 tags, each a string), respect/validation's idiom; every
     * failing field is named.
     *
     * @return array{name: string, tags: list<string>}
     */
    private static function itemBody(mixed $body): array
    {
        if (!is_array($body) || array_is_list($body) && $body !== []) {
            throw ApiError::invalid(['field' => 'body', 'message' => 'must be a JSON object']);
        }
        $rules = [
            'name' => v::stringType()->length(1, 64),
            'tags' => v::optional(v::arrayType()->length(null, 5)->each(v::stringType())),
        ];
        $fields = [];
        foreach ($rules as $field => $rule) {
            try {
                $rule->assert($body[$field] ?? null);
            } catch (NestedValidationException $e) {
                $fields[] = ['field' => $field, 'message' => self::firstMessage($e->getMessages())];
            }
        }
        if ($fields !== []) {
            throw ApiError::invalid(...$fields);
        }
        return ['name' => $body['name'], 'tags' => array_values($body['tags'] ?? [])];
    }

    /** @param array<mixed> $messages */
    private static function firstMessage(array $messages): string
    {
        $first = reset($messages);
        return is_array($first) ? self::firstMessage($first) : (string) $first;
    }

    private static function json(Response $response, mixed $data): Response
    {
        $response->getBody()->write(json_encode($data, Http::JSON));
        return $response->withHeader('Content-Type', 'application/json');
    }
}
