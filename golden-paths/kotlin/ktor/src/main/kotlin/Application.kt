// Golden path — Kotlin / Ktor (B160; deep contract v2, B263). Runnable, ephemeral, extendable.
//
// The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in Ktor's own idiom:
//   C1 routing      GET /items?limit&offset, GET /items/{id}, POST /items
//   C2 validation   kotlinx.serialization (strict: a number is not a string) + the RequestValidation plugin; 422 per field
//   C3 errors       one envelope {"error": {code, message, request_id}} from the StatusPages plugin
//   C4 middleware   the CallId plugin (X-Request-ID) + an application plugin: one JSON access-log line per request
//   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by route template
//   C6 config       Settings.fromEnv(): GOLDEN_GREETING validated when the module loads (empty = no start)
//   C7 DI           Koin-free: the store and settings live in the Application's attributes
//   C8 lifecycle    ApplicationStarted opens the store and flips /ready; ApplicationStopped closes it after Netty's
//                   shutdown grace period has drained in-flight requests
//   C9 tests        testApplication, one test per row (ContractTest.kt)
//   C10 OpenAPI     skipped: Ktor produces no native document
//   C11 tracing     the OpenTelemetry Ktor instrumentation, on only when OTEL_EXPORTER_OTLP_ENDPOINT is set
//
// Scaffold FROM it: scripts/new-service.sh kotlin/ktor <your-service>.
package golden

import io.ktor.http.HttpStatusCode
import io.ktor.serialization.kotlinx.json.json
import io.ktor.server.application.Application
import io.ktor.server.application.ApplicationCall
import io.ktor.server.application.ApplicationStarted
import io.ktor.server.application.ApplicationStopped
import io.ktor.server.application.createApplicationPlugin
import io.ktor.server.application.hooks.ResponseSent
import io.ktor.server.application.install
import io.ktor.server.engine.EngineConnectorBuilder
import io.ktor.server.engine.embeddedServer
import io.ktor.server.netty.Netty
import io.ktor.server.plugins.BadRequestException
import io.ktor.server.plugins.callid.CallId
import io.ktor.server.plugins.callid.callId
import io.ktor.server.plugins.contentnegotiation.ContentNegotiation
import io.ktor.server.plugins.requestvalidation.RequestValidation
import io.ktor.server.plugins.requestvalidation.RequestValidationException
import io.ktor.server.plugins.requestvalidation.ValidationResult
import io.ktor.server.plugins.statuspages.StatusPages
import io.ktor.server.request.httpMethod
import io.ktor.server.request.path
import io.ktor.server.request.receive
import io.ktor.server.response.respond
import io.ktor.server.response.respondText
import io.ktor.server.routing.RoutingRoot
import io.ktor.server.routing.get
import io.ktor.server.routing.post
import io.ktor.server.routing.routing
import io.ktor.util.AttributeKey
import io.micrometer.core.instrument.Counter
import io.micrometer.core.instrument.Timer
import io.micrometer.prometheusmetrics.PrometheusConfig
import io.micrometer.prometheusmetrics.PrometheusMeterRegistry
import io.opentelemetry.api.common.AttributeKey.stringKey
import io.opentelemetry.api.common.Attributes
import io.opentelemetry.exporter.otlp.http.trace.OtlpHttpSpanExporter
import io.opentelemetry.instrumentation.ktor.v3_0.KtorServerTelemetry
import io.opentelemetry.sdk.OpenTelemetrySdk
import io.opentelemetry.sdk.resources.Resource
import io.opentelemetry.sdk.trace.SdkTracerProvider
import io.opentelemetry.sdk.trace.export.BatchSpanProcessor
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import lab.weyland.golden.shared.Backends
import lab.weyland.golden.shared.Item
import lab.weyland.golden.shared.ItemStore
import lab.weyland.golden.shared.Settings
import java.time.Duration
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import lab.weyland.golden.shared.Json as JsonText

// The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
const val SERVICE_NAME = "golden-kotlin-ktor"

// ── C2 the typed models ──────────────────────────────────────────────────────────────────────────────────────────
@Serializable
data class ItemIn(val name: String, val tags: List<String> = emptyList())

@Serializable
data class ItemOut(val id: Long, val name: String, val tags: List<String>)

@Serializable
data class Page(val items: List<ItemOut>, val limit: Int, val offset: Int)

@Serializable
data class FieldError(val field: String, val message: String)

@Serializable
data class ErrorBody(val code: String, val message: String, val request_id: String, val fields: List<FieldError>? = null)

@Serializable
data class Envelope(val error: ErrorBody)

private fun Item.out() = ItemOut(id(), name(), tags())

// ── C3 errors ────────────────────────────────────────────────────────────────────────────────────────────────────
class ApiError(val status: HttpStatusCode, val code: String, override val message: String, val fields: List<FieldError>? = null) :
    RuntimeException(message)

