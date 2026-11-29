// Golden path — Scala / http4s (B160; deep contract v2, B263). Runnable, ephemeral, extendable.
//
// The minimal contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in http4s's own idiom:
//   C1 routing      the http4s DSL: GET /items?limit&offset, GET /items/{id}, POST /items
//   C2 validation   circe decoders bind the typed body (a number is not a tag string); the rules on top; 422 per field
//   C3 errors       one envelope {"error": {code, message, request_id}}: the HttpApp's own error handling
//   C4 middleware   http4s middleware (HttpApp => HttpApp): X-Request-ID + one JSON access-log line per request
//   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by route template
//   C6 config       Settings.fromEnv(): GOLDEN_GREETING validated before the server starts (empty = no start)
//   C7 DI           constructor injection: httpApp(settings, store, ...) is a plain function of its dependencies
//   C8 lifecycle    Resource: the server, then the store (opened, then /ready flips); released in reverse, and Ember
//                   drains in-flight requests (shutdown timeout) before the store closes
//   C9 tests        the HttpApp run in-process (munit-cats-effect), one test per row
//   C10 OpenAPI     skipped: http4s produces no native document
//   C11 tracing     a server span per request (Tracing.middleware, the OpenTelemetry Java SDK) when
//                   OTEL_EXPORTER_OTLP_ENDPOINT is set
//
// Scaffold FROM it: scripts/new-service.sh scala/http4s <your-service>.
package golden

import cats.data.{Kleisli, OptionT}
import cats.effect.{IO, IOApp, Ref, Resource}
import com.comcast.ip4s.*
import io.circe.{CursorOp, Decoder, DecodingFailure, Json}
import io.circe.generic.semiauto.deriveDecoder
import io.opentelemetry.api.common.{AttributeKey, Attributes}
import io.opentelemetry.api.trace.SpanKind
import io.opentelemetry.exporter.otlp.http.trace.OtlpHttpSpanExporter
import io.opentelemetry.sdk.OpenTelemetrySdk
import io.opentelemetry.sdk.resources.Resource as OtelResource
import io.opentelemetry.sdk.trace.SdkTracerProvider
import io.opentelemetry.sdk.trace.`export`.BatchSpanProcessor
import io.prometheus.client.exporter.common.TextFormat
import io.prometheus.client.{CollectorRegistry, Counter, Histogram}
import lab.weyland.golden.shared.{Backends, Item, ItemStore, Settings, Json as JsonText}
import org.http4s.{Header, HttpApp, HttpRoutes, Request, Response, Status}
import org.http4s.circe.*
import org.http4s.dsl.io.*
import org.http4s.ember.server.EmberServerBuilder
import org.typelevel.ci.CIString

import java.util.UUID
import scala.concurrent.duration.*
import scala.jdk.CollectionConverters.*

// ── C2 the typed body ────────────────────────────────────────────────────────────────────────────────────────────
final case class ItemIn(name: String, tags: Option[List[String]])
object ItemIn:
  given Decoder[ItemIn] = deriveDecoder

// ── C3 errors ────────────────────────────────────────────────────────────────────────────────────────────────────
final case class ApiError(status: Status, code: String, message: String, fields: List[(String, String)] = Nil)
    extends RuntimeException(message)

