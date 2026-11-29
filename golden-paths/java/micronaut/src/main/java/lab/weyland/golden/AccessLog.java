package lab.weyland.golden;

import java.util.Collections;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;

/**
 * C4: where the JSON access-log and error lines go: stdout in a service, a captured list in a test. Production never
 * accumulates lines.
 */
public class AccessLog {                 // not final: Micronaut's @MockBean (tests) proxies it
    private final List<String> captured;

    protected AccessLog() {                  // for the proxy
        this(null);
    }

    protected AccessLog(List<String> captured) {
        this.captured = captured;
    }

    public static AccessLog stdout() {
        return new AccessLog(null);
    }

    public static AccessLog capturing() {
        return new AccessLog(new CopyOnWriteArrayList<>());
    }

    public void line(String json) {
        if (captured != null) {
            captured.add(json);
        }
        System.out.println(json);
    }

    /** The captured lines (a test's view); always empty for stdout. */
    public List<String> lines() {
        return captured != null ? captured : Collections.emptyList();
    }
}
