<?php
// C7: the store the env asks for. A configured backend without the integration packages is a startup failure, never a
// silent fallback to memory. The clients (predis, aws-sdk-php) and the pdo_pgsql/rdkafka extensions exist only in the
// integration tier (composer.json extra.golden-integration; the integration-php CI step). B266.
declare(strict_types=1);

namespace Golden;

final class Stores
{
    public const WITHOUT_BACKENDS = 'GOLDEN_DATABASE_URL is set but the integration packages are not installed';

    /** @return list<string> what the backends need and this process lacks */
    public static function missingBackends(): array
    {
        $missing = [];
        foreach (['pdo_pgsql', 'rdkafka'] as $extension) {
            if (!extension_loaded($extension)) {
                $missing[] = "ext-$extension";
            }
        }
        foreach (['Predis\Client' => 'predis/predis', 'Aws\S3\S3Client' => 'aws/aws-sdk-php'] as $class => $package) {
            if (!class_exists($class)) {
                $missing[] = $package;
            }
        }
        return $missing;
    }

    /** @param array<string, string> $env */
    public static function fromEnv(array $env): ItemStore
    {
        if (($env['GOLDEN_DATABASE_URL'] ?? '') === '') {
            return new InMemoryItemStore();
        }
        $missing = self::missingBackends();
        if ($missing !== []) {
            throw new \InvalidArgumentException(self::WITHOUT_BACKENDS . ' (missing: ' . implode(', ', $missing) . ')');
        }
        return Backends\Backends::compose($env);
    }
}
