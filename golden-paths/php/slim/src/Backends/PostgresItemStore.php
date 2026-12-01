<?php
// The ItemStore on Postgres (PDO pgsql). One connection: a template, not a pool tuning guide. B266.
declare(strict_types=1);

namespace Golden\Backends;

use Golden\Item;
use Golden\ItemStore;

final class PostgresItemStore implements ItemStore
{
    private const ITEMS_TABLE = <<<'SQL'
        CREATE TABLE IF NOT EXISTS items (
            id   BIGSERIAL PRIMARY KEY,
            name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
            tags TEXT[] NOT NULL DEFAULT '{}'
        )
        SQL;

    private ?\PDO $pdo = null;

    public function __construct(private readonly string $url)
    {
    }

    /** A postgresql:// URL as PDO's DSN, user and password. @return array{0: string, 1: ?string, 2: ?string} */
    public static function dsn(string $url): array
    {
        $u = parse_url($url);
        if ($u === false || !isset($u['host'])) {
            throw new \InvalidArgumentException('GOLDEN_DATABASE_URL is not a postgresql:// URL');
        }
        $dsn = sprintf('pgsql:host=%s;port=%d;dbname=%s', $u['host'], $u['port'] ?? 5432, ltrim($u['path'] ?? '', '/'));
        return [$dsn, isset($u['user']) ? urldecode($u['user']) : null, isset($u['pass']) ? urldecode($u['pass']) : null];
    }

    public function open(): void
    {
        [$dsn, $user, $password] = self::dsn($this->url);
        $this->pdo = new \PDO($dsn, $user, $password, [\PDO::ATTR_ERRMODE => \PDO::ERRMODE_EXCEPTION]);
        $this->pdo->exec('SET client_min_messages TO warning'); // no "already exists, skipping" notice on every open
        self::migrate($this->pdo);
    }

    /**
     * Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue
     * behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
     */
    public static function migrate(\PDO $pdo): void
    {
        $pdo->beginTransaction();
        try {
            $pdo->prepare('SELECT pg_advisory_xact_lock(?)')->execute([Backends::MIGRATION_LOCK]);
            $pdo->exec(self::ITEMS_TABLE);
            $pdo->commit();
        } catch (\Throwable $e) {
            $pdo->rollBack();
            throw $e;
        }
    }

    public function close(): void
    {
        $this->pdo = null;
    }

    public function create(string $name, array $tags): Item
    {
        $row = $this->one('INSERT INTO items (name, tags) VALUES (?, ARRAY(SELECT jsonb_array_elements_text(CAST(? AS jsonb))))'
            . ' RETURNING id, name, array_to_json(tags) AS tags', [$name, json_encode(array_values($tags), JSON_THROW_ON_ERROR)]);
        return self::item($row ?? throw new \RuntimeException('postgres: INSERT returned no row'));
    }

    public function get(int $id): ?Item
    {
        $row = $this->one('SELECT id, name, array_to_json(tags) AS tags FROM items WHERE id = ?', [$id]);
        return $row === null ? null : self::item($row);
    }

    public function list(int $limit, int $offset): array
    {
        $statement = $this->pdo()->prepare('SELECT id, name, array_to_json(tags) AS tags FROM items ORDER BY id LIMIT ? OFFSET ?');
        $statement->execute([$limit, $offset]);
        return array_map(self::item(...), $statement->fetchAll(\PDO::FETCH_ASSOC));
    }

    /** @param list<mixed> $params @return array<string, mixed>|null */
    private function one(string $sql, array $params): ?array
    {
        $statement = $this->pdo()->prepare($sql);
        $statement->execute($params);
        $row = $statement->fetch(\PDO::FETCH_ASSOC);
        return $row === false ? null : $row;
    }

    private function pdo(): \PDO
    {
        return $this->pdo ?? throw new \RuntimeException('postgres: not open');
    }

    /** @param array<string, mixed> $row */
    private static function item(array $row): Item
    {
        return new Item((int) $row['id'], (string) $row['name'], json_decode((string) $row['tags'], true, 8, JSON_THROW_ON_ERROR));
    }
}
