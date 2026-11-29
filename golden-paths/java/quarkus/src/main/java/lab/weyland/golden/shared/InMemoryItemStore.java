// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/InMemoryItemStore.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.util.List;
import java.util.Optional;
import java.util.concurrent.ConcurrentSkipListMap;
import java.util.concurrent.atomic.AtomicLong;

/**
 * The default store: no backend, so the template runs anywhere.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public final class InMemoryItemStore implements ItemStore {
    private final ConcurrentSkipListMap<Long, Item> items = new ConcurrentSkipListMap<>();
    private final AtomicLong ids = new AtomicLong();
    private volatile boolean closed;

    @Override
    public void open() {
        closed = false;
    }

    @Override
    public void close() {
        closed = true;
    }

    public boolean isClosed() {
        return closed;
    }

    @Override
    public Item create(String name, List<String> tags) {
        Item item = new Item(ids.incrementAndGet(), name, tags);
        items.put(item.id(), item);
        return item;
    }

    @Override
    public Optional<Item> get(long id) {
        return Optional.ofNullable(items.get(id));
    }

    @Override
    public List<Item> list(int limit, int offset) {
        return items.values().stream().skip(offset).limit(limit).toList();
    }
}
