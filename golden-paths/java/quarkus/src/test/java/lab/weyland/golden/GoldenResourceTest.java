package lab.weyland.golden;

import static io.restassured.RestAssured.given;
import static org.hamcrest.Matchers.containsString;
import static org.hamcrest.Matchers.equalTo;
import static org.hamcrest.Matchers.hasItem;
import static org.hamcrest.Matchers.matchesPattern;
import static org.hamcrest.Matchers.not;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.TestProfile;
import io.restassured.http.ContentType;
import jakarta.inject.Inject;
import java.util.List;
import java.util.Map;
import lab.weyland.golden.shared.Settings;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

/**
 * Golden-path self-test (Java/Quarkus): the minimal contract and deep contract v2 (C1-C10), one test per row, over
 * RestAssured against the running test application. C11 is TracingTest. The store is TestStore (a resettable
 * alternative, C7, enabled by this test's profile); the access log is captured (TestRoutes.Logs).
 */
@QuarkusTest
@TestProfile(GoldenResourceTest.WithTestStore.class)
class GoldenResourceTest {

    /** Enables the resettable TestStore in place of the ItemStore producer. */
    public static class WithTestStore implements QuarkusTestProfile {
        @Override
        public java.util.Set<Class<?>> getEnabledAlternatives() {
            return java.util.Set.of(TestStore.class);
        }
    }

    @Inject
    TestStore store;

    @Inject
    Readiness readiness;

    @Inject
    AccessLog accessLog;

    @BeforeEach
    void reset() {
        store.reset();
        accessLog.lines().clear();
    }

    private static void create(String json) {
        given().contentType(ContentType.JSON).body(json).post("/items").then().statusCode(201);
    }

    // ── the minimal contract ──────────────────────────────────────────────────────────────────────────────────────
    @Test
    void health() {
        given().get("/health").then().statusCode(200).body("status", equalTo("ok"));
    }

    @Test
    void hello() {
        given().get("/hello").then().statusCode(200)
                .body("message", equalTo("hello, weyland")).body("service", equalTo("golden-java-quarkus"));
    }

    @Test
    void metrics() {
        given().get("/hello");
        given().get("/metrics").then().statusCode(200).body(containsString("golden_hello_requests_total"));
    }

