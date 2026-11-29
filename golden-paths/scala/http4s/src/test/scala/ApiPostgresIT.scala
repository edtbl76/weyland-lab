// http4s's own integration test (B263): its HTTP API with REAL Postgres behind it, across a restart: the wiring from
// the routes through httpApp's store parameter (Backends.fromEnv: GOLDEN_DATABASE_URL selects Postgres) and the store
// Resource. Named *IT: only `sbt -Dintegration=true test` runs it.
package golden

import cats.effect.{IO, Ref}
import io.circe.parser.parse
import lab.weyland.golden.shared.{Backends, Settings}
import munit.CatsEffectSuite
import org.http4s.{Header, Method, Request, Status, Uri}
import org.http4s.implicits.*
import org.typelevel.ci.CIString

import scala.jdk.CollectionConverters.*

class ApiPostgresIT extends CatsEffectSuite:

  private def withApp[A](body: org.http4s.HttpApp[IO] => IO[A]): IO[A] =
    if sys.env.getOrElse("GOLDEN_DATABASE_URL", "").isBlank then
      IO.raiseError(IllegalStateException("integration tier: GOLDEN_DATABASE_URL is not set; refusing to run"))
    else
      Main.storeResource(Backends.fromEnv()).use { store =>
        Ref
          .of[IO, Boolean](true)
          .flatMap(ready =>
            body(Main.httpApp(Settings.fromEnv(Map.empty[String, String].asJava), store, ready, _ => IO.unit))
          )
      }

  private def call(app: org.http4s.HttpApp[IO], req: Request[IO]): IO[(Status, String)] =
    app.run(req).flatMap(r => r.as[String].map(r.status -> _))

  /** The CI Postgres is shared by every path's tests, so the item can be on any page: walk them. */
  private def listed(app: org.http4s.HttpApp[IO], id: Long, offset: Int = 0): IO[Boolean] =
    call(app, Request[IO](Method.GET, Uri.unsafeFromString(s"/items?limit=100&offset=$offset"))).flatMap { (_, body) =>
      val ids = parse(body).toOption
        .flatMap(_.hcursor.downField("items").as[List[io.circe.Json]].toOption)
        .getOrElse(Nil)
        .flatMap(_.hcursor.get[Long]("id").toOption)
      if ids.contains(id) then IO.pure(true)
      else if ids.size < 100 then IO.pure(false)
      else listed(app, id, offset + 100)
    }

  test("the HTTP API runs on Postgres and survives a restart") {
    val create = Request[IO](Method.POST, uri"/items")
      .withEntity("""{"name":"http4s-pg","tags":["x"]}""")
      .withHeaders(Header.Raw(CIString("Content-Type"), "application/json"))
    for
      made <- withApp { app =>
        for
          created <- call(app, create)
          _ = assertEquals(created._1, Status.Created, created._2)
          id = parse(created._2).toOption.flatMap(_.hcursor.get[Long]("id").toOption).get
          got <- call(app, Request[IO](Method.GET, Uri.unsafeFromString(s"/items/$id")))
          _ = assertEquals(got._2, created._2)
          isListed <- listed(app, id)
          _ = assert(isListed, s"item $id is in a page of GET /items")
          missing <- call(app, Request[IO](Method.GET, uri"/items/999999999"))
          _ = assertEquals(missing._1, Status.NotFound)
        yield id -> created._2
      }
      // a new process's view: the item was stored
      again <- withApp(app => call(app, Request[IO](Method.GET, Uri.unsafeFromString(s"/items/${made._1}"))))
    yield assertEquals(again._2, made._2)
  }
