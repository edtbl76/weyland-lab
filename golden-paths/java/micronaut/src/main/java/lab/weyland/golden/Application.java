package lab.weyland.golden;

import io.micronaut.runtime.Micronaut;
import io.micronaut.serde.annotation.SerdeImport;
import io.swagger.v3.oas.annotations.OpenAPIDefinition;
import io.swagger.v3.oas.annotations.info.Info;
import java.util.Arrays;
import java.util.Map;
import lab.weyland.golden.shared.Item;

/**
 * Golden path — Java / Micronaut (B153; deep contract v2, B263). Runnable, ephemeral, extendable.
 *
 * <p>The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
 * (docs/concepts/golden-path-capabilities.md), each row in Micronaut's own idiom:
 * <ul>
 *   <li>C1 routing: ItemsController, GET /items?limit&amp;offset, GET /items/{id}, POST /items</li>
 *   <li>C2 validation: micronaut-validation on {@code @Serdeable} records and parameters; 422 per field</li>
 *   <li>C3 errors: one envelope from global {@code @Error} handlers (ErrorHandlers)</li>
 *   <li>C4 middleware: a {@code @ServerFilter}: X-Request-ID + one JSON access-log line per request</li>
 *   <li>C5 metrics: http_requests_total{route,status} + http_request_duration_seconds, by route template</li>
 *   <li>C6 config + C7 DI: compile-time DI, a {@code @Factory} (Beans): the settings, and the store, in-memory unless
 *       GOLDEN_DATABASE_URL is set</li>
 *   <li>C8 lifecycle: a ServerStartupEvent listener (Readiness) flips /ready; graceful shutdown drains, then the store
 *       closes with its bean</li>
 *   <li>C9 tests: {@code @MicronautTest}; C10 OpenAPI: micronaut-openapi generates the document at compile time,
 *       served at /openapi.json</li>
 *   <li>C11 tracing: micronaut-tracing-opentelemetry-http, on only when OTEL_EXPORTER_OTLP_ENDPOINT is set</li>
 * </ul>
 * Scaffold FROM it: scripts/new-service.sh java/micronaut &lt;name&gt;.
 */
@SerdeImport(Item.class)                                    // the shared record carries no Micronaut annotation
@OpenAPIDefinition(info = @Info(title = "golden-java-micronaut", version = "2.0.0"))
public final class Application {
    private Application() {
    }

    public static void main(String[] args) {
        String[] tracing = tracingArgs(System.getenv());
        String[] all = Arrays.copyOf(args, args.length + tracing.length);
        System.arraycopy(tracing, 0, all, args.length, tracing.length);
        Micronaut.run(Application.class, all);
    }

    /** C11: application.yml keeps the OTel SDK off (a documented no-op); an OTEL_EXPORTER_OTLP_ENDPOINT turns it on,
     *  as command-line arguments, which outrank application.yml. */
    static String[] tracingArgs(Map<String, String> env) {
        String endpoint = env.getOrDefault("OTEL_EXPORTER_OTLP_ENDPOINT", "");
        return endpoint.isBlank() ? new String[0]
                : new String[] {"--otel.sdk.disabled=false", "--otel.exporter.otlp.endpoint=" + endpoint};
    }
}
