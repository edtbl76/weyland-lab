<?php
// C7's item: the id the store assigned, a name, its tags. B266.
declare(strict_types=1);

namespace Golden;

final readonly class Item implements \JsonSerializable
{
    /** @param list<string> $tags */
    public function __construct(public int $id, public string $name, public array $tags)
    {
    }

    /** @return array{id: int, name: string, tags: list<string>} */
    public function jsonSerialize(): array
    {
        return ['id' => $this->id, 'name' => $this->name, 'tags' => $this->tags];
    }
}
