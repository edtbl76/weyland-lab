<?php
// The deep contract v2 smoke sequence (B266; the PHP twin of v2_smoke.py): starts the server given as its arguments,
// waits for /ready, then runs /hello, create -> get -> list -> 404 envelope -> 422 envelope -> X-Request-ID echo.
// PHP's standard library only. Exit 0 every step held, 1 with the first failing step, 2 usage.
declare(strict_types=1);

if ($argc < 2) {
    fwrite(STDERR, "usage: php smoke/v2_smoke.php <server command...>\n");
    exit(2);
}
$port = (int) (getenv('PORT') ?: 8080);

/** @return array{0: int, 1: string, 2: ?string} status, body, X-Request-ID */
function call(int $port, string $method, string $path, ?string $body = null, ?string $rid = null): array
{
    $headers = ['Content-Type: application/json'];
    if ($rid !== null) {
        $headers[] = "X-Request-ID: $rid";
    }
    $context = stream_context_create(['http' => ['method' => $method, 'header' => $headers, 'content' => $body ?? '',
        'timeout' => 5, 'ignore_errors' => true]]);
    $text = @file_get_contents("http://127.0.0.1:$port$path", false, $context);
    $lines = $http_response_header ?? [];
    preg_match('#^HTTP/\S+ (\d+)#', $lines[0] ?? '', $m);
    $echoed = null;
    foreach ($lines as $line) {
        if (stripos($line, 'x-request-id:') === 0) {
            $echoed = trim(substr($line, 13));
        }
    }
    return [(int) ($m[1] ?? 0), trim((string) $text), $echoed];
}

function code(string $text): ?string
{
    $decoded = json_decode($text, true);
    return is_array($decoded) ? ($decoded['error']['code'] ?? null) : null;
}

function sequence(int $port): ?string
{
    [$status, $text] = call($port, 'GET', '/hello');
    if ($status !== 200 || (json_decode($text, true)['message'] ?? null) !== 'hello, weyland') {
        return "/hello returned $status $text";
    }
    [$status, $made] = call($port, 'POST', '/items', '{"name":"smoke","tags":["v2"]}');
    if ($status !== 201) {
        return "create returned $status $made";
    }
    $item = json_decode($made, true);
    [$status, $got] = call($port, 'GET', "/items/{$item['id']}");
    if ($status !== 200 || json_decode($got, true) !== $item) {
        return "get returned $status $got";
    }
    [$status, $page] = call($port, 'GET', '/items?limit=100');
    if ($status !== 200 || !in_array($item, json_decode($page, true)['items'] ?? [], true)) {
        return "list returned $status $page";
    }
    [$status, $text] = call($port, 'GET', '/items/999999999');
    if ($status !== 404 || code($text) !== 'not_found') {
        return "unknown item returned $status $text";
    }
    [$status, $text] = call($port, 'POST', '/items', '{"name":""}');
    if ($status !== 422 || code($text) !== 'validation_failed') {
        return "invalid body returned $status $text";
    }
    [, , $rid] = call($port, 'GET', '/health', rid: 'smoke-rid');
    return $rid === 'smoke-rid' ? null : 'X-Request-ID was not echoed (got ' . var_export($rid, true) . ')';
}

$server = proc_open(array_slice($argv, 1), [0 => ['file', '/dev/null', 'r'], 1 => STDOUT, 2 => STDERR], $pipes);
if (!is_resource($server)) {
    fwrite(STDERR, "SMOKE FAIL: the server did not start\n");
    exit(1);
}
$problem = '/ready never became ready';
for ($i = 0; $i < 120; $i++) {
    if (!proc_get_status($server)['running']) {
        $problem = 'server exited during startup';
        break;
    }
    if (call($port, 'GET', '/ready')[0] === 200) {
        $problem = sequence($port);
        break;
    }
    usleep(500_000);
}
proc_terminate($server, 15);
for ($i = 0; $i < 400 && proc_get_status($server)['running']; $i++) {
    usleep(100_000);
}
proc_close($server);
if ($problem !== null) {
    fwrite(STDERR, "SMOKE FAIL: $problem\n");
    exit(1);
}
echo "SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence\n";
