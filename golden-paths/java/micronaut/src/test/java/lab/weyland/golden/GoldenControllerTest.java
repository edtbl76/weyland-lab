package lab.weyland.golden;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.micronaut.runtime.server.EmbeddedServer;
import io.micronaut.test.annotation.MockBean;
import io.micronaut.test.extensions.junit5.annotation.MicronautTest;
import jakarta.inject.Inject;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.List;
import java.util.Map;
import java.util.stream.Stream;
import lab.weyland.golden.shared.InMemoryItemStore;
import lab.weyland.golden.shared.ItemStore;
import lab.weyland.golden.shared.Settings;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

/**
 * Golden-path self-test (Java/Micronaut): the minimal contract and deep contract v2 (C1-C10), one test per row, over
 * the JDK HTTP client against the embedded server (a 4xx is an answer here, not an exception). C11 is TracingTest.
 * The store and the access log are @MockBeans: fresh for every test.
 */
@MicronautTest
class GoldenControllerTest {
    static final HttpClient HTTP = HttpClient.newHttpClient();

    @Inject
    EmbeddedServer server;

    @Inject
    ItemStore store;

    @Inject
    Readiness readiness;

    @Inject
    AccessLog accessLog;

    @MockBean(ItemStore.class)
    ItemStore testStore() {
        return new InMemoryItemStore();
    }

    @MockBean(AccessLog.class)
    AccessLog capturingLog() {
        return AccessLog.capturing();
    }

    record Answer(int status, String body, String requestId) {
    }

    Answer call(String method, String path, String json, String requestId) throws Exception {
        HttpRequest.Builder req = HttpRequest.newBuilder(URI.create(server.getURL() + path)).header("Content-Type", "application/json")
                .method(method, json == null ? HttpRequest.BodyPublishers.noBody() : HttpRequest.BodyPublishers.ofString(json));
        if (requestId != null) {
            req.header("X-Request-ID", requestId);
        }
        HttpResponse<String> res = HTTP.send(req.build(), HttpResponse.BodyHandlers.ofString());
        return new Answer(res.statusCode(), res.body(), res.headers().firstValue("X-Request-ID").orElse(null));
    }

    Answer get(String path) throws Exception {
        return call("GET", path, null, null);
    }

    Answer post(String json) throws Exception {
        return call("POST", "/items", json, null);
    }

    // ── the minimal contract ──────────────────────────────────────────────────────────────────────────────────────
    @Test
    void health() throws Exception {
        Answer a = get("/health");
        assertEquals(200, a.status());
        assertEquals("{\"status\":\"ok\"}", a.body());
    }

    @Test
    void hello() throws Exception {
        Answer a = get("/hello");
        assertEquals(200, a.status());
        assertTrue(a.body().contains("\"message\":\"hello, weyland\"") && a.body().contains("\"service\":\"golden-java-micronaut\""), a.body());
    }

    @Test
    void metrics() throws Exception {
        get("/hello");
        Answer a = get("/metrics");
        assertEquals(200, a.status());
        assertTrue(a.body().contains("golden_hello_requests_total"));
    }

