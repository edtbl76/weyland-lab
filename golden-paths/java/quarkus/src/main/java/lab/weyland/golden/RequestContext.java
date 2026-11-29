package lab.weyland.golden;

import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import jakarta.ws.rs.container.ContainerRequestContext;
import jakarta.ws.rs.container.ContainerResponseContext;
import java.lang.reflect.Method;
import java.time.Duration;
import java.util.UUID;
import lab.weyland.golden.shared.Json;
import org.jboss.resteasy.reactive.server.ServerRequestFilter;
import org.jboss.resteasy.reactive.server.ServerResponseFilter;
import org.jboss.resteasy.reactive.server.SimpleResourceInfo;

/**
 * C4 + C5 as Quarkus REST filters: X-Request-ID (echoed or generated; pre-matching, so an unknown route has one too),
 * one JSON access-log line per request, and the per-route metrics by route template (the class and method @Path).
 */
public class RequestContext {
    static final String REQUEST_ID = RequestContext.class.getName() + ".requestId";
    static final String STARTED = RequestContext.class.getName() + ".started";

    private final MeterRegistry registry;
    private final AccessLog log;

    RequestContext(MeterRegistry registry, AccessLog log) {
        this.registry = registry;
        this.log = log;
    }

    @ServerRequestFilter(preMatching = true)
    public void begin(ContainerRequestContext req) {
        String header = req.getHeaderString("X-Request-ID");
        req.setProperty(REQUEST_ID, header == null || header.isBlank() ? UUID.randomUUID().toString().replace("-", "") : header);
        req.setProperty(STARTED, System.nanoTime());
    }

    @ServerResponseFilter
    public void end(ContainerRequestContext req, ContainerResponseContext res, SimpleResourceInfo info) {
        Object rid = req.getProperty(REQUEST_ID);
        res.getHeaders().putSingle("X-Request-ID", rid);
        Object started = req.getProperty(STARTED);
        long nanos = started instanceof Long s ? System.nanoTime() - s : 0;
        String route = template(info);
        Counter.builder("http.requests").description("HTTP requests by route template and status")
                .tag("route", route).tag("status", String.valueOf(res.getStatus())).register(registry).increment();
        Timer.builder("http.request.duration").description("HTTP request latency by route template")
                .tag("route", route).publishPercentileHistogram().register(registry).record(Duration.ofNanos(nanos));
        log.line("{\"method\":" + Json.string(req.getMethod()) + ",\"path\":" + Json.string("/" + req.getUriInfo().getPath().replaceFirst("^/", ""))
                + ",\"status\":" + res.getStatus() + ",\"request_id\":" + Json.string(String.valueOf(rid))
                + ",\"duration_ms\":" + Math.round(nanos / 1e3) / 1e3 + "}");
    }

    /** "/items/{id}" from the matched resource's class and method @Path; "unmatched" when no resource matched. */
    static String template(SimpleResourceInfo info) {
        if (info == null || info.getResourceClass() == null) {
            return "unmatched";
        }
        String cls = path(info.getResourceClass().getAnnotation(jakarta.ws.rs.Path.class));
        String method = "";
        try {
            Method m = info.getResourceClass().getMethod(info.getMethodName(), info.parameterTypes());
            method = path(m.getAnnotation(jakarta.ws.rs.Path.class));
        } catch (NoSuchMethodException e) {
            return "unmatched";
        }
        String joined = ("/" + cls + "/" + method).replaceAll("/+", "/");
        return joined.length() > 1 && joined.endsWith("/") ? joined.substring(0, joined.length() - 1) : joined;
    }

    private static String path(jakarta.ws.rs.Path p) {
        return p == null ? "" : p.value();
    }
}
