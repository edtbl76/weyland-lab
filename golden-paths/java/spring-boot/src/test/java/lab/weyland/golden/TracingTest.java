package lab.weyland.golden;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.sun.net.httpserver.HttpServer;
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
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.boot.web.servlet.context.ServletWebServerApplicationContext;

/**
 * C11: with OTEL_EXPORTER_OTLP_ENDPOINT set, a request exports a server span over OTLP/HTTP (to a receiver here);
 * without it, tracing is off (App.tracingArgs). The span body is OTLP protobuf, whose strings are plain UTF-8, so
 * the service name and the span name are visible in it.
 */
class TracingTest {

    @Test
    void withoutAnEndpointTheSdkStaysDisabled() {
        assertEquals(0, App.tracingArgs(Map.of()).length);              // application.properties: otel.sdk.disabled=true
        assertEquals(List.of("--otel.sdk.disabled=false", "--otel.exporter.otlp.endpoint=http://x:4318"),
                List.of(App.tracingArgs(Map.of("OTEL_EXPORTER_OTLP_ENDPOINT", "http://x:4318"))));
        assertEquals(List.of("--a", "--otel.sdk.disabled=false", "--otel.exporter.otlp.endpoint=http://x:4318"),
                List.of(App.withTracing(new String[] {"--a"}, Map.of("OTEL_EXPORTER_OTLP_ENDPOINT", "http://x:4318"))));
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
        String[] args = App.withTracing(new String[] {"--server.port=0", "--otel.bsp.schedule.delay=100"},
                Map.of("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:" + receiver.getAddress().getPort()));
        var ctx = (ServletWebServerApplicationContext) new SpringApplicationBuilder(App.class).run(args);
        try {
            int port = ctx.getWebServer().getPort();
            HttpResponse<String> res = HttpClient.newHttpClient().send(
                    HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + "/health")).build(), HttpResponse.BodyHandlers.ofString());
            assertEquals(200, res.statusCode());
            String body = exported.get(20, TimeUnit.SECONDS);
            assertNotNull(body);
            assertTrue(body.contains("golden-java-spring-boot"), "the span carries the service name");
            assertTrue(body.contains("GET /health"), "a server span named for the route");
        } finally {
            ctx.close();
            receiver.stop(0);
        }
    }
}
