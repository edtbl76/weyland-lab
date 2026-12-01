<?php
// Deep contract v2 (B266): the service for REAL, under FrankenPHP worker mode (the Caddyfile the image runs), on a free
// port: start and SIGTERM, the startup refusals (C6), the drain (C8) and an exported span (C11). FrankenPHP must be on
// PATH (the test-php CI step runs in its image); without it these tests FAIL, never skip.
declare(strict_types=1);

namespace Golden\Tests;

use Golden\App;
use Golden\Settings;
use Golden\Stores;
use PHPUnit\Framework\TestCase;

final class ProcessTest extends TestCase
{
    private const ROOT = __DIR__ . '/..';

    private static function freePort(): int
    {
        $server = stream_socket_server('tcp://127.0.0.1:0');
        self::assertNotFalse($server);
        $name = (string) stream_socket_get_name($server, false);
        fclose($server);
        return (int) substr($name, strrpos($name, ':') + 1);
    }

    private static function tempDir(): string
    {
        $dir = sys_get_temp_dir() . '/golden-' . bin2hex(random_bytes(6));
        mkdir($dir);
        return $dir;
    }

    /**
     * Starts the service with $env, yields port, process and the output file, then makes sure the process is gone.
     *
     * @param array<string, string> $env
     * @param callable(int, resource, string): void $body
     */
    private static function withServer(array $env, callable $body): void
    {
        $home = self::tempDir();
        $port = self::freePort();
        $out = $home . '/out.log';
        $base = ['PATH' => (string) getenv('PATH'), 'HOME' => $home, 'XDG_CONFIG_HOME' => $home, 'XDG_DATA_HOME' => $home,
            'PORT' => (string) $port];
        $proc = proc_open(
            ['frankenphp', 'run', '--config', 'Caddyfile'],
            [0 => ['file', '/dev/null', 'r'], 1 => ['file', $out, 'w'], 2 => ['file', $out, 'a']],
            $pipes,
            self::ROOT,
            $base + $env,
        );
        self::assertIsResource($proc, 'frankenphp did not start: it must be on PATH (the FrankenPHP image)');
        try {
            $body($port, $proc, $out);
        } finally {
            if (proc_get_status($proc)['running']) {
                proc_terminate($proc, 9);
            }
            proc_close($proc);
        }
    }

    /** @return array{0: int, 1: string} */
    private static function get(int $port, string $path): array
    {
        $context = stream_context_create(['http' => ['timeout' => 30, 'ignore_errors' => true]]);
        $body = @file_get_contents("http://127.0.0.1:$port$path", false, $context);
        if ($body === false) {
            return [0, ''];
        }
        preg_match('#^HTTP/\S+ (\d+)#', $http_response_header[0] ?? '', $m);
        return [(int) ($m[1] ?? 0), trim($body)];
    }

    /** @param resource $proc */
    private static function waitReady(int $port, $proc): bool
    {
        for ($i = 0; $i < 120; $i++) {
            if (!proc_get_status($proc)['running']) {
                throw new \RuntimeException('the server exited during startup');
            }
            if (self::get($port, '/ready')[0] === 200) {
                return true;
            }
            usleep(250_000);
        }
        return false;
    }

    /** @param resource $proc */
    private static function exitStatus($proc, int $seconds): int
    {
        $deadline = microtime(true) + $seconds;
        while (microtime(true) < $deadline) {
            $status = proc_get_status($proc);
            if (!$status['running']) {
                return $status['exitcode'];
            }
            usleep(100_000);
        }
        throw new \RuntimeException("the server did not exit within {$seconds}s");
    }

    public function testC8TheServiceServesUntilSigtermThenExits0(): void
    {
        self::withServer([], static function (int $port, $proc, string $out): void {
            self::assertTrue(self::waitReady($port, $proc), (string) file_get_contents($out));
            self::assertStringContainsString('"event":"started"', (string) file_get_contents($out));
            proc_terminate($proc, 15);
            self::assertSame(0, self::exitStatus($proc, 40), (string) file_get_contents($out));
            self::assertStringContainsString('"event":"store_closed"', (string) file_get_contents($out));
        });
    }

