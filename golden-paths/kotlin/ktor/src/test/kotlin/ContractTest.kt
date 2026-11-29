// Golden-path contract tests (Kotlin/Ktor): the minimal contract and deep contract v2 (C1-C9), one test per row,
// against the REAL module in-process via Ktor's testApplication. C11 is TracingTest. C10 (OpenAPI) is skipped for Ktor:
// no native document (docs/concepts/golden-path-capabilities.md).
package golden

import io.ktor.client.request.get
import io.ktor.client.request.header
import io.ktor.client.request.post
import io.ktor.client.request.setBody
import io.ktor.client.statement.HttpResponse
import io.ktor.client.statement.bodyAsText
import io.ktor.http.ContentType
import io.ktor.http.HttpStatusCode
import io.ktor.http.contentType
import io.ktor.server.testing.ApplicationTestBuilder
import io.ktor.server.testing.testApplication
import lab.weyland.golden.shared.InMemoryItemStore
import lab.weyland.golden.shared.Settings
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ContractTest {
    private val lines = mutableListOf<String>()

    private fun app(
        store: InMemoryItemStore = InMemoryItemStore(),
        settings: Settings = Settings.fromEnv(emptyMap()),
        test: suspend ApplicationTestBuilder.() -> Unit,
    ) = testApplication {
        application { module(settings = settings, store = store, log = { lines.add(it) }, testRoutes = true) }
        test()
    }

    private suspend fun ApplicationTestBuilder.postItem(json: String): HttpResponse =
        client.post("/items") {
            contentType(ContentType.Application.Json)
            setBody(json)
        }

    // ── the minimal contract ─────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun health_is_ok() =
        app {
            val res = client.get("/health")
            assertEquals(HttpStatusCode.OK, res.status)
            assertEquals("""{"status":"ok"}""", res.bodyAsText())
        }

    @Test
    fun hello_returns_the_known_payload() =
        app {
            assertEquals("""{"service":"golden-kotlin-ktor","message":"hello, weyland"}""", client.get("/hello").bodyAsText())
        }

    @Test
    fun metrics_exposes_prometheus() =
        app {
            client.get("/hello")
            val res = client.get("/metrics")
            assertEquals(HttpStatusCode.OK, res.status)
            assertTrue(res.bodyAsText().contains("golden_hello_requests_total"))
        }

    // ── C1 routing ───────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c1_create_get_and_list() =
        app {
            val made = postItem("""{"name":"widget","tags":["a"]}""")
            assertEquals(HttpStatusCode.Created, made.status)
            assertEquals("""{"id":1,"name":"widget","tags":["a"]}""", made.bodyAsText())
            assertEquals(made.bodyAsText(), client.get("/items/1").bodyAsText())
            assertEquals("""{"items":[{"id":1,"name":"widget","tags":["a"]}],"limit":20,"offset":0}""", client.get("/items").bodyAsText())
        }

    @Test
    fun c1_limit_and_offset_page_the_list() =
        app {
            for (n in listOf("a", "b", "c")) postItem("""{"name":"$n"}""")
            assertEquals(
                """{"items":[{"id":2,"name":"b","tags":[]}],"limit":1,"offset":1}""",
                client.get("/items?limit=1&offset=1").bodyAsText(),
            )
        }

    // ── C2 validation ────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c2_an_invalid_body_is_422_naming_the_field() {
        for ((body, field) in listOf(
            """{"name":""}""" to "name",
            """{"name":"${"x".repeat(65)}"}""" to "name",
            """{"tags":[]}""" to "name",
            """{"name":"ok","tags":["1","2","3","4","5","6"]}""" to "tags",
            """{"name":"ok","tags":[1]}""" to "tags",
            """{"name":"ok","tags":"not-a-list"}""" to "tags",
        )) {
            app {
                val res = postItem(body)
                val text = res.bodyAsText()
                assertEquals(HttpStatusCode.UnprocessableEntity, res.status, "$body -> $text")
                assertTrue(text.contains(""""code":"validation_failed""""), text)
                assertTrue(text.contains(""""field":"$field""""), "$body -> $text")
            }
        }
    }

    @Test
    fun c2_an_invalid_query_is_422() {
        for ((query, field) in listOf("limit=0" to "limit", "limit=101" to "limit", "offset=-1" to "offset", "limit=x" to "limit")) {
            app {
                val res = client.get("/items?$query")
                assertEquals(HttpStatusCode.UnprocessableEntity, res.status, query)
                assertTrue(res.bodyAsText().contains(""""field":"$field""""), res.bodyAsText())
            }
        }
    }

    @Test
    fun c2_a_non_integer_id_is_422() =
        app {
            val res = client.get("/items/abc")
            assertEquals(HttpStatusCode.UnprocessableEntity, res.status)
            assertTrue(res.bodyAsText().contains(""""field":"id""""))
        }

    @Test
    fun c2_malformed_json_is_422() =
        app {
            val res = postItem("""{"name":""")
            assertEquals(HttpStatusCode.UnprocessableEntity, res.status)
            assertTrue(res.bodyAsText().contains(""""code":"validation_failed""""))
        }

    // ── C3 structured errors ─────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c3_an_unknown_id_is_a_404_envelope_carrying_the_request_id() =
        app {
            val res = client.get("/items/999") { header("X-Request-ID", "rid-404") }
            assertEquals(HttpStatusCode.NotFound, res.status)
            assertEquals("""{"error":{"code":"not_found","message":"item 999 not found","request_id":"rid-404"}}""", res.bodyAsText())
        }

    @Test
    fun c3_an_unknown_route_is_a_404_envelope() =
        app {
            val res = client.get("/nope") { header("X-Request-ID", "rid-nope") }
            assertEquals(HttpStatusCode.NotFound, res.status)
            assertTrue(res.bodyAsText().contains(""""code":"not_found"""") && res.bodyAsText().contains("rid-nope"), res.bodyAsText())
        }

    @Test
    fun c3_an_unhandled_exception_is_a_500_envelope_that_hides_the_detail() =
        app {
            val res = client.get("/boom")
            assertEquals(HttpStatusCode.InternalServerError, res.status)
            assertTrue(res.bodyAsText().contains(""""code":"internal"""") && res.bodyAsText().contains(""""message":"internal error""""))
            assertFalse(res.bodyAsText().contains("secret detail"))
            assertTrue(lines.joinToString("\n").contains("secret detail"), "the detail goes to the log")
        }

    // ── C4 middleware ────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c4_request_id_is_echoed_when_sent() =
        app {
            assertEquals("abc-123", client.get("/health") { header("X-Request-ID", "abc-123") }.headers["X-Request-ID"])
        }

    @Test
    fun c4_request_id_is_generated_when_absent() =
        app {
            assertTrue(Regex("[0-9a-f]{32}").matches(client.get("/health").headers["X-Request-ID"] ?: ""))
        }

    @Test
    fun c4_one_json_access_log_line_per_request() =
        app {
            client.get("/items/42") { header("X-Request-ID", "log-rid") }
            val mine = lines.filter { it.contains(""""path":"/items/42"""") }
            assertEquals(1, mine.size, mine.toString())
            assertTrue(
                Regex(
                    """\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+}""",
                ).matches(mine[0]),
                mine[0],
            )
        }

    // ── C5 metrics ───────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c5_per_route_counter_and_latency_histogram_by_route_template() =
        app {
            client.get("/items/12345")
            val text = client.get("/metrics").bodyAsText()
            assertTrue(Regex("""(?s).*http_requests_total\{[^}]*route="/items/\{id}"[^}]*status="404"[^}]*} [1-9].*""").matches(text), text)
            assertTrue(text.contains("http_request_duration_seconds_bucket{"), "a latency histogram")
            assertFalse(text.contains("""route="/items/12345""""), "the template, never the raw path")
        }

    // ── C6 config ────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c6_greeting_shapes_hello_and_an_empty_one_fails_startup() {
        app(settings = Settings.fromEnv(mapOf("GOLDEN_GREETING" to "hi there"))) {
            assertTrue(client.get("/hello").bodyAsText().contains("hi there"))
        }
        val e = assertFailsWith<IllegalArgumentException> { Settings.fromEnv(mapOf("GOLDEN_GREETING" to " ")) }
        assertEquals("GOLDEN_GREETING must not be empty", e.message)
    }

    // ── C7 DI ────────────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c7_the_injected_store_serves_the_routes() {
        val store = InMemoryItemStore()
        store.create("pre-seeded", listOf("di"))
        app(store = store) { assertTrue(client.get("/items/1").bodyAsText().contains(""""name":"pre-seeded"""")) }
    }

    // ── C8 lifecycle ─────────────────────────────────────────────────────────────────────────────────────────────
    @Test
    fun c8_ready_is_503_until_the_store_is_open_and_stopping_closes_it() {
        val store = InMemoryItemStore()
        app(store = store) {
            assertEquals(HttpStatusCode.OK, client.get("/ready").status) // ApplicationStarted opened the store
            client.get("/test/not-ready") // flip readiness off (test route)
            val res = client.get("/ready")
            assertEquals(HttpStatusCode.ServiceUnavailable, res.status)
            assertTrue(res.bodyAsText().contains(""""code":"not_ready""""))
        }
        assertTrue(store.isClosed, "ApplicationStopped closed the store")
    }
}
