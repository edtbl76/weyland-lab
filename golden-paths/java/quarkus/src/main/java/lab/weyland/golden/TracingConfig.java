package lab.weyland.golden;

import java.util.HashMap;
import java.util.Map;
import java.util.Set;
import org.eclipse.microprofile.config.spi.ConfigSource;

/**
 * C11: quarkus-opentelemetry is on only when OTEL_EXPORTER_OTLP_ENDPOINT is set; otherwise a documented no-op (it would
 * export to localhost and log every failure). A MicroProfile config source, ordinal 275: above application.properties
 * (250), below explicit environment config (300), so QUARKUS_OTEL_* still wins.
 */
public class TracingConfig implements ConfigSource {
    private final Map<String, String> properties = properties(System.getenv());

    /** The OTel properties the environment implies. */
    static Map<String, String> properties(Map<String, String> env) {
        String endpoint = env.getOrDefault("OTEL_EXPORTER_OTLP_ENDPOINT", "");
        Map<String, String> out = new HashMap<>();
        out.put("quarkus.otel.sdk.disabled", String.valueOf(endpoint.isBlank()));
        if (!endpoint.isBlank()) {
            out.put("quarkus.otel.exporter.otlp.traces.endpoint", endpoint);
            out.put("quarkus.otel.exporter.otlp.traces.protocol", "http/protobuf");   // the OTLP/HTTP port, as elsewhere
        }
        return out;
    }

    @Override
    public Set<String> getPropertyNames() {
        return properties.keySet();
    }

    @Override
    public String getValue(String name) {
        return properties.get(name);
    }

    @Override
    public String getName() {
        return "golden-tracing";
    }

    @Override
    public int getOrdinal() {
        return 275;
    }
}
