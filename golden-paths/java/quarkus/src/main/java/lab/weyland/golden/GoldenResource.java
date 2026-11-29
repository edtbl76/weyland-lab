package lab.weyland.golden;

import io.micrometer.core.instrument.MeterRegistry;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.core.MediaType;
import java.util.Map;
import lab.weyland.golden.shared.Settings;

/**
 * Golden path — Java / Quarkus (B153; deep contract v2, B263). Runnable, ephemeral, extendable.
 *
 * <p>The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello (/metrics is the micrometer
 * extension's, moved there in application.properties). Deep contract v2 (docs/concepts/golden-path-capabilities.md),
 * each row in Quarkus's own idiom:
 * <ul>
 *   <li>C1 routing: ItemsResource (Quarkus REST), GET /items?limit&amp;offset, GET /items/{id}, POST /items</li>
 *   <li>C2 validation: Hibernate Validator on the body record and the parameters; 422 per field</li>
 *   <li>C3 errors: one envelope from {@code @ServerExceptionMapper}s (Envelope)</li>
 *   <li>C4 middleware: {@code @ServerRequestFilter} / {@code @ServerResponseFilter}: X-Request-ID + a JSON access log</li>
 *   <li>C5 metrics: http_requests_total{route,status} + http_request_duration_seconds, by route template</li>
 *   <li>C6 config + C7 DI: CDI producers (Producers): the settings, and the store, in-memory unless GOLDEN_DATABASE_URL</li>
 *   <li>C8 lifecycle: StartupEvent / ShutdownEvent (Readiness); quarkus.shutdown.timeout drains in-flight requests</li>
 *   <li>C9 tests: {@code @QuarkusTest} + RestAssured; C10 OpenAPI: smallrye-openapi, native, /openapi.json</li>
 *   <li>C11 tracing: quarkus-opentelemetry, on only when OTEL_EXPORTER_OTLP_ENDPOINT is set (TracingConfig)</li>
 * </ul>
 * Scaffold FROM it: scripts/new-service.sh java/quarkus &lt;name&gt;.
 */
@Path("/")
public class GoldenResource {
    // The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
    static final String SERVICE_NAME = "golden-java-quarkus";

    private final MeterRegistry registry;
    private final Settings settings;
    private final Readiness readiness;

    GoldenResource(MeterRegistry registry, Settings settings, Readiness readiness) {
        this.registry = registry;
        this.settings = settings;
        this.readiness = readiness;
    }

    @GET
    @Path("health")
    @Produces(MediaType.APPLICATION_JSON)
    public Map<String, String> health() {
        return Map.of("status", "ok");
    }

    @GET
    @Path("ready")
    @Produces(MediaType.APPLICATION_JSON)
    public Map<String, String> ready() {
        if (!readiness.isReady()) {
            throw new ApiError(503, "not_ready", "the service is starting");
        }
        return Map.of("status", "ready");
    }

    @GET
    @Path("hello")
    @Produces(MediaType.APPLICATION_JSON)
    public Map<String, String> hello() {
        registry.counter("golden_hello_requests_total").increment();
        return Map.of("service", SERVICE_NAME, "message", settings.greeting());
    }
}
