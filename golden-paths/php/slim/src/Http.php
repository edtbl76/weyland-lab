<?php
// The HTTP-side rules: the error envelope (C3), the request id and access-log line (C4), the query and id rules and the
// JSON body (C2), and a route's template in the contract's form. B266.
declare(strict_types=1);

namespace Golden;

final class Http
{
    public const REQUEST_ID = 'X-Request-ID';
    public const JSON = JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE;

    /** C3's one error shape: {"error": {code, message, request_id[, fields]}}. */
    public static function envelope(ApiError $error, string $requestId): string
    {
        $body = ['code' => $error->errorCode, 'message' => $error->getMessage(), 'request_id' => $requestId];
        if ($error->fields !== []) {
            $body['fields'] = $error->fields;
        }
        return json_encode(['error' => $body], self::JSON);
    }

    /** The id to use: the one sent, or a new 32-hex one. */
    public static function requestId(string $sent): string
    {
        return $sent === '' ? bin2hex(random_bytes(16)) : $sent;
    }

    /** C4's JSON access-log line, in the order every ecosystem writes it. */
    public static function accessLine(string $method, string $path, int $status, string $requestId, float $seconds): string
    {
        return json_encode(['method' => $method, 'path' => $path, 'status' => $status, 'request_id' => $requestId,
            'duration_ms' => round($seconds * 1000, 3)], self::JSON);
    }

    /** The log line for an unhandled error (its detail never reaches the client). */
    public static function errorLine(string $requestId, \Throwable $error): string
    {
        return json_encode(['event' => 'unhandled_error', 'request_id' => $requestId, 'error' => $error->getMessage()], self::JSON);
    }

    /** C2's rule for a query parameter: the default when absent, else an int in [low, high] or a 422 naming it. */
    public static function intParam(string $name, mixed $raw, int $default, int $low, int $high): int
    {
        if ($raw === null) {
            return $default;
        }
        if (!is_string($raw) || preg_match('/\A-?\d+\z/', $raw) !== 1) {
            throw ApiError::invalid(['field' => $name, 'message' => 'must be an integer']);
        }
        $value = (int) $raw;
        if ($value < $low || $value > $high) {
            throw ApiError::invalid(['field' => $name, 'message' => "must be between $low and $high"]);
        }
        return $value;
    }

    /** C2's rule for the path id: a positive integer or a 422 naming it. */
    public static function itemId(string $raw): int
    {
        if (preg_match('/\A\d+\z/', $raw) !== 1 || (int) $raw < 1) {
            throw ApiError::invalid(['field' => 'id', 'message' => 'must be a positive integer']);
        }
        return (int) $raw;
    }

    /** C2: the decoded JSON body, or a 422 for a body that is not JSON at all. */
    public static function jsonBody(string $raw): mixed
    {
        try {
            return json_decode($raw, true, 64, JSON_THROW_ON_ERROR);
        } catch (\JsonException) {
            throw ApiError::invalid(['field' => 'body', 'message' => 'malformed JSON']);
        }
    }

    /** Slim's route pattern in the contract's form: "/items/{id}" stays as it is; no route is "unmatched". */
    public static function template(?string $pattern): string
    {
        return $pattern === null || $pattern === '' ? 'unmatched' : $pattern;
    }
}