private fun invalid(vararg fields: FieldError) =
    ApiError(
        HttpStatusCode.UnprocessableEntity,
        "validation_failed",
        "the request is invalid",
        fields.toList(),
    )

// "at path: $.tags" in a kotlinx.serialization message names the field; a missing one is listed in missingFields.
private val JSON_PATH = Regex("""at path: \$\.(\w+)""")

private fun fieldOf(e: Throwable): String {
    var t: Throwable? = e
    while (t != null) {
        if (t is kotlinx.serialization.MissingFieldException) return t.missingFields.first()
        JSON_PATH.find(t.message ?: "")?.let { return it.groupValues[1] }
        t = t.cause
    }
    return "body"
}

// ── C7 the application's attributes ──────────────────────────────────────────────────────────────────────────────
val StoreKey = AttributeKey<ItemStore>("golden.store")
private val RouteKey = AttributeKey<String>("golden.route")
private val StartedKey = AttributeKey<Long>("golden.started")

private val json =
    Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

/** The query parameter as an Int in [min, max], or a 422 naming it. */
private fun ApplicationCall.intParam(
    name: String,
    default: Int,
    min: Int,
    max: Int,
): Int {
    val raw = request.queryParameters[name] ?: return default
    val value = raw.toIntOrNull() ?: throw invalid(FieldError(name, "must be an integer"))
    if (value < min || value > max) throw invalid(FieldError(name, "must be between $min and $max"))
    return value
}

/**
 * The module. settings is validated before anything is wired (C6); store is the in-memory one unless
 * GOLDEN_DATABASE_URL is set (C7); log receives each JSON access/error line; openTelemetry, when given, traces each
 * request (C11); testRoutes adds the tests' /boom and /test/not-ready.
 */
