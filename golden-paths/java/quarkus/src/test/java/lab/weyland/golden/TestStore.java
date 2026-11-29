package lab.weyland.golden;

import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.inject.Alternative;
import java.util.List;
import java.util.Optional;
import lab.weyland.golden.shared.InMemoryItemStore;
import lab.weyland.golden.shared.Item;
import lab.weyland.golden.shared.ItemStore;

/**
 * C7 in tests: an alternative to the ItemStore producer, resettable between tests (the app is shared across them).
 * Enabled only by GoldenResourceTest's profile, so ApiPostgresIT gets the real producer (and Postgres).
 */
@Alternative
@ApplicationScoped
public class TestStore implements ItemStore {
    private volatile InMemoryItemStore inner = new InMemoryItemStore();

    public void reset() {
        inner = new InMemoryItemStore();
    }

    @Override
    public void open() {
        inner.open();
    }

    @Override
    public void close() {
        inner.close();
    }

    @Override
    public Item create(String name, List<String> tags) {
        return inner.create(name, tags);
    }

    @Override
    public Optional<Item> get(long id) {
        return inner.get(id);
    }

    @Override
    public List<Item> list(int limit, int offset) {
        return inner.list(limit, offset);
    }
}
