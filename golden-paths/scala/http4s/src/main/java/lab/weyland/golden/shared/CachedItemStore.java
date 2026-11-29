// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/CachedItemStore.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import io.lettuce.core.RedisClient;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * A read-through Valkey cache in front of another store (Lettuce speaks Valkey's protocol, B263). The cached item is
 * a hash (name, tags joined by U+001F), so no JSON library is needed.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public final class CachedItemStore implements ItemStore {
    private static final String SEP = "\u001f";

    private final ItemStore inner;
    private final String url;
    private final long ttlSeconds;
    private final AtomicInteger hits = new AtomicInteger();
    private RedisClient client;
    private StatefulRedisConnection<String, String> connection;
    private RedisCommands<String, String> cache;

    public CachedItemStore(ItemStore inner, String url) {
        this(inner, url, 60);
    }

    public CachedItemStore(ItemStore inner, String url, long ttlSeconds) {
        this.inner = inner;
        this.url = url;
        this.ttlSeconds = ttlSeconds;
    }

    /** Reads served from Valkey, not the inner store. */
    public int hits() {
        return hits.get();
    }

    @Override
    public void open() {
        inner.open();
        client = RedisClient.create(url);
        connection = client.connect();                       // fails at startup, not on the first request
        cache = connection.sync();
        cache.ping();
    }

    @Override
    public void close() {
        if (connection != null) {
            connection.close();
        }
        if (client != null) {
            client.shutdown();
        }
        inner.close();
    }

    @Override
    public Item create(String name, List<String> tags) {
        return inner.create(name, tags);
    }

    @Override
    public Optional<Item> get(long id) {
        String key = "item:" + id;
        Map<String, String> cached = cache.hgetall(key);
        if (!cached.isEmpty()) {
            hits.incrementAndGet();
            String tags = cached.getOrDefault("tags", "");
            return Optional.of(new Item(id, cached.get("name"), tags.isEmpty() ? List.of() : Arrays.asList(tags.split(SEP))));
        }
        Optional<Item> found = inner.get(id);
        found.ifPresent(item -> {
            cache.hset(key, Map.of("name", item.name(), "tags", String.join(SEP, item.tags())));
            cache.expire(key, ttlSeconds);
        });
        return found;
    }

    @Override
    public List<Item> list(int limit, int offset) {
        return inner.list(limit, offset);
    }
}
