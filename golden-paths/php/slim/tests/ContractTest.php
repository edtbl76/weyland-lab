<?php
// Deep contract v2 (B266): the minimal contract and C1-C8, one test per row, against the REAL Slim app in-process.
// The rows and expected values are the same as every other ecosystem's harness (docs/concepts/golden-path-capabilities.md).
declare(strict_types=1);

namespace Golden\Tests;

use Golden\App;
use Golden\InMemoryItemStore;
use Golden\Item;
use Golden\ItemStore;
use Golden\Settings;
use Golden\Stores;
use Golden\Tests\Support\ContractCase;

/** A store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash). */
final class BrokenStore implements ItemStore
{
    public function open(): void {}
    public function close(): void {}
    public function create(string $name, array $tags): Item { throw new \RuntimeException('store detail: connection reset'); }
    public function get(int $id): ?Item { throw new \RuntimeException('store detail: connection reset'); }
    public function list(int $limit, int $offset): array { throw new \RuntimeException('store detail: connection reset'); }
}

final class ContractTest extends ContractCase
{
    public function testHealthIsOk(): void
    {
        $this->fresh();
        [$status, $body] = $this->call('GET', '/health');
        self::assertSame([200, ['status' => 'ok']], [$status, self::json($body)]);
    }

    public function testHelloReturnsTheKnownPayload(): void
    {
        $this->fresh();
        self::assertSame(
            ['service' => App::SERVICE_NAME, 'message' => 'hello, weyland'],
            self::json($this->call('GET', '/hello')[1]),
        );
        self::assertSame('golden-php-slim', App::SERVICE_NAME);
    }

    public function testMetricsExposesPrometheus(): void
    {
        $this->fresh();
        $this->call('GET', '/hello');
        self::assertStringContainsString('golden_hello_requests_total 1', $this->call('GET', '/metrics')[1]);
    }

    public function testC1CreateGetAndList(): void
    {
        $this->fresh();
        [$status, $made] = $this->call('POST', '/items', '{"name":"widget","tags":["a"]}');
        self::assertSame([201, ['id' => 1, 'name' => 'widget', 'tags' => ['a']]], [$status, self::json($made)]);
        self::assertSame(self::json($made), self::json($this->call('GET', '/items/1')[1]));
        self::assertSame(
            ['items' => [self::json($made)], 'limit' => 20, 'offset' => 0],
            self::json($this->call('GET', '/items')[1]),
        );
    }

    public function testC1LimitAndOffsetPageTheList(): void
    {
        $this->fresh();
        foreach (['a', 'b', 'c'] as $name) {
            $this->call('POST', '/items', json_encode(['name' => $name], JSON_THROW_ON_ERROR));
        }
        self::assertSame(
            ['items' => [['id' => 2, 'name' => 'b', 'tags' => []]], 'limit' => 1, 'offset' => 1],
            self::json($this->call('GET', '/items?limit=1&offset=1')[1]),
        );
    }

    public function testC2AnInvalidBodyIsA422NamingTheField(): void
    {
        $this->fresh();
        $cases = [
            ['{"name":""}', 'name'], [json_encode(['name' => str_repeat('x', 65)], JSON_THROW_ON_ERROR), 'name'],
            ['{"tags":[]}', 'name'], ['{"name":"ok","tags":["1","2","3","4","5","6"]}', 'tags'],
            ['{"name":"ok","tags":[1]}', 'tags'], ['{"name":"ok","tags":"not-a-list"}', 'tags'], ['{"name":1}', 'name'],
        ];
        foreach ($cases as [$body, $field]) {
            [$status, $text] = $this->call('POST', '/items', $body);
            self::assertTrue(
                $status === 422 && self::code($text) === 'validation_failed' && self::namesField($text, $field),
                "$body -> $status $text (want 422 naming $field)",
            );
        }
    }

    public function testC2AnInvalidQueryOrIdIsA422NamingIt(): void
    {
        $this->fresh();
        $cases = [['/items?limit=0', 'limit'], ['/items?limit=101', 'limit'], ['/items?offset=-1', 'offset'],
            ['/items?limit=x', 'limit'], ['/items/abc', 'id']];
        foreach ($cases as [$path, $field]) {
            [$status, $text] = $this->call('GET', $path);
            self::assertTrue($status === 422 && self::namesField($text, $field), "$path -> $status $text");
        }
    }

    public function testC2MalformedJsonIsA422(): void
    {
        $this->fresh();
        [$status, $text] = $this->call('POST', '/items', '{"name":');
        self::assertTrue($status === 422 && self::code($text) === 'validation_failed', "$status $text");
    }

    public function testC3AnUnknownIdIsA404EnvelopeWithTheRequestId(): void
    {
        $this->fresh();
        [$status, $text] = $this->call('GET', '/items/999', rid: 'rid-404');
        $envelope = ['error' => ['code' => 'not_found', 'message' => 'item 999 not found', 'request_id' => 'rid-404']];
        self::assertSame([404, $envelope], [$status, self::json($text)]);
    }

