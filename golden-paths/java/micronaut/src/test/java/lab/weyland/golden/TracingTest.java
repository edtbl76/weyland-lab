package lab.weyland.golden;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.sun.net.httpserver.HttpServer;
import io.micronaut.context.ApplicationContext;
import io.micronaut.runtime.server.EmbeddedServer;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;

/**
 * C11: with OTEL_EXPORTER_OTLP_ENDPOINT set, a request exports a server span over OTLP/HTTP to a receiver here;
 * without it, tracing is off (Application.tracingArgs). The body is OTLP protobuf, whose strings are plain UTF-8.
 */
class TracingTest {

    @Test
    void withoutAnEndpointTheSdkStaysDisabled() {
        assertEquals(0, Application.tracingArgs(Map.of()).length);   // application.yml: otel.sdk.disabled=true
        assertEquals(List.of("--otel.sdk.disabled=false", "--otel.exporter.otlp.endpoint=http://x:4318"),
                List.of(Application.tracingArgs(Map.of("OTEL_EXPORTER_OTLP_ENDPOINT", "http://x:4318"))));
    }

    @Test
    void aRequestExportsAServerSpanOverOtlp() throws Exception {
        CompletableFuture<String> exported = new CompletableFuture<>();
        HttpServer receiver = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        receiver.createContext("/v1/traces", ex -> {
            exported.complete(new String(ex.getRequestBody().readAllBytes(), StandardCharsets.ISO_8859_1));
            ex.sendResponseHeaders(200, -1);
            ex.close();
        });
        receiver.start();
        String endpoint = "http://127.0.0.1:" + receiver.getAddress().getPort();
        try (EmbeddedServer server = ApplicationContext.run(EmbeddedServer.class, Map.of(
                "micronaut.server.port", -1, "otel.sdk.disabled", "false", "otel.exporter.otlp.endpoint", endpoint,
                "otel.bsp.schedule.delay", "100"))) {
            HttpResponse<String> res = HttpClient.newHttpClient().send(
                    HttpRequest.newBuilder(URI.create(server.getURL() + "/health")).build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(200, res.statusCode());
            String body = exported.get(20, TimeUnit.SECONDS);
            assertTrue(body.contains("golden-java-micronaut"), "the span carries the service name");
            assertTrue(body.contains("/health"), "a server span for the route");
        } finally {
            receiver.stop(0);
        }
    }
}