    // ── C1 routing ────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c1CreateGetAndList() throws Exception {
        Answer made = post("{\"name\":\"widget\",\"tags\":[\"a\"]}");
        assertEquals(201, made.status(), made.body());
        assertEquals("{\"id\":1,\"name\":\"widget\",\"tags\":[\"a\"]}", made.body());
        assertEquals(made.body(), get("/items/1").body());
        assertEquals("{\"items\":[" + made.body() + "],\"limit\":20,\"offset\":0}", get("/items").body());
    }

    @Test
    void c1LimitAndOffsetPageTheList() throws Exception {
        for (String n : List.of("a", "b", "c")) {
            post("{\"name\":\"" + n + "\"}");
        }
        assertEquals("{\"items\":[{\"id\":2,\"name\":\"b\",\"tags\":[]}],\"limit\":1,\"offset\":1}", get("/items?limit=1&offset=1").body());
    }

    // ── C2 validation ─────────────────────────────────────────────────────────────────────────────────────────────
    // One dynamic test per case (junit-jupiter-api's own @TestFactory: no params module needed).
    @TestFactory
    Stream<DynamicTest> c2AnInvalidBodyIs422NamingTheField() {
        return Stream.of(
                new String[] {"{\"name\":\"\"}", "name"},
                new String[] {"{\"name\":\"" + "x".repeat(65) + "\"}", "name"},
                new String[] {"{\"tags\":[]}", "name"},
                new String[] {"{\"name\":\"ok\",\"tags\":[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\"]}", "tags"},
                // Micronaut serde reports a shape mismatch without the property ("Unexpected token VALUE_STRING, expected
                // START_ARRAY", observed 2026-11-29), so this 422 can only name the body. Recorded as an idiom note.
                new String[] {"{\"name\":\"ok\",\"tags\":\"not-a-list\"}", "body"})
            .map(c -> DynamicTest.dynamicTest(c[0], () -> {
                Answer a = post(c[0]);
                assertEquals(422, a.status(), a.body());
                assertTrue(a.body().contains("\"code\":\"validation_failed\""), a.body());
                assertTrue(a.body().contains("\"field\":\"" + c[1] + "\""), a.body());
            }));
    }

    /** Micronaut serde coerces a JSON scalar into a String (no switch turns it off): a tag sent as 1 binds as "1",
     *  still a string, so the typed contract holds. Recorded as an idiom difference (Fastify's Ajv does the same). */
    @Test
    void c2ANumberTagBindsAsItsString() throws Exception {
        Answer a = post("{\"name\":\"ok\",\"tags\":[1]}");
        assertEquals(201, a.status(), a.body());
        assertTrue(a.body().endsWith("\"tags\":[\"1\"]}"), a.body());
    }

    @TestFactory
    Stream<DynamicTest> c2AnInvalidQueryIs422() {
        return Stream.of(new String[] {"limit=0", "limit"}, new String[] {"limit=101", "limit"},
                        new String[] {"offset=-1", "offset"}, new String[] {"limit=x", "limit"})
            .map(c -> DynamicTest.dynamicTest(c[0], () -> {
                Answer a = get("/items?" + c[0]);
                assertEquals(422, a.status(), a.body());
                assertTrue(a.body().contains("\"field\":\"" + c[1] + "\""), a.body());
            }));
    }

    @Test
    void c2ANonIntegerIdIs422() throws Exception {
        Answer a = get("/items/abc");
        assertEquals(422, a.status(), a.body());
        assertTrue(a.body().contains("\"field\":\"id\""), a.body());
    }

    @Test
    void c2MalformedJsonIs422() throws Exception {
        Answer a = post("{\"name\":");
        assertEquals(422, a.status(), a.body());
        assertTrue(a.body().contains("\"code\":\"validation_failed\""), a.body());
    }

    // ── C3 structured errors ──────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c3AnUnknownIdIsA404EnvelopeCarryingTheRequestId() throws Exception {
        Answer a = call("GET", "/items/999", null, "rid-404");
        assertEquals(404, a.status());
        assertEquals("{\"error\":{\"code\":\"not_found\",\"message\":\"item 999 not found\",\"request_id\":\"rid-404\"}}", a.body());
    }

    @Test
    void c3AnUnknownRouteIsA404Envelope() throws Exception {
        Answer a = call("GET", "/nope", null, "rid-nope");
        assertEquals(404, a.status());
        assertTrue(a.body().contains("\"code\":\"not_found\"") && a.body().contains("\"request_id\":\"rid-nope\""), a.body());
    }

    @Test
    void c3AnUnhandledExceptionIsA500EnvelopeThatHidesTheDetail() throws Exception {
        Answer a = get("/boom");
        assertEquals(500, a.status());
        assertTrue(a.body().contains("\"code\":\"internal\"") && a.body().contains("\"message\":\"internal error\""), a.body());
        assertTrue(!a.body().contains("secret detail"), a.body());
        assertTrue(String.join("\n", accessLog.lines()).contains("secret detail"), "the detail goes to the log");
    }

    // ── C4 middleware ─────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c4RequestIdIsEchoedWhenSent() throws Exception {
        assertEquals("abc-123", call("GET", "/health", null, "abc-123").requestId());
    }

    @Test
    void c4RequestIdIsGeneratedWhenAbsent() throws Exception {
        assertTrue(get("/health").requestId().matches("[0-9a-f]{32}"));
    }

    @Test
    void c4OneJsonAccessLogLinePerRequest() throws Exception {
        call("GET", "/items/42", null, "log-rid");
        List<String> lines = accessLog.lines().stream().filter(l -> l.contains("\"path\":\"/items/42\"")).toList();
        assertEquals(1, lines.size(), lines.toString());
        assertTrue(lines.get(0).matches(
                "\\{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":[0-9.]+}"),
                lines.get(0));
    }

    // ── C5 metrics ────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c5PerRouteCounterAndLatencyHistogramByRouteTemplate() throws Exception {
        get("/items/12345");
        String text = get("/metrics").body();
        assertTrue(text.matches("(?s).*http_requests_total\\{[^}]*route=\"/items/\\{id}\"[^}]*status=\"404\"[^}]*} [1-9].*"), text);
        assertTrue(text.contains("http_request_duration_seconds_bucket{"), "a latency histogram");
        assertTrue(!text.contains("route=\"/items/12345\""), "the template, never the raw path");
    }

    // ── C6 config ─────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c6AnEmptyGreetingFailsStartupWithAClearMessage() {
        IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> Settings.fromEnv(Map.of("GOLDEN_GREETING", " ")));
        assertEquals("GOLDEN_GREETING must not be empty", e.getMessage());
    }

    // ── C7 DI ─────────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c7TheInjectedStoreServesTheRoutes() throws Exception {
        store.create("pre-seeded", List.of("di"));
        assertTrue(get("/items/1").body().contains("\"name\":\"pre-seeded\""));
    }

    // ── C8 lifecycle ──────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c8ReadyIs503UntilTheStoreIsOpenThen200() throws Exception {
        assertEquals(200, get("/ready").status());
        readiness.stop();
        try {
            Answer a = get("/ready");
            assertEquals(503, a.status());
            assertTrue(a.body().contains("\"code\":\"not_ready\""), a.body());
        } finally {
            readiness.start();
        }
    }

    // ── C10 OpenAPI ───────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c10OpenApiDescribesTheItemsApiNatively() throws Exception {
        Answer a = get("/openapi.json");
        assertEquals(200, a.status());
        assertTrue(a.body().matches("(?s)\\{\\s*\"openapi\"\\s*:\\s*\"3\\..*"), a.body().substring(0, Math.min(200, a.body().length())));
        assertTrue(a.body().contains("\"/items\"") && a.body().contains("\"/items/{id}\""), "the items paths");
        assertTrue(a.body().matches("(?s).*\"schemas\"\\s*:\\s*\\{.*\"[A-Za-z.]*ItemIn\".*"), "the body schema");
    }
}
