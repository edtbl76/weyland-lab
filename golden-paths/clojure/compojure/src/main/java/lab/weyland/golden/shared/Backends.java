// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/Backends.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.util.Map;

/**
 * The composed store the environment asks for (B263; per ECOSYSTEM, not per framework: every JVM path uses these):
 *
 * <pre>
 *   GOLDEN_DATABASE_URL     Postgres  -> PostgresItemStore (the source of truth; migrates its table on open)
 *   GOLDEN_VALKEY_URL       Valkey    -> CachedItemStore   (read-through cache for get)
 *   GOLDEN_KAFKA_BOOTSTRAP  Redpanda  -> EventingItemStore (publishes item.created to GOLDEN_KAFKA_TOPIC)
 * </pre>
 *
 * With no GOLDEN_DATABASE_URL it is the in-memory store, and no client class is loaded: the clients (pgjdbc, Lettuce,
 * kafka-clients, AWS SDK v2; owner-approved 2026-11-28) are {@code provided} dependencies, so a service that sets a
 * backend moves its client into the runtime scope. Proven only against real backends (the integration-jvm step).
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh); a guard fails
 * CI if a copy drifts. Edit the source, never a copy.
 */
public final class Backends {
    private Backends() {
    }

    public static ItemStore fromEnv(Map<String, String> env) {
        String db = env.get("GOLDEN_DATABASE_URL");
        if (db == null || db.isBlank()) {
            return new InMemoryItemStore();
        }
        ItemStore store = new PostgresItemStore(db);
        if (present(env, "GOLDEN_VALKEY_URL")) {
            store = new CachedItemStore(store, env.get("GOLDEN_VALKEY_URL"));
        }
        if (present(env, "GOLDEN_KAFKA_BOOTSTRAP")) {
            store = new EventingItemStore(store, env.get("GOLDEN_KAFKA_BOOTSTRAP"),
                    env.getOrDefault("GOLDEN_KAFKA_TOPIC", "items"));
        }
        return store;
    }

    public static ItemStore fromEnv() {
        return fromEnv(System.getenv());
    }

    private static boolean present(Map<String, String> env, String key) {
        String v = env.get(key);
        return v != null && !v.isBlank();
    }
}
