// GENERATED from golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/Settings.java by scripts/sync-golden-shared.sh: edit the source, not this copy.
package lab.weyland.golden.shared;

import java.util.Map;

/**
 * Deep contract v2 C6: config read and VALIDATED once, at startup, so a bad value stops the service before it serves.
 *
 * <p>SOURCE: golden-paths-shared/java/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
 */
public record Settings(String greeting) {
    public static final String DEFAULT_GREETING = "hello, weyland";

    public Settings {
        if (greeting == null || greeting.isBlank()) {
            throw new IllegalArgumentException("GOLDEN_GREETING must not be empty");
        }
    }

    /** The validated settings from {@code env}; throws with a clear message on an invalid value. */
    public static Settings fromEnv(Map<String, String> env) {
        return new Settings(env.getOrDefault("GOLDEN_GREETING", DEFAULT_GREETING));
    }

    public static Settings fromEnv() {
        return fromEnv(System.getenv());
    }
}