object Main extends IOApp.Simple:
  // The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
  val ServiceName = "golden-scala-http4s"
  private val RequestIdHeader = CIString("X-Request-ID")
  private val Invalid = "the request is invalid"

  private def invalid(fields: (String, String)*) =
    ApiError(Status.UnprocessableEntity, "validation_failed", Invalid, fields.toList)

  private def itemJson(i: Item): Json =
    Json.obj(
      "id" -> Json.fromLong(i.id),
      "name" -> Json.fromString(i.name),
      "tags" -> Json.fromValues(i.tags.asScala.map(Json.fromString))
    )

  private def requestId(req: Request[IO]): String = req.headers.get(RequestIdHeader).map(_.head.value).getOrElse("")

  private def envelope(req: Request[IO], e: ApiError): Response[IO] =
    val base = List(
      "code" -> Json.fromString(e.code),
      "message" -> Json.fromString(e.message),
      "request_id" -> Json.fromString(requestId(req))
    )
    val fields =
      if e.fields.isEmpty then Nil
      else
        List(
          "fields" -> Json.fromValues(
            e.fields.map((f, m) => Json.obj("field" -> Json.fromString(f), "message" -> Json.fromString(m)))
          )
        )
    Response[IO](e.status).withEntity(Json.obj("error" -> Json.fromFields(base ++ fields)))

  /** The top-level field a circe decoding failure is about (its history is innermost-first). */
  private def fieldOf(failure: DecodingFailure): String =
    failure.history.collect { case CursorOp.DownField(f) => f }.lastOption.getOrElse("body")

  /** C5: the route template of a request (the DSL has no named routes, so the table is here, beside the routes). */
  def template(req: Request[IO]): String = req.pathInfo.segments.map(_.decoded()).toList match
    case List("items", _)                                                              => "/items/{id}"
    case List(one) if Set("health", "ready", "hello", "metrics", "items", "boom")(one) => s"/$one"
    case _                                                                             => "unmatched"

  private def intParam(req: Request[IO], name: String, default: Int, min: Int, max: Int): Int =
    req.params.get(name) match
      case None => default
      case Some(raw) =>
        val v = raw.toIntOption.getOrElse(throw invalid(name -> "must be an integer"))
        if v < min || v > max then throw invalid(name -> s"must be between $min and $max")
        v

  private def decodeItem(req: Request[IO]): IO[ItemIn] =
    req.bodyText.compile.string.flatMap { text =>
      io.circe.parser.parse(text) match
        case Left(_) => IO.raiseError(invalid("body" -> "malformed JSON"))
        case Right(json) =>
          json.as[ItemIn] match
            case Left(f) => IO.raiseError(invalid(fieldOf(f) -> "missing or mistyped"))
            case Right(item) =>
              val tags = item.tags.getOrElse(Nil)
              if item.name.isEmpty || item.name.length > 64 then
                IO.raiseError(invalid("name" -> "length must be 1 to 64"))
              else if tags.size > 5 then IO.raiseError(invalid("tags" -> "at most 5"))
              else IO.pure(item.copy(tags = Some(tags)))
    }

  /** The app, a function of its dependencies (C7): the settings (validated already, C6), the store, the readiness flag
    * (C8), the access/error log line sink, optional tracing (C11) and the tests' /boom route.
    */
  def httpApp(
      settings: Settings,
      store: ItemStore,
      ready: Ref[IO, Boolean],
      log: String => IO[Unit],
      testRoutes: Boolean = false,
      tracing: Option[OpenTelemetrySdk] = None
  ): HttpApp[IO] =
    val registry = CollectorRegistry() // per app: tests build many, and the default one is global
    val helloHits = Counter.build("golden_hello_requests", "Calls to the demo /hello endpoint").register(registry)
    val requests = Counter
      .build("http_requests", "HTTP requests by route template and status")
      .labelNames("route", "status")
      .register(registry)
    val latency = Histogram
      .build("http_request_duration_seconds", "HTTP request latency by route template")
      .labelNames("route")
      .register(registry)

    def ok(json: Json) = Ok(json)

    val routes = HttpRoutes.of[IO] {
      case GET -> Root / "health" => ok(Json.obj("status" -> Json.fromString("ok")))
      case GET -> Root / "ready" =>
        ready.get.flatMap(r =>
          if r then ok(Json.obj("status" -> Json.fromString("ready")))
          else IO.raiseError(ApiError(Status.ServiceUnavailable, "not_ready", "the service is starting"))
        )
      case GET -> Root / "hello" =>
        IO(helloHits.inc()) *> ok(
          Json.obj("service" -> Json.fromString(ServiceName), "message" -> Json.fromString(settings.greeting))
        )
      case GET -> Root / "metrics" =>
        IO {
          val writer = java.io.StringWriter()
          TextFormat.write004(writer, registry.metricFamilySamples())
          writer.toString
        }.flatMap(Ok(_))
      case req @ GET -> Root / "items" =>
        IO(intParam(req, "limit", 20, 1, 100) -> intParam(req, "offset", 0, 0, Int.MaxValue)).flatMap {
          (limit, offset) =>
            IO.blocking(store.list(limit, offset).asScala.toList)
              .flatMap(items =>
                ok(
                  Json.obj(
                    "items" -> Json.fromValues(items.map(itemJson)),
                    "limit" -> Json.fromInt(limit),
                    "offset" -> Json.fromInt(offset)
                  )
                )
              )
        }
      case GET -> Root / "items" / raw =>
        raw.toLongOption.filter(_ >= 1) match
          case None => IO.raiseError(invalid("id" -> "must be a positive integer"))
          case Some(id) =>
            IO.blocking(store.get(id))
              .flatMap(found =>
                if found.isPresent then ok(itemJson(found.get))
                else IO.raiseError(ApiError(Status.NotFound, "not_found", s"item $id not found"))
              )
      case req @ POST -> Root / "items" =>
        decodeItem(req)
          .flatMap(in => IO.blocking(store.create(in.name, in.tags.getOrElse(Nil).asJava)))
          .flatMap(made => Created(itemJson(made)))
      case GET -> Root / "boom" if testRoutes => IO.raiseError(IllegalStateException("secret detail"))
    }

    // C3: anything unmatched, and every error, as the envelope; an unhandled one is logged, never shown.
    val handled: HttpApp[IO] = Kleisli { (req: Request[IO]) =>
      routes(req)
        .getOrElseF(
          IO.raiseError(ApiError(Status.NotFound, "not_found", s"no route for ${req.method} ${req.pathInfo}"))
        )
        .handleErrorWith {
          case e: ApiError => IO.pure(envelope(req, e))
          case e =>
            log(s"""{"event":"unhandled_error","request_id":${JsonText.string(requestId(req))},"error":${JsonText
                .string(e.toString)}}""")
              .as(envelope(req, ApiError(Status.InternalServerError, "internal", "internal error")))
        }
    }

    // C4 + C5: one access-log line and the per-route metrics per request, after the error handling has decided the status.
    val logged: HttpApp[IO] = Kleisli { (req: Request[IO]) =>
      for
        started <- IO.monotonic
        res <- handled(req)
        finished <- IO.monotonic
        nanos = (finished - started).toNanos
        route = template(req)
        _ <- IO {
          requests.labels(route, res.status.code.toString).inc()
          latency.labels(route).observe(nanos / 1e9)
        }
        _ <- log(
          s"""{"method":${JsonText.string(req.method.name)},"path":${JsonText.string(req.pathInfo.renderString)},""" +
            s""""status":${res.status.code},"request_id":${JsonText.string(requestId(req))},"duration_ms":${Math.round(
                nanos / 1e3
              ) / 1e3}}"""
        )
      yield res
    }

    // C4: the request id, echoed or generated (32 hex, as every path: http4s's RequestId middleware renders dashed
    // UUIDs), set on the request for everything inside and on every response
    val withId: HttpApp[IO] = Kleisli { (req: Request[IO]) =>
      val rid = req.headers
        .get(RequestIdHeader)
        .map(_.head.value)
        .filter(_.nonEmpty)
        .getOrElse(UUID.randomUUID().toString.replace("-", ""))
      logged(req.putHeaders(Header.Raw(RequestIdHeader, rid))).map(_.putHeaders(Header.Raw(RequestIdHeader, rid)))
    }
    tracing.fold(withId)(otel => Tracing.middleware(otel, template)(withId))

  /** C8: the store as a Resource: opened on acquire, closed on release (after the server has drained). */
  def storeResource(store: ItemStore): Resource[IO, ItemStore] =
    Resource.make(IO.blocking { store.open(); store })(s => IO.blocking(s.close()))

  def run: IO[Unit] =
    val settings = Settings.fromEnv() // C6: an invalid GOLDEN_GREETING stops the service here
    val tracing = Tracing.fromEnv(sys.env)
    val port = sys.env.get("PORT").flatMap(_.toIntOption).flatMap(Port.fromInt).getOrElse(port"8080")
    val log = (line: String) => IO.println(line)
    val app =
      for
        ready <- Resource.eval(Ref.of[IO, Boolean](false))
        store <- Resource.eval(IO(Backends.fromEnv()))
        // the server first, so /ready answers 503 while the store opens; on release the server drains first
        _ <- EmberServerBuilder
          .default[IO]
          .withHost(host"0.0.0.0")
          .withPort(port)
          .withShutdownTimeout(20.seconds)
          .withHttpApp(httpApp(settings, store, ready, log, tracing = tracing))
          .build
        _ <- storeResource(store)
        _ <- Resource.make(ready.set(true))(_ => ready.set(false))
        _ <- Resource.eval(log(s"""{"event":"started","service":"$ServiceName","port":${port.value}}"""))
      yield ()
    app.use(_ => IO.never).guarantee(IO(tracing.foreach(_.close())))

