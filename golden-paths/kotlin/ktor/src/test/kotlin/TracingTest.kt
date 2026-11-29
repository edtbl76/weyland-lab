// C11 tracing (Kotlin/Ktor): with OTEL_EXPORTER_OTLP_ENDPOINT set, a request exports a server span over OTLP/HTTP to a
// receiver here; without it, tracing is off (openTelemetryFromEnv returns null and the plugin is not installed). The
// body is OTLP protobuf, whose strings are plain UTF-8, so the service name and the route are visible in it.
package golden

import com.sun.net.httpserver.HttpServer
import io.ktor.client.request.get
import io.ktor.http.HttpStatusCode
import io.ktor.server.testing.testApplication
import lab.weyland.golden.shared.InMemoryItemStore
import lab.weyland.golden.shared.Settings
import java.net.InetSocketAddress
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TracingTest {
    @Test
    fun without_an_endpoint_tracing_is_off() {
        assertNull(openTelemetryFromEnv(emptyMap()))
    }

    @Test
    fun a_request_exports_a_server_span_over_otlp() {
        val exported = CompletableFuture<String>()
        val receiver = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        receiver.createContext("/v1/traces") { ex ->
            exported.complete(String(ex.requestBody.readAllBytes(), Charsets.ISO_8859_1))
            ex.sendResponseHeaders(200, -1)
            ex.close()
        }
        receiver.start()
        val otel = openTelemetryFromEnv(mapOf("OTEL_EXPORTER_OTLP_ENDPOINT" to "http://127.0.0.1:${receiver.address.port}"))!!
        try {
            testApplication {
                application {
                    module(settings = Settings.fromEnv(emptyMap()), store = InMemoryItemStore(), log = {}, openTelemetry = otel)
                }
                assertEquals(HttpStatusCode.OK, client.get("/health").status)
            }
            otel.sdkTracerProvider.forceFlush().join(10, TimeUnit.SECONDS)
            val body = exported.get(20, TimeUnit.SECONDS)
            assertTrue(body.contains("golden-kotlin-ktor"), "the span carries the service name")
            assertTrue(body.contains("/health"), "a server span for the route")
        } finally {
            otel.close()
            receiver.stop(0)
        }
    }
}
