package lab.weyland.golden;

import static org.hamcrest.Matchers.containsString;
import static org.hamcrest.Matchers.hasItem;
import static org.hamcrest.Matchers.matchesPattern;
import static org.hamcrest.Matchers.not;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.content;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.header;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import java.util.List;
import java.util.Map;
import lab.weyland.golden.shared.InMemoryItemStore;
import lab.weyland.golden.shared.ItemStore;
import lab.weyland.golden.shared.Settings;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Import;
import org.springframework.context.annotation.Primary;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

/**
 * Golden-path self-test (Java/Spring Boot): the minimal contract and deep contract v2 (C1-C10), one test per row, over
 * MockMvc against the real application context. C11 is TracingTest; C8's drain is DrainTest.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(GoldenControllerTest.Wiring.class)
class GoldenControllerTest {

    /** A store the tests reset (C7: the bean the routes are injected with; the context is cached across tests), and
     *  the test-only /boom route (a member class of this configuration, so Spring registers it). */
    @TestConfiguration
    static class Wiring {
        @Bean
        @Primary
        ResettableStore testStore() {
            return new ResettableStore();
        }

        @RestController
        static class Boom {
            @GetMapping("/boom")
            String boom() {
                throw new IllegalStateException("secret detail");
            }
        }

        /** The access/error log, capturing its lines for the assertions (production writes them to stdout only). */
        @Bean
        @Primary
        AccessLog capturingLog() {
            return AccessLog.capturing();
        }
    }

    @Autowired
    MockMvc mvc;

    @Autowired
    ResettableStore store;

    @Autowired
    Readiness readiness;

    @Autowired
    AccessLog accessLog;

    @BeforeEach
    void clear() {
        store.reset();
        accessLog.lines().clear();
    }

    /** An ItemStore whose in-memory contents a test can reset. */
    static final class ResettableStore implements ItemStore {
        private InMemoryItemStore inner = new InMemoryItemStore();

        void reset() {
            inner = new InMemoryItemStore();
        }

        @Override
        public void open() {
            inner.open();
        }

        @Override
        public void close() {
            inner.close();
        }

        @Override
        public lab.weyland.golden.shared.Item create(String name, List<String> tags) {
            return inner.create(name, tags);
        }

        @Override
        public java.util.Optional<lab.weyland.golden.shared.Item> get(long id) {
            return inner.get(id);
        }

        @Override
        public List<lab.weyland.golden.shared.Item> list(int limit, int offset) {
            return inner.list(limit, offset);
        }
    }

    private String create(String json) throws Exception {
        return mvc.perform(post("/items").contentType(MediaType.APPLICATION_JSON).content(json))
                .andReturn().getResponse().getContentAsString();
    }

    // ── the minimal contract ──────────────────────────────────────────────────────────────────────────────────────
    @Test
    void healthIsOk() throws Exception {
        mvc.perform(get("/health")).andExpect(status().isOk()).andExpect(jsonPath("$.status").value("ok"));
    }

    @Test
    void helloReturnsTheKnownPayload() throws Exception {
        mvc.perform(get("/hello")).andExpect(status().isOk())
                .andExpect(jsonPath("$.message").value("hello, weyland"))
                .andExpect(jsonPath("$.service").value("golden-java-spring-boot"));
    }

    @Test
    void metricsExposesPrometheus() throws Exception {
        mvc.perform(get("/hello"));
        mvc.perform(get("/metrics")).andExpect(status().isOk())
                .andExpect(content().string(containsString("golden_hello_requests_total")));
    }

    // ── C1 routing ────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c1CreateGetAndList() throws Exception {
        mvc.perform(post("/items").contentType(MediaType.APPLICATION_JSON).content("{\"name\":\"widget\",\"tags\":[\"a\"]}"))
                .andExpect(status().isCreated()).andExpect(jsonPath("$.id").value(1))
                .andExpect(jsonPath("$.name").value("widget")).andExpect(jsonPath("$.tags[0]").value("a"));
        mvc.perform(get("/items/1")).andExpect(status().isOk()).andExpect(jsonPath("$.name").value("widget"));
        mvc.perform(get("/items")).andExpect(status().isOk()).andExpect(jsonPath("$.items[0].id").value(1))
                .andExpect(jsonPath("$.limit").value(20)).andExpect(jsonPath("$.offset").value(0));
    }

    @Test
    void c1LimitAndOffsetPageTheList() throws Exception {
        for (String n : List.of("a", "b", "c")) {
            create("{\"name\":\"" + n + "\"}");
        }
        mvc.perform(get("/items?limit=1&offset=1")).andExpect(jsonPath("$.items.length()").value(1))
                .andExpect(jsonPath("$.items[0].name").value("b")).andExpect(jsonPath("$.limit").value(1));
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
    void c2AnInvalidBodyIs422NamingTheField(String body, String field) throws Exception {
        mvc.perform(post("/items").contentType(MediaType.APPLICATION_JSON).content(body))
                .andExpect(status().isUnprocessableEntity())
                .andExpect(jsonPath("$.error.code").value("validation_failed"))
                .andExpect(jsonPath("$.error.fields[*].field", hasItem(field)));
    }

    @ParameterizedTest
    @CsvSource({"limit=0,limit", "limit=101,limit", "offset=-1,offset", "limit=x,limit"})
    void c2AnInvalidQueryIs422(String query, String field) throws Exception {
        mvc.perform(get("/items?" + query)).andExpect(status().isUnprocessableEntity())
                .andExpect(jsonPath("$.error.fields[*].field", hasItem(field)));
    }

    @Test
    void c2ANonIntegerIdIs422() throws Exception {
        mvc.perform(get("/items/abc")).andExpect(status().isUnprocessableEntity())
                .andExpect(jsonPath("$.error.fields[0].field").value("id"));
    }

    @Test
    void c2MalformedJsonIs422() throws Exception {
        mvc.perform(post("/items").contentType(MediaType.APPLICATION_JSON).content("{\"name\":"))
                .andExpect(status().isUnprocessableEntity()).andExpect(jsonPath("$.error.code").value("validation_failed"));
    }

    // ── C3 structured errors ──────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c3AnUnknownIdIsA404EnvelopeCarryingTheRequestId() throws Exception {
        mvc.perform(get("/items/999").header("X-Request-ID", "rid-404")).andExpect(status().isNotFound())
                .andExpect(jsonPath("$.error.code").value("not_found"))
                .andExpect(jsonPath("$.error.message").value("item 999 not found"))
                .andExpect(jsonPath("$.error.request_id").value("rid-404"));
    }

    @Test
    void c3AnUnknownRouteIsA404Envelope() throws Exception {
        mvc.perform(get("/nope")).andExpect(status().isNotFound()).andExpect(jsonPath("$.error.code").value("not_found"));
    }

    @Test
    void c3AnUnhandledExceptionIsA500EnvelopeThatHidesTheDetail() throws Exception {
        mvc.perform(get("/boom")).andExpect(status().isInternalServerError())
                .andExpect(jsonPath("$.error.code").value("internal"))
                .andExpect(jsonPath("$.error.message").value("internal error"))
                .andExpect(content().string(not(containsString("secret detail"))));
        assertTrue(String.join("\n", accessLog.lines()).contains("secret detail"), "the detail goes to the log");
    }

    // ── C4 middleware ─────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c4RequestIdIsEchoedWhenSent() throws Exception {
        mvc.perform(get("/health").header("X-Request-ID", "abc-123")).andExpect(header().string("X-Request-ID", "abc-123"));
    }

    @Test
    void c4RequestIdIsGeneratedWhenAbsent() throws Exception {
        mvc.perform(get("/health")).andExpect(header().string("X-Request-ID", matchesPattern("[0-9a-f]{32}")));
    }

    @Test
    void c4OneJsonAccessLogLinePerRequest() throws Exception {
        mvc.perform(get("/items/42").header("X-Request-ID", "log-rid"));
        List<String> lines = accessLog.lines().stream().filter(l -> l.contains("\"path\":\"/items/42\"")).toList();
        assertEquals(1, lines.size(), lines.toString());
        assertTrue(lines.get(0).matches(
                "\\{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":[0-9.]+}"),
                lines.get(0));
    }

    // ── C5 metrics ────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c5PerRouteCounterAndLatencyHistogramByRouteTemplate() throws Exception {
        mvc.perform(get("/items/12345"));
        String text = mvc.perform(get("/metrics")).andReturn().getResponse().getContentAsString();
        assertTrue(text.matches("(?s).*http_requests_total\\{[^}]*route=\"/items/\\{id}\"[^}]*status=\"404\"[^}]*} [1-9].*"), text);
        assertTrue(text.contains("http_request_duration_seconds_bucket{"), "a latency histogram");
        assertTrue(!text.contains("route=\"/items/12345\""), "the template, never the raw path");
    }

    // ── C6 config ─────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c6AnEmptyGreetingFailsStartupWithAClearMessage() {
        IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> Settings.fromEnv(Map.of("GOLDEN_GREETING", " ")));
        assertEquals("GOLDEN_GREETING must not be empty", e.getMessage());
        assertEquals("hi there", Settings.fromEnv(Map.of("GOLDEN_GREETING", "hi there")).greeting());
    }

    // ── C7 DI ─────────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c7TheInjectedStoreServesTheRoutes() throws Exception {
        store.create("pre-seeded", List.of("di"));
        mvc.perform(get("/items/1")).andExpect(jsonPath("$.name").value("pre-seeded"));
    }

    // ── C8 lifecycle ──────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c8ReadyIs503UntilTheStoreIsOpenThen200() throws Exception {
        mvc.perform(get("/ready")).andExpect(status().isOk()).andExpect(jsonPath("$.status").value("ready"));
        readiness.stop();
        try {
            mvc.perform(get("/ready")).andExpect(status().isServiceUnavailable()).andExpect(jsonPath("$.error.code").value("not_ready"));
        } finally {
            readiness.start();
        }
    }

    // ── C10 OpenAPI ───────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    void c10OpenApiDescribesTheItemsApiNatively() throws Exception {
        mvc.perform(get("/openapi.json")).andExpect(status().isOk())
                .andExpect(jsonPath("$.openapi", matchesPattern("3\\..*")))
                .andExpect(jsonPath("$.paths['/items']").exists())
                .andExpect(jsonPath("$.paths['/items/{id}']").exists())
                .andExpect(jsonPath("$.components.schemas.ItemIn.required", hasItem("name")));
    }
}
