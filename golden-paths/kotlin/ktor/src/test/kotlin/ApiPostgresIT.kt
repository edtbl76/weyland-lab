// Ktor's own integration test (B263): its HTTP API with REAL Postgres behind it, across a restart: the wiring from the
// routes through the module's store parameter (Backends.fromEnv: GOLDEN_DATABASE_URL selects Postgres) and the
// ApplicationStarted / ApplicationStopped lifecycle. The framework-neutral adapter tests are ItemsBackendsIT (a synced
// copy). Named *IT: only the integrationTest task (the integration-kotlin CI step) runs it.
package golden

import io.ktor.client.request.get
import io.ktor.client.request.post
import io.ktor.client.request.setBody
import io.ktor.client.statement.bodyAsText
import io.ktor.http.ContentType
import io.ktor.http.HttpStatusCode
import io.ktor.http.contentType
import io.ktor.server.testing.ApplicationTestBuilder
import io.ktor.server.testing.testApplication
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import lab.weyland.golden.shared.Backends
import lab.weyland.golden.shared.Settings
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class ApiPostgresIT {
    private fun onPostgres(test: suspend ApplicationTestBuilder.() -> Unit) {
        check(!System.getenv("GOLDEN_DATABASE_URL").isNullOrBlank()) { "integration tier: GOLDEN_DATABASE_URL is not set; refusing to run" }
        testApplication {
            application { module(settings = Settings.fromEnv(emptyMap()), store = Backends.fromEnv(), log = {}) }
            test()
        }
    }

    /** The CI Postgres is shared by every path's tests, so the item can be on any page: walk them. */
    private suspend fun ApplicationTestBuilder.listed(id: Long): Boolean {
        var offset = 0
        while (true) {
            val items = Json.parseToJsonElement(client.get("/items?limit=100&offset=$offset").bodyAsText()).jsonObject["items"]!!.jsonArray
            if (items.any { it.jsonObject["id"]!!.jsonPrimitive.long == id }) return true
            if (items.size < 100) return false
            offset += 100
        }
    }

    @Test
    fun the_http_api_runs_on_postgres_and_survives_a_restart() {
        var made = ""
        var id = 0L
        onPostgres {
            val res =
                client.post("/items") {
                    contentType(ContentType.Application.Json)
                    setBody("""{"name":"ktor-pg","tags":["x"]}""")
                }
            assertEquals(HttpStatusCode.Created, res.status, res.bodyAsText())
            made = res.bodyAsText()
            id = Json.parseToJsonElement(made).jsonObject["id"]!!.jsonPrimitive.long
            assertEquals(made, client.get("/items/$id").bodyAsText())
            assertTrue(listed(id), "item $id is in a page of GET /items")
            assertEquals(HttpStatusCode.NotFound, client.get("/items/999999999").status)
        }
        onPostgres { assertEquals(made, client.get("/items/$id").bodyAsText()) } // a new process's view: it was stored
    }
}