    public function testC6StartupRefusesBadConfigurationAndExits1(): void
    {
        foreach ([['GOLDEN_GREETING', ' ', Settings::EMPTY_GREETING],
            ['GOLDEN_DATABASE_URL', 'postgresql://x', Stores::WITHOUT_BACKENDS]] as [$key, $value, $says]) {
            self::withServer([$key => $value], static function (int $port, $proc, string $out) use ($key, $value, $says): void {
                self::assertSame(1, self::exitStatus($proc, 90), "$key=" . json_encode($value) . ': ' . file_get_contents($out));
                self::assertStringContainsString($says, (string) file_get_contents($out));
            });
        }
    }

    public function testC8SigtermDrainsAnInFlightRequestBeforeTheStoreCloses(): void
    {
        $gate = self::tempDir();
        self::withServer(['GOLDEN_TEST_ROUTES' => '1', 'GOLDEN_SLOW_GATE' => $gate], static function (int $port, $proc, string $out) use ($gate): void {
            self::assertTrue(self::waitReady($port, $proc), (string) file_get_contents($out));
            $client = proc_open(
                ['php', '-r', '$c = stream_context_create(["http" => ["timeout" => 60]]); echo file_get_contents($argv[1], false, $c);', "http://127.0.0.1:$port/slow"],
                [1 => ['pipe', 'w'], 2 => ['file', '/dev/null', 'w']],
                $pipes,
            );
            self::assertIsResource($client);
            for ($i = 0; $i < 200 && !file_exists("$gate/entered"); $i++) {
                usleep(50_000);
            }
            self::assertFileExists("$gate/entered", 'the slow request never reached its handler');
            proc_terminate($proc, 15);
            usleep(500_000);
            self::assertStringNotContainsString('store_closed', (string) file_get_contents($out), 'the store closed while a request was in flight');
            touch("$gate/release");
            $answer = trim((string) stream_get_contents($pipes[1]));
            proc_close($client);
            self::assertSame('{"done":true}', $answer);
            self::assertSame(0, self::exitStatus($proc, 40), (string) file_get_contents($out));
            self::assertStringContainsString('store_closed', (string) file_get_contents($out));
        });
    }

    public function testC11ARequestExportsAServerSpanOverOtlpHttp(): void
    {
        // The receiver: PHP's built-in server, writing each /v1/traces body to a directory.
        $spool = self::tempDir();
        file_put_contents("$spool/receiver.php", '<?php if (str_starts_with($_SERVER["REQUEST_URI"], "/v1/traces")) {'
            . ' file_put_contents(__DIR__ . "/span-" . hrtime(true), file_get_contents("php://input")); } http_response_code(200);');
        $receiverPort = self::freePort();
        $receiver = proc_open(['php', '-S', "127.0.0.1:$receiverPort", "$spool/receiver.php"],
            [0 => ['file', '/dev/null', 'r'], 1 => ['file', '/dev/null', 'w'], 2 => ['file', '/dev/null', 'w']], $pipes);
        self::assertIsResource($receiver);
        try {
            usleep(500_000);
            self::withServer(['OTEL_EXPORTER_OTLP_ENDPOINT' => "http://127.0.0.1:$receiverPort"], static function (int $port, $proc, string $out) use ($spool): void {
                self::assertTrue(self::waitReady($port, $proc), (string) file_get_contents($out));
                self::assertSame(200, self::get($port, '/health')[0]);
                proc_terminate($proc, 15); // shutting down flushes the span
                self::assertSame(0, self::exitStatus($proc, 40), (string) file_get_contents($out));
                $bodies = '';
                for ($i = 0; $i < 100 && !str_contains($bodies, 'GET /health'); $i++) {
                    usleep(200_000);
                    $bodies = implode('', array_map('file_get_contents', glob("$spool/span-*") ?: []));
                }
                self::assertStringContainsString(App::SERVICE_NAME, $bodies, (string) file_get_contents($out));
                self::assertStringContainsString('GET /health', $bodies);
            });
        } finally {
            proc_terminate($receiver, 9);
            proc_close($receiver);
        }
    }
}
