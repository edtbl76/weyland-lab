<?php
// The real backends (B266). Their clients exist only in the integration tier: predis and aws-sdk-php come from
// composer.json's extra.golden-integration (the integration-php CI step requires them), pdo_pgsql and rdkafka are PHP
// extensions built in that step. The image carries none of them, and Stores::fromEnv refuses a configured backend
// without them. Composed from the env:
//
//   GOLDEN_DATABASE_URL     Postgres  -> PostgresItemStore (the source of truth; migrates its table on open)
//   GOLDEN_VALKEY_URL       Valkey    -> CachedItemStore   (read-through cache for get)
//   GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> EventingItemStore (publishes item.created to GOLDEN_KAFKA_TOPIC)
//   GOLDEN_S3_ENDPOINT      MinIO     -> AttachmentStore   (bucket, keys and region are config, never a literal)
//
// Proven only against real backends (integration/, the integration-php CI step), never a mock.
declare(strict_types=1);

namespace Golden\Backends;

use Golden\ItemStore;

final class Backends
{
    /** The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden"). */
    public const MIGRATION_LOCK = 0x676F6C64656E;

    /** @param array<string, string> $env */
    public static function compose(array $env): ItemStore
    {
        $store = new PostgresItemStore($env['GOLDEN_DATABASE_URL']);
        if (($env['GOLDEN_VALKEY_URL'] ?? '') !== '') {
            $store = new CachedItemStore($store, $env['GOLDEN_VALKEY_URL']);
        }
        if (($env['GOLDEN_KAFKA_BOOTSTRAP'] ?? '') !== '') {
            $topic = ($env['GOLDEN_KAFKA_TOPIC'] ?? '') !== '' ? $env['GOLDEN_KAFKA_TOPIC'] : 'items';
            $store = new EventingItemStore($store, $env['GOLDEN_KAFKA_BOOTSTRAP'], $topic);
        }
        return $store;
    }
}
