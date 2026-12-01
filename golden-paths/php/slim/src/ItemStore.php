<?php
// C7: the store the routes depend on, injected (PHP-DI), never constructed by a route. B266.
declare(strict_types=1);

namespace Golden;

interface ItemStore
{
    public function open(): void;

    public function close(): void;

    /** @param list<string> $tags */
    public function create(string $name, array $tags): Item;

    public function get(int $id): ?Item;

    /** @return list<Item> */
    public function list(int $limit, int $offset): array;
}