fun Application.module(
    settings: Settings = Settings.fromEnv(),
    store: ItemStore = Backends.fromEnv(),
    log: (String) -> Unit = ::println,
    openTelemetry: OpenTelemetrySdk? = null,
    testRoutes: Boolean = false,
) {
    val registry = PrometheusMeterRegistry(PrometheusConfig.DEFAULT)
    val helloHits = Counter.builder("golden_hello_requests").description("Calls to the demo /hello endpoint").register(registry)
    val ready = AtomicBoolean(false)
    attributes.put(StoreKey, store)

    // C8
    monitor.subscribe(ApplicationStarted) {
        store.open()
        ready.set(true)
    }
    monitor.subscribe(ApplicationStopped) {
        ready.set(false)
        store.close()
    }

    if (openTelemetry != null) install(KtorServerTelemetry) { setOpenTelemetry(openTelemetry) }
    install(ContentNegotiation) { json(json) }

    // C4: the request id, echoed or generated, on every response
    install(CallId) {
        retrieveFromHeader("X-Request-ID")
        generate { UUID.randomUUID().toString().replace("-", "") }
        replyToHeader("X-Request-ID")
    }
    // C4 + C5: one access-log line and the per-route metrics, when the response has been sent
    monitor.subscribe(RoutingRoot.RoutingCallStarted) { call ->
        call.attributes.put(RouteKey, call.route.toString().replace(Regex("""/\([^)]*\)"""), "").ifEmpty { "/" })
    }
    install(
        createApplicationPlugin("AccessLog") {
            onCall { call -> call.attributes.put(StartedKey, System.nanoTime()) }
            on(ResponseSent) { call ->
                val nanos = System.nanoTime() - (call.attributes.getOrNull(StartedKey) ?: System.nanoTime())
                val route = call.attributes.getOrNull(RouteKey) ?: "unmatched"
                val status = call.response.status()?.value ?: 0
                Counter.builder("http.requests").description("HTTP requests by route template and status")
                    .tag("route", route).tag("status", status.toString()).register(registry).increment()
                Timer.builder("http.request.duration").description("HTTP request latency by route template")
                    .tag("route", route).publishPercentileHistogram().register(registry).record(Duration.ofNanos(nanos))
                val method = JsonText.string(call.request.httpMethod.value)
                val path = JsonText.string(call.request.path())
                val rid = JsonText.string(call.callId ?: "")
                val ms = Math.round(nanos / 1e3) / 1e3
                log("""{"method":$method,"path":$path,"status":$status,"request_id":$rid,"duration_ms":$ms}""")
            }
        },
    )

    // C2: the rules on the typed body
    install(RequestValidation) {
        validate<ItemIn> { item ->
            when {
                item.name.isEmpty() || item.name.length > 64 -> ValidationResult.Invalid("name: length must be 1 to 64")
                item.tags.size > 5 -> ValidationResult.Invalid("tags: at most 5")
                else -> ValidationResult.Valid
            }
        }
    }

    // C3
    install(StatusPages) {
        suspend fun ApplicationCall.envelope(
            status: HttpStatusCode,
            code: String,
            message: String,
            fields: List<FieldError>? = null,
        ) = respond(status, Envelope(ErrorBody(code, message, callId ?: "", fields)))
        exception<ApiError> { call, e -> call.envelope(e.status, e.code, e.message, e.fields) }
        exception<RequestValidationException> { call, e ->
            val fields = e.reasons.map { FieldError(it.substringBefore(":").trim(), it.substringAfter(":").trim()) }
            call.envelope(HttpStatusCode.UnprocessableEntity, "validation_failed", "the request is invalid", fields)
        }
        // A body that is not JSON, or does not bind (a missing name, tags: 1, tags: "x"): Ktor wraps it in a 400
        exception<BadRequestException> { call, e ->
            call.envelope(
                HttpStatusCode.UnprocessableEntity,
                "validation_failed",
                "the request is invalid",
                listOf(FieldError(fieldOf(e), "malformed or mistyped JSON")),
            )
        }
        exception<SerializationException> { call, e ->
            call.envelope(
                HttpStatusCode.UnprocessableEntity,
                "validation_failed",
                "the request is invalid",
                listOf(FieldError(fieldOf(e), "malformed or mistyped JSON")),
            )
        }
        status(HttpStatusCode.NotFound) { call, _ ->
            call.envelope(HttpStatusCode.NotFound, "not_found", "no route for ${call.request.httpMethod.value} ${call.request.path()}")
        }
        exception<Throwable> { call, e ->
            log(
                """{"event":"unhandled_error","request_id":${JsonText.string(
                    call.callId ?: "",
                )},"error":${JsonText.string(e.toString())}}""",
            )
            call.envelope(HttpStatusCode.InternalServerError, "internal", "internal error") // the detail goes to the log
        }
    }

    routing {
        get("/health") { call.respond(mapOf("status" to "ok")) }
        get("/ready") {
            if (!ready.get()) throw ApiError(HttpStatusCode.ServiceUnavailable, "not_ready", "the service is starting")
            call.respond(mapOf("status" to "ready"))
        }
        get("/hello") {
            helloHits.increment()
            call.respond(mapOf("service" to SERVICE_NAME, "message" to settings.greeting()))
        }
        get("/metrics") { call.respondText(registry.scrape()) }

        get("/items") {
            val limit = call.intParam("limit", 20, 1, 100)
            val offset = call.intParam("offset", 0, 0, Int.MAX_VALUE)
            call.respond(Page(store.list(limit, offset).map { it.out() }, limit, offset))
        }
        get("/items/{id}") {
            val id =
                call.parameters["id"]?.toLongOrNull()?.takeIf { it >= 1 }
                    ?: throw invalid(FieldError("id", "must be a positive integer"))
            val found = store.get(id).orElseThrow { ApiError(HttpStatusCode.NotFound, "not_found", "item $id not found") }
            call.respond(found.out())
        }
        post("/items") {
            val body = call.receive<ItemIn>()
            call.respond(HttpStatusCode.Created, store.create(body.name, body.tags).out())
        }

        if (testRoutes) {
            get("/boom") { throw IllegalStateException("secret detail") }
            get("/test/not-ready") {
                ready.set(false)
                call.respond(HttpStatusCode.NoContent)
            }
        }
    }
}

/** C11: an OpenTelemetry SDK exporting over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set; null (no tracing) otherwise. */
fun openTelemetryFromEnv(env: Map<String, String> = System.getenv()): OpenTelemetrySdk? {
    val endpoint = env["OTEL_EXPORTER_OTLP_ENDPOINT"]?.takeIf { it.isNotBlank() } ?: return null
    val exporter = OtlpHttpSpanExporter.builder().setEndpoint(endpoint.trimEnd('/') + "/v1/traces").build()
    val provider =
        SdkTracerProvider.builder()
            .setResource(Resource.getDefault().merge(Resource.create(Attributes.of(stringKey("service.name"), SERVICE_NAME))))
            .addSpanProcessor(BatchSpanProcessor.builder(exporter).build())
            .build()
    return OpenTelemetrySdk.builder().setTracerProvider(provider).build()
}

fun main() {
    val tracing = openTelemetryFromEnv()
    val port = System.getenv("PORT")?.toIntOrNull() ?: 8080
    embeddedServer(
        Netty,
        configure = {
            connectors.add(
                EngineConnectorBuilder().apply {
                    this.port = port
                    host = "0.0.0.0"
                },
            )
            shutdownGracePeriod = 20_000 // C8: in-flight requests get up to 20 s on SIGTERM
            shutdownTimeout = 25_000
        },
    ) { module(openTelemetry = tracing) }.start(wait = true)
    tracing?.close()
}
