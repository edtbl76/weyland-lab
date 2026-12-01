<?php
// A read-through Valkey cache in front of another store (predis speaks Valkey's protocol). B266.
declare(strict_types=1);

namespace Golden\Backends;

use Golden\Item;
use Golden\ItemStore;
use Predis\Client;

final class CachedItemStore implements ItemStore
{
    public int $hits = 0;
    private ?Client $valkey = null;

    public function __construct(private readonly ItemStore $inner, private readonly string $url, private readonly int $ttl = 60)
    {
    }

    public function open(): void
    {
        $this->inner->open();
        $this->valkey = new Client($this->url);
        $this->valkey->ping(); // fail at startup, not on the first request
    }

    public function close(): void
    {
        $this->valkey?->disconnect();
        $this->valkey = null;
        $this->inner->close();
    }

    public function create(string $name, array $tags): Item
    {
        return $this->inner->create($name, $tags);
    }

    public function list(int $limit, int $offset): array
    {
        return $this->inner->list($limit, $offset);
    }

    public function get(int $id): ?Item
    {
        $valkey = $this->valkey ?? throw new \RuntimeException('valkey: not open');
        $key = "item:$id";
        $cached = $valkey->get($key);
        if ($cached !== null) {
            $this->hits++;
            $data = json_decode($cached, true, 8, JSON_THROW_ON_ERROR);
            return new Item($data['id'], $data['name'], $data['tags']);
        }
        $found = $this->inner->get($id);
        if ($found !== null) {
            $valkey->set($key, json_encode($found, JSON_THROW_ON_ERROR), 'EX', $this->ttl);
        }
        return $found;
    }
}
