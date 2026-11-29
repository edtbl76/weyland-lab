package lab.weyland.golden;

import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Timer;
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry;
import io.micronaut.http.HttpAttributes;
import io.micronaut.http.HttpRequest;
import io.micronaut.http.MutableHttpResponse;
import io.micronaut.http.annotation.RequestFilter;
import io.micronaut.http.annotation.ResponseFilter;
import io.micronaut.http.annotation.ServerFilter;
import java.time.Duration;
import java.util.UUID;
import lab.weyland.golden.shared.Json;

/**
 * C4 + C5 as a Micronaut {@code @ServerFilter} on every path: X-Request-ID (echoed or generated, on every response
 * and in the log line), one JSON access-log line per request, and the per-route metrics by route template.
 */
@ServerFilter(ServerFilter.MATCH_ALL_PATTERN)
public class RequestIdFilter {
    static final String REQUEST_ID = RequestIdFilter.class.getName() + ".requestId";
    static final String STARTED = RequestIdFilter.class.getName() + ".started";

    private final PrometheusMeterRegistry registry;
    private final AccessLog log;

    RequestIdFilter(PrometheusMeterRegistry registry, AccessLog log) {
        this.registry = registry;
        this.log = log;
    }

    static String requestId(HttpRequest<?> req) {
        return req.getAttribute(REQUEST_ID, String.class).orElse("");
    }

    @RequestFilter
    void begin(HttpRequest<?> req) {
        String header = req.getHeaders().get("X-Request-ID");
        req.setAttribute(REQUEST_ID, header == null || header.isBlank() ? UUID.randomUUID().toString().replace("-", "") : header);
        req.setAttribute(STARTED, System.nanoTime());
    }

    @ResponseFilter
    void end(HttpRequest<?> req, MutableHttpResponse<?> res) {
        String rid = requestId(req);
        res.header("X-Request-ID", rid);
        long nanos = req.getAttribute(STARTED, Long.class).map(s -> System.nanoTime() - s).orElse(0L);
        @SuppressWarnings("deprecation")                     // the route template Micronaut matched, e.g. /items/{id}
        String route = req.getAttribute(HttpAttributes.URI_TEMPLATE, String.class).orElse("unmatched");
        Counter.builder("http.requests").description("HTTP requests by route template and status")
                .tag("route", route).tag("status", String.valueOf(res.code())).register(registry).increment();
        Timer.builder("http.request.duration").description("HTTP request latency by route template")
                .tag("route", route).publishPercentileHistogram().register(registry).record(Duration.ofNanos(nanos));
        log.line("{\"method\":" + Json.string(req.getMethodName()) + ",\"path\":" + Json.string(req.getPath())
                + ",\"status\":" + res.code() + ",\"request_id\":" + Json.string(rid)
                + ",\"duration_ms\":" + Math.round(nanos / 1e3) / 1e3 + "}");
    }
}
