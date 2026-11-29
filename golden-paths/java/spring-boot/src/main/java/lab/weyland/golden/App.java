package lab.weyland.golden;

import com.fasterxml.jackson.databind.cfg.CoercionAction;
import com.fasterxml.jackson.databind.cfg.CoercionInputShape;
import com.fasterxml.jackson.databind.type.LogicalType;
import io.micrometer.prometheusmetrics.PrometheusConfig;
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry;
import java.util.Arrays;
import java.util.Map;
import lab.weyland.golden.shared.Backends;
import lab.weyland.golden.shared.ItemStore;
import lab.weyland.golden.shared.Settings;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.autoconfigure.jackson.Jackson2ObjectMapperBuilderCustomizer;
import org.springframework.context.annotation.Bean;

/**
 * Golden path — Java / Spring Boot (B153; deep contract v2, B263). Runnable, ephemeral, extendable.
 *
 * <p>The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
 * (docs/concepts/golden-path-capabilities.md), each row in Spring's own idiom:
 * <ul>
 *   <li>C1 routing: ItemsController, GET /items?limit&amp;offset, GET /items/{id}, POST /items</li>
 *   <li>C2 validation: Bean Validation ({@code @Valid} records, {@code @Validated} query parameters); 422 per field</li>
 *   <li>C3 errors: one envelope {"error": {code, message, request_id}} from a {@code @RestControllerAdvice}</li>
 *   <li>C4 middleware: a {@code OncePerRequestFilter}: X-Request-ID + one JSON access-log line per request</li>
 *   <li>C5 metrics: http_requests_total{route,status} + http_request_duration_seconds, by route template</li>
 *   <li>C6 config: the {@link Settings} bean, validated as the context starts (empty GOLDEN_GREETING = no start)</li>
 *   <li>C7 DI: Spring beans; the {@link ItemStore} bean is in-memory unless GOLDEN_DATABASE_URL is set</li>
 *   <li>C8 lifecycle: {@link Readiness} (a SmartLifecycle after the web server) flips /ready; graceful shutdown
 *       drains, then the store closes when its bean is destroyed</li>
 *   <li>C9 tests: MockMvc, one per row; C10 OpenAPI: springdoc, native, /openapi.json</li>
 *   <li>C11 tracing: the OpenTelemetry Spring Boot starter, on only when OTEL_EXPORTER_OTLP_ENDPOINT is set</li>
 * </ul>
 * Scaffold FROM it: scripts/new-service.sh java/spring-boot &lt;name&gt;.
 */
@SpringBootApplication
public class App {
    public static void main(String[] args) {
        SpringApplication.run(App.class, withTracing(args, System.getenv()));
    }

    /**
     * C11: application.properties keeps the OTel SDK off (a documented no-op: it would otherwise export to
     * localhost:4318 and log every failure). An OTEL_EXPORTER_OTLP_ENDPOINT turns it on, as command-line arguments,
     * which outrank application.properties.
     */
    static String[] tracingArgs(Map<String, String> env) {
        String endpoint = env.getOrDefault("OTEL_EXPORTER_OTLP_ENDPOINT", "");
        return endpoint.isBlank() ? new String[0]
                : new String[] {"--otel.sdk.disabled=false", "--otel.exporter.otlp.endpoint=" + endpoint};
    }

    static String[] withTracing(String[] args, Map<String, String> env) {
        String[] tracing = tracingArgs(env);
        String[] all = Arrays.copyOf(args, args.length + tracing.length);
        System.arraycopy(tracing, 0, all, args.length, tracing.length);
        return all;
    }

    /** A Prometheus registry the /metrics endpoint scrapes (no actuator needed). */
    @Bean
    PrometheusMeterRegistry prometheusMeterRegistry() {
        return new PrometheusMeterRegistry(PrometheusConfig.DEFAULT);
    }

    /** C6: read and validated once; an invalid GOLDEN_GREETING stops the context from starting. */
    @Bean
    Settings settings() {
        return Settings.fromEnv();
    }

    /** C7: the store. Closed when the context is destroyed, which is after the web server has drained (C8). */
    @Bean(destroyMethod = "close")
    ItemStore itemStore() {
        return Backends.fromEnv();
    }

    /** C2: strict binding. Jackson coerces a JSON number into a String by default (tags: [1] would bind as "1"); a
     *  number for a text field is a 422 instead. */
    @Bean
    Jackson2ObjectMapperBuilderCustomizer strictTextBinding() {
        return builder -> builder.postConfigurer(mapper -> mapper.coercionConfigFor(LogicalType.Textual)
                .setCoercion(CoercionInputShape.Integer, CoercionAction.Fail)
                .setCoercion(CoercionInputShape.Float, CoercionAction.Fail)
                .setCoercion(CoercionInputShape.Boolean, CoercionAction.Fail));
    }

    /** C4: the access/error log: one JSON line per request on stdout. */
    @Bean
    AccessLog accessLog() {
        return AccessLog.stdout();
    }
}
