package lab.weyland.golden;

import lab.weyland.golden.shared.ItemStore;
import org.springframework.context.SmartLifecycle;
import org.springframework.stereotype.Component;

/**
 * C8: opens the store and flips /ready. Its phase is the last (Integer.MAX_VALUE), so it starts AFTER the web server:
 * /ready answers 503 until the store is open. On shutdown it stops first (ready = false), then the server drains
 * (server.shutdown=graceful), and only then is the store closed, by its bean's destroy method (App.itemStore).
 */
@Component
public class Readiness implements SmartLifecycle {
    private final ItemStore store;
    private volatile boolean ready;

    Readiness(ItemStore store) {
        this.store = store;
    }

    @Override
    public void start() {
        store.open();
        ready = true;
    }

    @Override
    public void stop() {
        ready = false;
    }

    @Override
    public boolean isRunning() {
        return ready;
    }

    @Override
    public int getPhase() {
        return Integer.MAX_VALUE;
    }

    public boolean isReady() {
        return ready;
    }
}