/** C11: an OpenTelemetry SDK exporting over OTLP/HTTP, and a middleware that wraps each request in a server span. */
object Tracing:
  def fromEnv(env: Map[String, String]): Option[OpenTelemetrySdk] =
    env.get("OTEL_EXPORTER_OTLP_ENDPOINT").filter(_.nonEmpty).map { endpoint =>
      val exporter = OtlpHttpSpanExporter.builder().setEndpoint(endpoint.stripSuffix("/") + "/v1/traces").build()
      val provider = SdkTracerProvider
        .builder()
        .setResource(
          OtelResource.getDefault
            .merge(OtelResource.create(Attributes.of(AttributeKey.stringKey("service.name"), Main.ServiceName)))
        )
        .addSpanProcessor(BatchSpanProcessor.builder(exporter).build())
        .build()
      OpenTelemetrySdk.builder().setTracerProvider(provider).build()
    }

  def middleware(otel: OpenTelemetrySdk, template: Request[IO] => String)(app: HttpApp[IO]): HttpApp[IO] =
    val tracer = otel.getTracer("golden-scala-http4s")
    Kleisli { (req: Request[IO]) =>
      val route = template(req)
      IO(
        tracer
          .spanBuilder(s"${req.method.name} $route")
          .setSpanKind(SpanKind.SERVER)
          .setAttribute("http.request.method", req.method.name)
          .setAttribute("http.route", route)
          .startSpan()
      )
        .bracket(span =>
          app(req).flatTap(res => IO(span.setAttribute("http.response.status_code", res.status.code.toLong)))
        )(span => IO(span.end()))
    }
