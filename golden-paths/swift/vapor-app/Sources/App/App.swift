// Golden path — Swift / Vapor (B164; deep contract v2, B268). Runnable, ephemeral, extendable. The minimal contract
// (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
// (docs/concepts/golden-path-capabilities.md), each row in Vapor's idiom:
//
//   C1 routing      Vapor's router: GET /items?limit&offset, GET /items/:id, POST /items
//   C2 validation   by hand over JSONSerialization (Validatable cannot tell a missing tags field from a wrong type
//                   the way every ecosystem's rules need); a bad body, query, id or JSON is a 422 naming the field
//   C3 errors       a route throws an ApiError; the golden middleware answers it (it replaces Vapor's ErrorMiddleware),
//                   and anything else as a 500 whose detail goes to the log; Vapor's no-route 404 becomes the envelope
//   C4 middleware   GoldenMiddleware (AsyncMiddleware), first in the chain: X-Request-ID + one JSON access-log line
//   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds by the matched route's template
//                   (req.route)                                                                       Metrics.swift
//   C6 config       Settings.fromEnv at startup: a bad value prints the reason and exits 1          Settings.swift
//   C7 DI           the Runtime the routes are built with: its store, settings and metrics          Runtime.swift
//   C8 lifecycle    the store opens before serving; SIGTERM: Vapor stops the server, the runtime goes not ready and
//                   waits until no request is in flight, then the store closes                       Server.swift
//   C9 tests        XCTVapor in-process, and the built Run binary for real
//   C10 OpenAPI     skipped: Vapor's OpenAPI support is a plugin, not in the approved set
//   C11 tracing     swift-otel over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set                 Tracing.swift
//
// Postgres (the integration tier) is integration/, a package of its own (this one + PostgresNIO) that registers its
// store: Swift has no optional dependencies, so the image's build carries no Postgres client at all.
import Foundation
import Tracing
import Vapor

private struct ItemList: Encodable {
    let items: [Item]
    let limit: Int
    let offset: Int
}

/// The matched route as every ecosystem labels it ("/items/{id}", not Vapor's "items/:id").
private func template(_ route: Route?) -> String? {
    guard let route else { return nil }
    return "/"
        + route.path.map { component -> String in
            if case .parameter(let name) = component { return "{\(name)}" }
            return component.description
        }.joined(separator: "/")
}

/// C3 + C4 + C5 + C11 around every request, and the in-flight count C8's drain waits on.
struct GoldenMiddleware: AsyncMiddleware {
    let runtime: Runtime

    func respond(to req: Request, chainingTo next: AsyncResponder) async throws -> Response {
        let started = DispatchTime.now()
        let rid = requestId(req.headers.first(name: "X-Request-ID"))
        runtime.enter()
        defer { runtime.leave() }
        let span = startSpan(req.method.rawValue, ofKind: .server)
        var response: Response
        do {
            response = try await next.respond(to: req)
        } catch let e as ApiError {
            response = envelope(e, rid)
        } catch let e as AbortError where e.status == .notFound {
            response = envelope(notFound("no route for \(req.method.rawValue) \(req.url.path)"), rid)
        } catch let e as AbortError {
            response = envelope(ApiError(status: Int(e.status.code), code: "http_error", message: e.reason), rid)
        } catch {
            runtime.log(jsonText(["event": "unhandled_error", "request_id": rid, "error": "\(error)"]))
            response = envelope(internalError(), rid)
        }
        response.headers.replaceOrAdd(name: "X-Request-ID", value: rid)
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
        let route = template(req.route) ?? "unmatched"
        let status = Int(response.status.code)
        runtime.metrics.observe(route: route, status: status, seconds: seconds)
        runtime.log(accessLine(req.method.rawValue, req.url.path, status, rid, seconds))
        span.operationName = "\(req.method.rawValue) \(route)"
        span.attributes["http.request.method"] = req.method.rawValue
        span.attributes["http.route"] = route
        span.attributes["http.response.status_code"] = status
        if status >= 500 { span.setStatus(SpanStatus(code: .error)) }
        span.end()
        return response
    }
}

/// The middleware and the routes on an Application, built with the runtime they serve (C7).
public func configureGolden(_ app: Application, runtime: Runtime) throws {
    app.middleware = .init()  // Vapor's ErrorMiddleware would render its own error shape
    app.middleware.use(GoldenMiddleware(runtime: runtime))

    app.get("health") { _ in jsonResponse(200, ["status": "ok"]) }
    app.get("ready") { _ -> Response in
        guard runtime.ready else { throw notReady() }
        return jsonResponse(200, ["status": "ready"])
    }
    app.get("hello") { _ -> Response in
        runtime.metrics.hitHello()
        return jsonResponse(200, ["service": serviceName, "message": runtime.settings.greeting])
    }
    app.get("metrics") { _ -> Response in
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: "text/plain; version=0.0.4; charset=utf-8")
        return Response(status: .ok, headers: headers, body: .init(string: runtime.metrics.render()))
    }
    app.get("items") { req async throws -> Response in
        let limit = try intParam(req, "limit", 20, 1, 100)
        let offset = try intParam(req, "offset", 0, 0, Int(Int32.max))
        return jsonResponse(
            200,
            ItemList(
                items: try await runtime.store.list(limit: limit, offset: offset),
                limit: limit, offset: offset))
    }
    app.post("items") { req async throws -> Response in
        let body = try itemBody(req.body.string ?? "")
        return jsonResponse(201, try await runtime.store.create(name: body.name, tags: body.tags))
    }
    app.get("items", ":id") { req async throws -> Response in
        let id = try itemId(req.parameters.get("id"))
        guard let found = try await runtime.store.get(id: id) else { throw notFound("item \(id) not found") }
        return jsonResponse(200, found)
    }
    // the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request
    app.get("boom") { req -> Response in
        guard runtime.testRoutes else { throw notFound("no route for GET /boom") }
        struct Boom: Error, CustomStringConvertible { var description: String { "secret detail" } }
        throw Boom()
    }
    app.get("slow") { _ async throws -> Response in
        guard runtime.testRoutes else { throw notFound("no route for GET /slow") }
        let gate = ProcessInfo.processInfo.environment["GOLDEN_SLOW_GATE"] ?? "/tmp"
        FileManager.default.createFile(atPath: gate + "/entered", contents: nil)
        while !FileManager.default.fileExists(atPath: gate + "/release") {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return jsonResponse(200, ["done": true])
    }
}
