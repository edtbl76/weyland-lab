<?php
// The integration tier's backend settings (B266): a missing one FAILS the test, never "passes" it.
declare(strict_types=1);

namespace Golden\Tests\Integration;

use PHPUnit\Framework\TestCase;

trait BackendSettings
{
    private const REQUIRED = ['GOLDEN_DATABASE_URL', 'GOLDEN_VALKEY_URL', 'GOLDEN_KAFKA_BOOTSTRAP', 'GOLDEN_S3_ENDPOINT',
        'GOLDEN_S3_ACCESS_KEY', 'GOLDEN_S3_SECRET_KEY'];

    private static function setting(string $key): string
    {
        $missing = array_values(array_filter(self::REQUIRED, static fn (string $k): bool => (string) getenv($k) === ''));
        if ($missing !== []) {
            TestCase::fail('integration tier: backend settings missing ' . implode(', ', $missing)
                . "; refusing to run (an unchecked backend is never 'passed')");
        }
        return (string) getenv($key);
    }

    private static function database(): string
    {
        return self::setting('GOLDEN_DATABASE_URL');
    }
}
