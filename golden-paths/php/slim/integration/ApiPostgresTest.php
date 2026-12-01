<?php
// Deep contract v2, integration tier (B266): this path's API on Postgres (see ItemsBackendsTest.php for the tier).
declare(strict_types=1);

namespace Golden\Tests\Integration;

use Golden\Backends\PostgresItemStore;
use Golden\Tests\Support\ContractCase;

/**
 * This path's own API on Postgres: an item created through the API is read back through a NEW runtime on a NEW
 * connection, so the API is on the database, not on memory.
 */
final class ApiPostgresTest extends ContractCase
{
    use BackendSettings;

    public function testApiOnPostgres(): void
    {
        $this->fresh(new PostgresItemStore(self::database()));
        [$status, $made] = $this->call('POST', '/items', '{"name":"api-postgres","tags":["it"]}');
        self::assertSame(201, $status, $made);
        $this->runtime->close();
        $this->fresh(new PostgresItemStore(self::database()));
        [$status, $got] = $this->call('GET', '/items/' . self::json($made)['id']);
        self::assertSame([200, self::json($made)], [$status, self::json($got)]);
        $this->runtime->close();
    }
}
