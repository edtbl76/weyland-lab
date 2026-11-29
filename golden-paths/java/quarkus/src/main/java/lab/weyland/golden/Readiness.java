package lab.weyland.golden;

import io.quarkus.runtime.ShutdownEvent;
import io.quarkus.runtime.StartupEvent;
import jakarta.enterprise.event.Observes;
import jakarta.inject.Singleton;
import lab.weyland.golden.shared.ItemStore;
import lab.weyland.golden.shared.Settings;

/**
 * C8: on StartupEvent, validate the settings (C6) and open the store, then flip /ready; /ready is 503 before that.
 * On ShutdownEvent (after quarkus.shutdown.timeout has let in-flight requests finish), stop being ready and close the
 * store.
 */
@Singleton
public class Readiness {
    private final ItemStore store;
    private final Settings settings;
    private volatile boolean ready;

    Readiness(ItemStore store, Settings settings) {
        this.store = store;
        this.settings = settings;
    }

    void onStart(@Observes StartupEvent event) {
        settings.greeting();                                     // resolve the bean now: a bad config fails startup
        start();
    }

    void onStop(@Observes ShutdownEvent event) {
        stop();
        store.close();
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
