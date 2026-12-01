<?php
// The process's runtime: the settings, the store, the metrics, readiness and the log. Built from the env when the
// FrankenPHP worker boots (public/index.php), opened before it serves, closed after Caddy drains; the tests build their
// own. B266.
declare(strict_types=1);

namespace Golden;

final class Runtime
{
    public readonly Metrics $metrics;
    private bool $ready = false;
    /** @var \Closure(string): void */
    private readonly \Closure $log;

    /** @param callable(string): void $log */
    public function __construct(public readonly Settings $settings, public readonly ItemStore $store, callable $log)
    {
        $this->metrics = new Metrics();
        $this->log = \Closure::fromCallable($log);
    }

    /** @param array<string, string> $env C6 + C7: refuses a bad configuration before anything serves. */
    public static function fromEnv(array $env): self
    {
        return new self(Settings::fromEnv($env), Stores::fromEnv($env), self::stderr(...));
    }

    public static function stderr(string $line): void
    {
        file_put_contents('php://stderr', $line . "\n");
    }

    public function log(string $line): void
    {
        ($this->log)($line);
    }

    public function ready(): bool
    {
        return $this->ready;
    }

    /** C8: the store opens, then the service is ready. */
    public function open(): void
    {
        $this->store->open();
        $this->ready = true;
    }

    /** C8: the graceful stop has begun; the service is no longer ready. */
    public function draining(): void
    {
        $this->ready = false;
    }

    public function close(): void
    {
        $this->ready = false;
        $this->store->close();
    }
}
