package lab.weyland.golden.shared;

import java.util.List;
import java.util.Optional;

/**
 * The deep contract v2 ItemStore (C7), framework-neutral. The in-memory implementation is the default, so a path runs
 * with no backend; {@link Backends} composes the real ones from the environment.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public interface ItemStore extends AutoCloseable {
    /** Connect (and migrate) before the first request; /ready answers 503 until this has returned. */
    void open();

    @Override
    void close();

    Item create(String name, List<String> tags);

    Optional<Item> get(long id);

    List<Item> list(int limit, int offset);
}