    public function testC3AnUnknownRouteIsA404Envelope(): void
    {
        $this->fresh();
        [$status, $text] = $this->call('GET', '/nope', rid: 'rid-nope');
        self::assertTrue(
            $status === 404 && self::code($text) === 'not_found' && str_contains($text, 'rid-nope'),
            "$status $text",
        );
    }

    public function testC3AMethodTheRouteDoesNotTakeIsAnEnvelope(): void
    {
        $this->fresh();
        [$status, $text] = $this->call('DELETE', '/health', rid: 'rid-method');
        self::assertTrue(
            in_array($status, [404, 405], true) && str_contains($text, '"request_id":"rid-method"'),
            "$status $text",
        );
    }

    public function testC3AnUnhandledErrorIsA500ThatHidesTheDetail(): void
    {
        $this->fresh();
        [$status, $text] = $this->call('GET', '/boom', rid: 'rid-boom');
        self::assertTrue(
            $status === 500 && self::code($text) === 'internal' && !str_contains($text, 'secret detail')
                && str_contains($text, 'rid-boom'),
            "$status $text",
        );
        self::assertStringContainsString('secret detail', implode("\n", $this->lines));
        self::assertSame(200, $this->call('GET', '/health')[0], 'still serving');
    }

    public function testC3AStoreFailureIsA500OnEveryItemsRoute(): void
    {
        $this->fresh(new BrokenStore());
        foreach ([['POST', '/items', '{"name":"x"}'], ['GET', '/items/1', null], ['GET', '/items', null]] as [$m, $p, $b]) {
            [$status, $text] = $this->call($m, $p, $b);
            self::assertTrue(
                $status === 500 && self::code($text) === 'internal' && !str_contains($text, 'store detail'),
                "$m $p -> $status $text",
            );
        }
        self::assertSame(3, substr_count(implode("\n", $this->lines), 'store detail'));
    }

    public function testC4TheRequestIdIsEchoedOrGenerated(): void
    {
        $this->fresh();
        self::assertSame('abc-123', $this->call('GET', '/health', rid: 'abc-123')[2]);
        self::assertMatchesRegularExpression('/\A[0-9a-f]{32}\z/', $this->call('GET', '/health')[2]);
    }

    public function testC4OneJsonAccessLogLinePerRequest(): void
    {
        $this->fresh();
        $this->call('GET', '/items/42', rid: 'log-rid');
        $mine = array_values(array_filter($this->lines, static fn (string $l): bool => str_contains($l, '"path":"/items/42"')));
        self::assertCount(1, $mine, implode("\n", $mine));
        self::assertMatchesRegularExpression(
            '#\A\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+\}\z#',
            $mine[0],
        );
    }

    public function testC5PerRouteCounterAndHistogramByTemplate(): void
    {
        $this->fresh();
        $this->call('GET', '/items/12345');
        $text = $this->call('GET', '/metrics')[1];
        self::assertStringContainsString('http_requests_total{route="/items/{id}",status="404"} 1', $text);
        self::assertStringContainsString('http_request_duration_seconds_bucket{', $text);
        self::assertStringNotContainsString('route="/items/12345"', $text);
    }

    public function testC6TheGreetingShapesHello(): void
    {
        $this->fresh(env: ['GOLDEN_GREETING' => 'hi there']);
        self::assertStringContainsString('hi there', $this->call('GET', '/hello')[1]);
    }

    public function testC6AnEmptyGreetingIsRefused(): void
    {
        $this->expectExceptionObject(new \InvalidArgumentException(Settings::EMPTY_GREETING));
        Settings::fromEnv(['GOLDEN_GREETING' => ' ']);
    }

    public function testC6ABackendWithoutTheIntegrationPackagesIsRefused(): void
    {
        if (Stores::missingBackends() === []) {
            self::fail('the unit lane must run WITHOUT the integration packages (they never reach the image)');
        }
        $this->expectException(\InvalidArgumentException::class);
        $this->expectExceptionMessage(Stores::WITHOUT_BACKENDS);
        Stores::fromEnv(['GOLDEN_DATABASE_URL' => 'postgresql://x']);
    }

    public function testC7TheInjectedStoreServesTheRoutes(): void
    {
        $store = new InMemoryItemStore();
        $store->create('pre-seeded', ['di']);
        $this->fresh($store);
        self::assertStringContainsString('"name":"pre-seeded"', $this->call('GET', '/items/1')[1]);
    }

    public function testC8ReadyIs503UntilReadyAndClosingClosesTheStore(): void
    {
        $store = new InMemoryItemStore();
        $this->fresh($store);
        self::assertSame(200, $this->call('GET', '/ready')[0]);
        $this->runtime->draining();
        [$status, $text] = $this->call('GET', '/ready');
        self::assertTrue($status === 503 && self::code($text) === 'not_ready', "$status $text");
        $this->runtime->close();
        self::assertTrue($store->closed());
    }
}
