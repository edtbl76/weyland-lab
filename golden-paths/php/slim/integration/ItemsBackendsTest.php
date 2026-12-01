<?php
// Deep contract v2, integration tier (B266): the adapters against REAL Postgres, Valkey, Redpanda and MinIO, and this
// path's own API on Postgres. Outside tests/, so the unit lane never collects it; phpunit-integration.xml (the
// integration-php CI step, with the integration packages and extensions added) runs it. A missing backend setting
// FAILS: never "passed".
declare(strict_types=1);

namespace Golden\Tests\Integration;

use Golden\Backends\AttachmentStore;
use Golden\Backends\CachedItemStore;
use Golden\Backends\EventingItemStore;
use Golden\Backends\PostgresItemStore;
use Golden\InMemoryItemStore;
use Golden\Stores;
use PHPUnit\Framework\TestCase;

final class ItemsBackendsTest extends TestCase
{
    use BackendSettings;

    public function testPostgresStoresItemsAcrossAReopen(): void
    {
        $store = new PostgresItemStore(self::database());
        $store->open();
        $made = $store->create('pg-item', ['x']);
        self::assertEquals($made, $store->get($made->id));
        $store->close();
        $again = new PostgresItemStore(self::database());
        $again->open();
        self::assertEquals($made, $again->get($made->id));
        $again->close();
    }

    public function testValkeyServesTheSecondRead(): void
    {
        $store = new CachedItemStore(new PostgresItemStore(self::database()), self::setting('GOLDEN_VALKEY_URL'));
        $store->open();
        $made = $store->create('cached', ['a', 'b']);
        self::assertEquals([$made, 0], [$store->get($made->id), $store->hits]); // Postgres, then cached
        self::assertEquals([$made, 1], [$store->get($made->id), $store->hits]); // Valkey
        $store->close();
    }

    public function testRedpandaReceivesItemCreated(): void
    {
        $bootstrap = self::setting('GOLDEN_KAFKA_BOOTSTRAP');
        $topic = 'items-' . bin2hex(random_bytes(4));
        $store = new EventingItemStore(new PostgresItemStore(self::database()), $bootstrap, $topic);
        $store->open();
        $made = $store->create('evented', []);
        $store->close();
        $conf = new \RdKafka\Conf();
        $conf->set('bootstrap.servers', $bootstrap);
        $conf->set('group.id', 'golden-test-' . bin2hex(random_bytes(4)));
        $conf->set('auto.offset.reset', 'earliest');
        $consumer = new \RdKafka\KafkaConsumer($conf);
        $consumer->subscribe([$topic]);
        $message = null;
        $deadline = microtime(true) + 30;
        while ($message === null && microtime(true) < $deadline) {
            $polled = $consumer->consume(500);
            if ($polled->err === RD_KAFKA_RESP_ERR_NO_ERROR) {
                $message = $polled;
            }
        }
        $consumer->close();
        self::assertNotNull($message, 'no item.created event within 30s');
        self::assertSame(['type' => 'item.created', 'item' => $made->jsonSerialize()], json_decode((string) $message->payload, true));
    }

    public function testMinioStoresAndReturnsAnAttachment(): void
    {
        $attachments = new AttachmentStore(self::setting('GOLDEN_S3_ENDPOINT'),
            (string) (getenv('GOLDEN_S3_BUCKET') ?: 'golden-items'), self::setting('GOLDEN_S3_ACCESS_KEY'),
            self::setting('GOLDEN_S3_SECRET_KEY'), (string) (getenv('GOLDEN_S3_REGION') ?: 'us-east-1'));
        $attachments->ensureBucket();
        $attachments->put(7, 'attachment-bytes');
        self::assertSame('attachment-bytes', $attachments->get(7));
    }

    public function testTheComposedStoreComesFromEnv(): void
    {
        self::database();
        /** @var array<string, string> $env */
        $env = getenv();
        self::assertInstanceOf(EventingItemStore::class, Stores::fromEnv($env));
        self::assertInstanceOf(InMemoryItemStore::class, Stores::fromEnv([]));
    }

    /**
     * Replicas open the store at the same moment: proven on a database of its own (the race starts from no table), with
     * eight PROCESSES (PHP has no threads). CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the
     * advisory lock serialises them.
     */
    public function testConcurrentOpensMigrateTheTableOnce(): void
    {
        [$dsn, $user, $password] = PostgresItemStore::dsn(self::database());
        $admin = new \PDO($dsn, $user, $password, [\PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION]);
        $admin->exec('SET client_min_messages TO warning');
        // a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
        $admin->exec('DROP DATABASE IF EXISTS golden_race_php WITH (FORCE)');
        $admin->exec('CREATE DATABASE golden_race_php');
        try {
            $raceUrl = (string) preg_replace('#/[^/]*\z#', '/golden_race_php', self::database());
            $opener = 'require $argv[1]; $s = new Golden\Backends\PostgresItemStore($argv[2]); $s->open(); $s->close();';
            $children = [];
            for ($i = 0; $i < 8; $i++) {
                $children[] = proc_open(['php', '-r', $opener, __DIR__ . '/../vendor/autoload.php', $raceUrl],
                    [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
                $children[$i] = [$children[$i], $pipes];
            }
            $failures = [];
            foreach ($children as [$child, $pipes]) {
                $output = stream_get_contents($pipes[1]) . stream_get_contents($pipes[2]);
                if (proc_close($child) !== 0) {
                    $failures[] = trim($output);
                }
            }
            self::assertSame([], $failures, 'a concurrent open failed');
        } finally {
            $admin->exec('DROP DATABASE IF EXISTS golden_race_php WITH (FORCE)');
        }
    }
}
