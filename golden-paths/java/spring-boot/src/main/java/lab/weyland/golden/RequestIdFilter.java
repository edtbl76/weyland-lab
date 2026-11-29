package lab.weyland.golden;

import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Timer;
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import java.io.IOException;
import java.time.Duration;
import java.util.UUID;
import lab.weyland.golden.shared.Json;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;
import org.springframework.web.servlet.HandlerMapping;

/**
 * C4 + C5 as a servlet filter (Spring's idiom), first in the chain: X-Request-ID (echoed or generated, on every
 * response and in the log line), one JSON access-log line per request, and the per-route metrics, by route template.
 */
@Component
@Order(Ordered.HIGHEST_PRECEDENCE)
public class RequestIdFilter extends OncePerRequestFilter {
    static final String REQUEST_ID = RequestIdFilter.class.getName() + ".requestId";

    private final PrometheusMeterRegistry registry;
    private final AccessLog log;

    RequestIdFilter(PrometheusMeterRegistry registry, AccessLog log) {
        this.registry = registry;
        this.log = log;
    }

    @Override
    protected void doFilterInternal(HttpServletRequest req, HttpServletResponse res, FilterChain chain)
            throws ServletException, IOException {
        String header = req.getHeader("X-Request-ID");
        String rid = header == null || header.isBlank() ? UUID.randomUUID().toString().replace("-", "") : header;
        req.setAttribute(REQUEST_ID, rid);
        res.setHeader("X-Request-ID", rid);
        long started = System.nanoTime();
        try {
            chain.doFilter(req, res);
        } finally {
            long nanos = System.nanoTime() - started;
            Object pattern = req.getAttribute(HandlerMapping.BEST_MATCHING_PATTERN_ATTRIBUTE);
            String route = pattern == null ? "unmatched" : pattern.toString();
            Counter.builder("http.requests").description("HTTP requests by route template and status")
                    .tag("route", route).tag("status", String.valueOf(res.getStatus())).register(registry).increment();
            Timer.builder("http.request.duration").description("HTTP request latency by route template")
                    .tag("route", route).publishPercentileHistogram().register(registry).record(Duration.ofNanos(nanos));
            log.line("{\"method\":" + Json.string(req.getMethod()) + ",\"path\":" + Json.string(req.getRequestURI())
                    + ",\"status\":" + res.getStatus() + ",\"request_id\":" + Json.string(rid)
                    + ",\"duration_ms\":" + Math.round(nanos / 1e3) / 1e3 + "}");
        }
    }
}
