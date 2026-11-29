// Golden-path contract tests (Scala/http4s): the minimal contract and deep contract v2 (C1-C9), one test per row,
// driving the REAL HttpApp in-process (no server). C11 is TracingTest; C10 (OpenAPI) is skipped for http4s: no native
// document (docs/concepts/golden-path-capabilities.md).
package golden

import cats.effect.IO
import cats.effect.Ref
import cats.syntax.all.*
import lab.weyland.golden.shared.{InMemoryItemStore, Settings}
import munit.CatsEffectSuite
import org.http4s.{Header, Headers, Method, Request, Status, Uri}
import org.http4s.implicits.*
import org.typelevel.ci.CIString

import scala.collection.mutable.ListBuffer
import scala.jdk.CollectionConverters.*

class ContractTest extends CatsEffectSuite:

  final case class Answer(status: Status, body: String, requestId: Option[String])

  /** A fresh app (its own store and log) per test; `ready` is open, as after startup. */
  private def app(
      store: InMemoryItemStore = InMemoryItemStore(),
      settings: Settings = Settings.fromEnv(Map.empty[String, String].asJava)
  ): IO[(Request[IO] => IO[Answer], ListBuffer[String], Ref[IO, Boolean])] =
    for ready <- Ref.of[IO, Boolean](true)
    yield
      val lines = ListBuffer.empty[String]
      val http = Main.httpApp(settings, store, ready, line => IO(lines += line).void, testRoutes = true)
      val run = (req: Request[IO]) =>
        http
          .run(req)
          .flatMap(r =>
            r.as[String].map(b => Answer(r.status, b, r.headers.get(CIString("X-Request-ID")).map(_.head.value)))
          )
      (run, lines, ready)

  private def get(path: Uri, rid: Option[String] = None) =
    Request[IO](Method.GET, path, headers = Headers(rid.toList.map(Header.Raw(CIString("X-Request-ID"), _))))
  private def post(json: String) =
    Request[IO](Method.POST, uri"/items")
      .withEntity(json)
      .withHeaders(Header.Raw(CIString("Content-Type"), "application/json"))

  // ── the minimal contract ─────────────────────────────────────────────────────────────────────────────────────
  test("health is ok") {
    app().flatMap((run, _, _) =>
      run(get(uri"/health")).map(a => assertEquals((a.status, a.body), (Status.Ok, """{"status":"ok"}""")))
    )
  }

  test("hello returns the known payload") {
    app().flatMap((run, _, _) =>
      run(get(uri"/hello")).map(a =>
        assertEquals(a.body, """{"service":"golden-scala-http4s","message":"hello, weyland"}""")
      )
    )
  }

  test("metrics exposes prometheus") {
    app().flatMap((run, _, _) =>
      run(get(uri"/hello")) *> run(get(uri"/metrics")).map(a => assert(a.body.contains("golden_hello_requests")))
    )
  }

  // ── C1 routing ───────────────────────────────────────────────────────────────────────────────────────────────
  test("C1: create, get and list items") {
    app().flatMap { (run, _, _) =>
      for
        made <- run(post("""{"name":"widget","tags":["a"]}"""))
        got <- run(get(uri"/items/1"))
        page <- run(get(uri"/items"))
      yield
        assertEquals(made.status, Status.Created)
        assertEquals(made.body, """{"id":1,"name":"widget","tags":["a"]}""")
        assertEquals(got.body, made.body)
        assertEquals(page.body, """{"items":[{"id":1,"name":"widget","tags":["a"]}],"limit":20,"offset":0}""")
    }
  }

  test("C1: limit and offset page the list") {
    app().flatMap { (run, _, _) =>
      List("a", "b", "c").traverse_(n => run(post(s"""{"name":"$n"}"""))) *>
        run(get(uri"/items?limit=1&offset=1")).map(a =>
          assertEquals(a.body, """{"items":[{"id":2,"name":"b","tags":[]}],"limit":1,"offset":1}""")
        )
    }
  }

  // ── C2 validation ────────────────────────────────────────────────────────────────────────────────────────────
  for (body, field) <- List(
      """{"name":""}""" -> "name",
      s"""{"name":"${"x" * 65}"}""" -> "name",
      """{"tags":[]}""" -> "name",
      """{"name":"ok","tags":["1","2","3","4","5","6"]}""" -> "tags",
      """{"name":"ok","tags":[1]}""" -> "tags",
      """{"name":"ok","tags":"not-a-list"}""" -> "tags"
    )
  do
    test(s"C2: an invalid body $body is 422 naming $field") {
      app().flatMap((run, _, _) =>
        run(post(body)).map { a =>
          assertEquals(a.status, Status.UnprocessableEntity, a.body)
          assert(a.body.contains(""""code":"validation_failed""""), a.body)
          assert(a.body.contains(s""""field":"$field""""), a.body)
        }
      )
    }

  for (query, field) <- List(
      "limit=0" -> "limit",
      "limit=101" -> "limit",
      "offset=-1" -> "offset",
      "limit=x" -> "limit"
    )
  do
    test(s"C2: an invalid query $query is 422") {
      app().flatMap((run, _, _) =>
        run(get(Uri.unsafeFromString(s"/items?$query"))).map { a =>
          assertEquals(a.status, Status.UnprocessableEntity, a.body)
          assert(a.body.contains(s""""field":"$field""""), a.body)
        }
      )
    }

  test("C2: a non-integer id is 422") {
    app().flatMap((run, _, _) =>
      run(get(uri"/items/abc")).map(a =>
        assert(a.status == Status.UnprocessableEntity && a.body.contains(""""field":"id""""), a.body)
      )
    )
  }

  test("C2: malformed JSON is 422") {
    app().flatMap((run, _, _) =>
      run(post("""{"name":""")).map(a =>
        assert(a.status == Status.UnprocessableEntity && a.body.contains("validation_failed"), a.body)
      )
    )
  }

  // ── C3 structured errors ─────────────────────────────────────────────────────────────────────────────────────
  test("C3: an unknown id is a 404 envelope carrying the request id") {
    app().flatMap((run, _, _) =>
      run(get(uri"/items/999", Some("rid-404"))).map { a =>
        assertEquals(a.status, Status.NotFound)
        assertEquals(a.body, """{"error":{"code":"not_found","message":"item 999 not found","request_id":"rid-404"}}""")
      }
    )
  }

  test("C3: an unknown route is a 404 envelope") {
    app().flatMap((run, _, _) =>
      run(get(uri"/nope", Some("rid-nope"))).map(a =>
        assert(
          a.status == Status.NotFound && a.body.contains(""""code":"not_found"""") && a.body.contains("rid-nope"),
          a.body
        )
      )
    )
  }

  test("C3: an unhandled exception is a 500 envelope that hides the detail") {
    app().flatMap { (run, lines, _) =>
      run(get(uri"/boom")).map { a =>
        assertEquals(a.status, Status.InternalServerError)
        assert(a.body.contains(""""code":"internal"""") && a.body.contains(""""message":"internal error""""), a.body)
        assert(!a.body.contains("secret detail"))
        assert(lines.mkString("\n").contains("secret detail"), "the detail goes to the log")
      }
    }
  }

  // ── C4 middleware ────────────────────────────────────────────────────────────────────────────────────────────
  test("C4: X-Request-ID is echoed when sent, generated when absent") {
    app().flatMap((run, _, _) =>
      for
        echoed <- run(get(uri"/health", Some("abc-123")))
        generated <- run(get(uri"/health"))
      yield
        assertEquals(echoed.requestId, Some("abc-123"))
        assert(generated.requestId.exists(_.matches("[0-9a-f]{32}")), generated.requestId.toString)
    )
  }

  test("C4: one JSON access-log line per request") {
    app().flatMap { (run, lines, _) =>
      run(get(uri"/items/42", Some("log-rid"))).map { _ =>
        val mine = lines.filter(_.contains(""""path":"/items/42"""")).toList
        assertEquals(mine.size, 1, mine.toString)
        assert(
          mine.head.matches(
            """\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+}"""
          ),
          mine.head
        )
      }
    }
  }

  // ── C5 metrics ───────────────────────────────────────────────────────────────────────────────────────────────
  test("C5: per-route request counter and latency histogram, by route template") {
    app().flatMap((run, _, _) =>
      run(get(uri"/items/12345")) *> run(get(uri"/metrics")).map { a =>
        assert(
          a.body.matches("""(?s).*http_requests_total\{[^}]*route="/items/\{id}"[^}]*status="404"[^}]*} [1-9].*"""),
          a.body
        )
        assert(a.body.contains("http_request_duration_seconds_bucket{"), "a latency histogram")
        assert(!a.body.contains("""route="/items/12345""""), "the template, never the raw path")
      }
    )
  }

  // ── C6 config ────────────────────────────────────────────────────────────────────────────────────────────────
  test("C6: GOLDEN_GREETING shapes /hello; an empty one fails startup") {
    val e = intercept[IllegalArgumentException](Settings.fromEnv(Map("GOLDEN_GREETING" -> " ").asJava))
    assertEquals(e.getMessage, "GOLDEN_GREETING must not be empty")
    app(settings = Settings.fromEnv(Map("GOLDEN_GREETING" -> "hi there").asJava)).flatMap((run, _, _) =>
      run(get(uri"/hello")).map(a => assert(a.body.contains("hi there")))
    )
  }

  // ── C7 DI ────────────────────────────────────────────────────────────────────────────────────────────────────
  test("C7: the injected store serves the routes") {
    val store = InMemoryItemStore()
    store.create("pre-seeded", List("di").asJava)
    app(store = store).flatMap((run, _, _) =>
      run(get(uri"/items/1")).map(a => assert(a.body.contains(""""name":"pre-seeded"""")))
    )
  }

  // ── C8 lifecycle ─────────────────────────────────────────────────────────────────────────────────────────────
  test("C8: /ready is 503 until the store is open (readiness), then 200") {
    app().flatMap { (run, _, ready) =>
      for
        open <- run(get(uri"/ready"))
        _ <- ready.set(false)
        starting <- run(get(uri"/ready"))
      yield
        assertEquals(open.status, Status.Ok)
        assertEquals(starting.status, Status.ServiceUnavailable)
        assert(starting.body.contains(""""code":"not_ready""""))
    }
  }

  test("C8: the store's Resource opens it and closes it when released") {
    val store = InMemoryItemStore()
    Main.storeResource(store).use(_ => IO(assert(!store.isClosed))) *> IO(assert(store.isClosed))
  }
