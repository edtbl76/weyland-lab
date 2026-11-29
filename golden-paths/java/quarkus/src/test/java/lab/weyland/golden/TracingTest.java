package lab.weyland.golden;

import static io.restassured.RestAssured.given;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.sun.net.httpserver.HttpServer;
import io.quarkus.test.common.QuarkusTestResourceLifecycleManager;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;

/**
 * C11: with an OTLP endpoint configured, a request exports a server span over OTLP/HTTP to a receiver started here;
 * the TracingConfig source turns tracing on from OTEL_EXPORTER_OTLP_ENDPOINT and leaves it off without one. The body
 * is OTLP protobuf, whose strings are plain UTF-8, so the service name and the span name are visible in it.
 */
@QuarkusTest
@TestProfile(TracingTest.On.class)
class TracingTest {
    static final CompletableFuture<String> EXPORTED = new CompletableFuture<>();

    public static class On implements QuarkusTestProfile {
        @Override
        public java.util.List<TestResourceEntry> testResources() {
            return java.util.List.of(new TestResourceEntry(Receiver.class));
        }
    }

    /** The OTLP/HTTP receiver, started before the application so its port can be configured. */
    public static class Receiver implements QuarkusTestResourceLifecycleManager {
        private HttpServer server;

        @Override
        public Map<String, String> start() {
            try {
                server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
            } catch (IOException e) {
                throw new IllegalStateException(e);
            }
            server.createContext("/v1/traces", ex -> {
                EXPORTED.complete(new String(ex.getRequestBody().readAllBytes(), StandardCharsets.ISO_8859_1));
                ex.sendResponseHeaders(200, -1);
                ex.close();
            });
            server.start();
            return TracingConfig.properties(Map.of("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:" + server.getAddress().getPort()));
        }

        @Override
        public void stop() {
            server.stop(0);
        }
    }

    @Test
    void withoutAnEndpointTracingIsOff() {
        assertEquals("true", TracingConfig.properties(Map.of()).get("quarkus.otel.sdk.disabled"));
    }

    @Test
    void aRequestExportsAServerSpanOverOtlp() throws Exception {
        given().get("/health").then().statusCode(200);
        String body = EXPORTED.get(20, TimeUnit.SECONDS);
        assertTrue(body.contains("golden-java-quarkus"), "the span carries the service name");
        assertTrue(body.contains("GET /health"), "a server span named for the route");
    }
}