    // ── C1 routing ────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c1CreateGetAndList() {
        given().contentType(ContentType.JSON).body("{\"name\":\"widget\",\"tags\":[\"a\"]}").post("/items")
                .then().statusCode(201).body("id", equalTo(1)).body("name", equalTo("widget")).body("tags[0]", equalTo("a"));
        given().get("/items/1").then().statusCode(200).body("name", equalTo("widget"));
        given().get("/items").then().statusCode(200).body("items[0].id", equalTo(1))
                .body("limit", equalTo(20)).body("offset", equalTo(0));
    }

    @Test
    void c1LimitAndOffsetPageTheList() {
        for (String n : List.of("a", "b", "c")) {
            create("{\"name\":\"" + n + "\"}");
        }
        given().get("/items?limit=1&offset=1").then().body("items.size()", equalTo(1))
                .body("items[0].name", equalTo("b")).body("limit", equalTo(1)).body("offset", equalTo(1));
    }

    // ── C2 validation ─────────────────────────────────────────────────────────────────────────────────────────────
    @ParameterizedTest
    @CsvSource(delimiter = '|', value = {
        "{\"name\":\"\"}|name",
        "{\"name\":\"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\"}|name",
        "{\"tags\":[]}|name",
        "{\"name\":\"ok\",\"tags\":[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\"]}|tags",
        "{\"name\":\"ok\",\"tags\":[1]}|tags",
        "{\"name\":\"ok\",\"tags\":\"not-a-list\"}|tags"})
    void c2AnInvalidBodyIs422NamingTheField(String body, String field) {
        given().contentType(ContentType.JSON).body(body).post("/items").then().statusCode(422)
                .body("error.code", equalTo("validation_failed")).body("error.fields.field", hasItem(field));
    }

    @ParameterizedTest
    @CsvSource({"limit=0,limit", "limit=101,limit", "offset=-1,offset", "limit=x,limit"})
    void c2AnInvalidQueryIs422(String query, String field) {
        given().get("/items?" + query).then().statusCode(422).body("error.fields.field", hasItem(field));
    }

    @Test
    void c2ANonIntegerIdIs422() {
        given().get("/items/abc").then().statusCode(422).body("error.fields[0].field", equalTo("id"));
    }

    @Test
    void c2MalformedJsonIs422() {
        given().contentType(ContentType.JSON).body("{\"name\":").post("/items").then().statusCode(422)
                .body("error.code", equalTo("validation_failed"));
    }

    // ── C3 structured errors ──────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c3AnUnknownIdIsA404EnvelopeCarryingTheRequestId() {
        given().header("X-Request-ID", "rid-404").get("/items/999").then().statusCode(404)
                .body("error.code", equalTo("not_found")).body("error.message", equalTo("item 999 not found"))
                .body("error.request_id", equalTo("rid-404"));
    }

    @Test
    void c3AnUnknownRouteIsA404Envelope() {
        given().get("/nope").then().statusCode(404).body("error.code", equalTo("not_found"));
    }

    @Test
    void c3AnUnhandledExceptionIsA500EnvelopeThatHidesTheDetail() {
        given().get("/boom").then().statusCode(500).body("error.code", equalTo("internal"))
                .body("error.message", equalTo("internal error")).body(not(containsString("secret detail")));
        assertTrue(String.join("\n", accessLog.lines()).contains("secret detail"), "the detail goes to the log");
    }

    // ── C4 middleware ─────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c4RequestIdIsEchoedWhenSent() {
        given().header("X-Request-ID", "abc-123").get("/health").then().header("X-Request-ID", "abc-123");
    }

    @Test
    void c4RequestIdIsGeneratedWhenAbsent() {
        given().get("/health").then().header("X-Request-ID", matchesPattern("[0-9a-f]{32}"));
    }

    @Test
    void c4RequestIdIsOnAnUnmatchedRouteToo() {
        given().header("X-Request-ID", "rid-nope").get("/nope").then().statusCode(404)
                .header("X-Request-ID", "rid-nope").body("error.request_id", equalTo("rid-nope"));
    }

    @Test
    void c4OneJsonAccessLogLinePerRequest() {
        given().header("X-Request-ID", "log-rid").get("/items/42");
        List<String> lines = accessLog.lines().stream().filter(l -> l.contains("\"path\":\"/items/42\"")).toList();
        assertEquals(1, lines.size(), lines.toString());
        assertTrue(lines.get(0).matches(
                "\\{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":[0-9.]+}"),
                lines.get(0));
    }

    // ── C5 metrics ────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c5PerRouteCounterAndLatencyHistogramByRouteTemplate() {
        given().get("/items/12345");
        String text = given().get("/metrics").asString();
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
    void c7TheInjectedStoreServesTheRoutes() {
        store.create("pre-seeded", List.of("di"));
        given().get("/items/1").then().body("name", equalTo("pre-seeded"));
    }

    // ── C8 lifecycle ──────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c8ReadyIs503UntilTheStoreIsOpenThen200() {
        given().get("/ready").then().statusCode(200).body("status", equalTo("ready"));
        readiness.stop();
        try {
            given().get("/ready").then().statusCode(503).body("error.code", equalTo("not_ready"));
        } finally {
            readiness.start();
        }
    }

    // ── C10 OpenAPI ───────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c10OpenApiDescribesTheItemsApiNatively() {
        given().get("/openapi.json").then().statusCode(200).contentType(containsString("json"))
                .body("openapi", matchesPattern("3\\..*"))
                .body("paths", org.hamcrest.Matchers.hasKey("/items"))
                .body("paths", org.hamcrest.Matchers.hasKey("/items/{id}"))
                .body("components.schemas.ItemIn.required", hasItem("name"));
    }
}
