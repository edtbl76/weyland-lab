package lab.weyland.golden;

import io.micronaut.runtime.event.annotation.EventListener;
import io.micronaut.runtime.server.event.ServerStartupEvent;
import jakarta.inject.Singleton;
import lab.weyland.golden.shared.ItemStore;
import lab.weyland.golden.shared.Settings;

/**
 * C8: when the server has started (ServerStartupEvent), open the store and flip /ready; /ready is 503 before that.
 * On shutdown, graceful shutdown lets in-flight requests finish, then the store's bean is destroyed (Beans).
 */
@Singleton
public class Readiness {
    private final ItemStore store;
    private volatile boolean ready;

    Readiness(ItemStore store, Settings settings) {          // Settings: resolved (validated) with this bean
        this.store = store;
    }

    @EventListener
    void onStartup(ServerStartupEvent event) {
        start();
    }

    public void start() {
        store.open();
        ready = true;
    }

    public void stop() {
        ready = false;
    }

    public boolean isReady() {
        return ready;
    }
}
