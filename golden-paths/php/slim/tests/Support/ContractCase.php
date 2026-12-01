<?php
// The request helpers every contract test uses: a fresh runtime (store, settings, log capture) and one call through the
// REAL Slim app, in-process (no server). B266.
declare(strict_types=1);

namespace Golden\Tests\Support;

use Golden\App;
use Golden\InMemoryItemStore;
use Golden\ItemStore;
use Golden\Runtime;
use Golden\Settings;
use PHPUnit\Framework\TestCase;
use Slim\App as SlimApp;
use Slim\Psr7\Factory\ServerRequestFactory;
use Slim\Psr7\Factory\StreamFactory;

abstract class ContractCase extends TestCase
{
    /** @var list<string> the log lines the runtime wrote */
    protected array $lines = [];
    protected Runtime $runtime;
    /** @var SlimApp<\Psr\Container\ContainerInterface> */
    private SlimApp $app;

    /** @param array<string, string> $env */
    protected function fresh(?ItemStore $store = null, array $env = []): void
    {
        $this->lines = [];
        $this->runtime = new Runtime(
            Settings::fromEnv($env),
            $store ?? new InMemoryItemStore(),
            function (string $line): void {
                $this->lines[] = $line;
            },
        );
        $this->runtime->open();
        $this->app = App::create($this->runtime, testRoutes: true);
    }

    /** @return array{0: int, 1: string, 2: string} status, body, X-Request-ID */
    protected function call(string $method, string $path, ?string $body = null, ?string $rid = null): array
    {
        $request = (new ServerRequestFactory())->createServerRequest($method, $path);
        if ($body !== null) {
            $request = $request->withHeader('Content-Type', 'application/json')
                ->withBody((new StreamFactory())->createStream($body));
        }
        if ($rid !== null) {
            $request = $request->withHeader('X-Request-ID', $rid);
        }
        $response = $this->app->handle($request);
        return [$response->getStatusCode(), trim((string) $response->getBody()), $response->getHeaderLine('X-Request-ID')];
    }

    /** @return array<mixed> */
    protected static function json(string $text): array
    {
        $decoded = json_decode($text, true, 512, JSON_THROW_ON_ERROR);
        self::assertIsArray($decoded, $text);
        return $decoded;
    }

    protected static function code(string $text): ?string
    {
        $decoded = json_decode($text, true);
        return is_array($decoded) ? ($decoded['error']['code'] ?? null) : null;
    }

    protected static function namesField(string $text, string $field): bool
    {
        foreach (self::json($text)['error']['fields'] ?? [] as $f) {
            if (($f['field'] ?? null) === $field) {
                return true;
            }
        }
        return false;
    }
}
