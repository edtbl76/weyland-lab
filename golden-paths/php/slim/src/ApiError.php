<?php
// C3: an error the envelope carries as-is. B266.
declare(strict_types=1);

namespace Golden;

final class ApiError extends \RuntimeException
{
    /** @param list<array{field: string, message: string}> $fields */
    public function __construct(public readonly int $status, public readonly string $errorCode, string $message,
        public readonly array $fields = [])
    {
        parent::__construct($message);
    }

    /** @param array{field: string, message: string} ...$fields */
    public static function invalid(array ...$fields): self
    {
        return new self(422, 'validation_failed', 'the request is invalid', array_values($fields));
    }

    public static function notFound(string $message): self
    {
        return new self(404, 'not_found', $message);
    }

    public static function notReady(): self
    {
        return new self(503, 'not_ready', 'the service is starting');
    }

    public static function methodNotAllowed(): self
    {
        return new self(405, 'method_not_allowed', 'method not allowed');
    }

    public static function internal(): self
    {
        return new self(500, 'internal', 'internal error');
    }
}
