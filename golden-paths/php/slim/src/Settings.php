<?php
// C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B266.
declare(strict_types=1);

namespace Golden;

final readonly class Settings
{
    public const DEFAULT_GREETING = 'hello, weyland';
    public const EMPTY_GREETING = 'GOLDEN_GREETING must not be empty';

    private function __construct(public string $greeting)
    {
    }

    /** @param array<string, string> $env */
    public static function fromEnv(array $env): self
    {
        $greeting = $env['GOLDEN_GREETING'] ?? self::DEFAULT_GREETING;
        if (trim($greeting) === '') {
            throw new \InvalidArgumentException(self::EMPTY_GREETING);
        }
        return new self($greeting);
    }
}
