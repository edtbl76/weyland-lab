package lab.weyland.golden;

import io.micrometer.core.instrument.Counter;
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry;
import io.micronaut.http.MediaType;
import io.micronaut.http.annotation.Controller;
import io.micronaut.http.annotation.Get;
import io.micronaut.http.annotation.Produces;
import io.swagger.v3.oas.annotations.Hidden;
import java.util.Map;
import lab.weyland.golden.shared.Settings;

/** The golden-path contract endpoints; /hello's greeting is config (C6), /ready is the lifecycle's (C8). */
@Controller("/")
public class GoldenController {
    // The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
    static final String SERVICE_NAME = "golden-java-micronaut";

    private final PrometheusMeterRegistry registry;
    private final Counter helloHits;
    private final Settings settings;
    private final Readiness readiness;

    GoldenController(PrometheusMeterRegistry registry, Settings settings, Readiness readiness) {
        this.registry = registry;
        this.settings = settings;
        this.readiness = readiness;
        this.helloHits = Counter.builder("golden_hello_requests_total")
                .description("Calls to the demo /hello endpoint").register(registry);
    }

    @Get("/health")
    Map<String, String> health() {
        return Map.of("status", "ok");
    }

    @Get("/ready")
    Map<String, String> ready() {
        if (!readiness.isReady()) {
            throw new ApiError(503, "not_ready", "the service is starting");
        }
        return Map.of("status", "ready");
    }

    @Hidden
    @Get("/metrics")
    @Produces(MediaType.TEXT_PLAIN)
    String metrics() {
        return registry.scrape();
    }

    @Get("/hello")
    Map<String, String> hello() {
        helloHits.increment();
        return Map.of("service", SERVICE_NAME, "message", settings.greeting());
    }
}
