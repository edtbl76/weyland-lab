// C11 tracing (Scala/http4s): with OTEL_EXPORTER_OTLP_ENDPOINT set, a request exports a server span over OTLP/HTTP to
// a receiver here; without it, tracing is off (Tracing.fromEnv is None and the middleware is not applied). The body is
// OTLP protobuf, whose strings are plain UTF-8, so the service name and the route are visible in it.
package golden

import cats.effect.{IO, Ref}
import com.sun.net.httpserver.HttpServer
import lab.weyland.golden.shared.{InMemoryItemStore, Settings}
import munit.CatsEffectSuite
import org.http4s.{Method, Request, Status}
import org.http4s.implicits.*

import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.util.concurrent.{CompletableFuture, TimeUnit}
import scala.jdk.CollectionConverters.*

class TracingTest extends CatsEffectSuite:

  test("C11: no endpoint is no tracing") {
    assertEquals(Tracing.fromEnv(Map.empty[String, String]), None)
  }

  test("C11: a request exports a server span over OTLP/HTTP") {
    val exported = CompletableFuture[String]()
    val receiver = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    receiver.createContext(
      "/v1/traces",
      ex => {
        exported.complete(String(ex.getRequestBody.readAllBytes(), StandardCharsets.ISO_8859_1))
        ex.sendResponseHeaders(200, -1)
        ex.close()
      }
    )
    receiver.start()
    val otel =
      Tracing.fromEnv(Map("OTEL_EXPORTER_OTLP_ENDPOINT" -> s"http://127.0.0.1:${receiver.getAddress.getPort}")).get
    val run =
      for
        ready <- Ref.of[IO, Boolean](true)
        http = Main.httpApp(
          Settings.fromEnv(Map.empty[String, String].asJava),
          InMemoryItemStore(),
          ready,
          _ => IO.unit,
          tracing = Some(otel)
        )
        res <- http.run(Request[IO](Method.GET, uri"/health"))
        _ <- IO.blocking(otel.getSdkTracerProvider.forceFlush().join(10, TimeUnit.SECONDS))
        body <- IO.blocking(exported.get(20, TimeUnit.SECONDS))
      yield
        assertEquals(res.status, Status.Ok)
        assert(body.contains("golden-scala-http4s"), "the span carries the service name")
        assert(body.contains("GET /health"), "a server span named for the route")
    run.guarantee(IO { otel.close(); receiver.stop(0) })
  }
