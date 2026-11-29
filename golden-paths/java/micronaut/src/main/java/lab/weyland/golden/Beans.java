package lab.weyland.golden;

import io.micronaut.context.annotation.Bean;
import io.micronaut.context.annotation.Factory;
import jakarta.inject.Singleton;
import lab.weyland.golden.shared.Backends;
import lab.weyland.golden.shared.ItemStore;
import lab.weyland.golden.shared.Settings;

/** C6 + C7: Micronaut's compile-time DI, as a factory of the settings, the store and the access log. */
@Factory
public class Beans {

    /** C6: validated once; Readiness depends on it, so an invalid GOLDEN_GREETING stops the service at startup. */
    @Singleton
    Settings settings() {
        return Settings.fromEnv();
    }

    /** C7: in-memory unless GOLDEN_DATABASE_URL is set. Closed with the context, after the graceful drain (C8). */
    @Singleton
    @Bean(preDestroy = "close")
    ItemStore itemStore() {
        return Backends.fromEnv();
    }

    /** C4: one JSON line per request on stdout. */
    @Singleton
    AccessLog accessLog() {
        return AccessLog.stdout();
    }
}
