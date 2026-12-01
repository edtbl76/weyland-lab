<?php
// C7's default store: in memory. It lives as long as the FrankenPHP worker, which is why the service runs in worker
// mode (under `php -S` every request would start from an empty store). B266.
declare(strict_types=1);

namespace Golden;

final class InMemoryItemStore implements ItemStore
{
    /** @var array<int, Item> */
    private array $items = [];
    private bool $closed = false;

    public function open(): void
    {
        $this->closed = false;
    }

    public function close(): void
    {
        $this->closed = true;
    }

    public function closed(): bool
    {
        return $this->closed;
    }

    public function create(string $name, array $tags): Item
    {
        $item = new Item(count($this->items) + 1, $name, $tags);
        $this->items[$item->id] = $item;
        return $item;
    }

    public function get(int $id): ?Item
    {
        return $this->items[$id] ?? null;
    }

    public function list(int $limit, int $offset): array
    {
        return array_values(array_slice($this->items, $offset, $limit));
    }
}
