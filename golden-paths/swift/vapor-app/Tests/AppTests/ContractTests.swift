import Foundation
import XCTVapor

// Deep contract v2 (B268), in-process: the minimal contract and C1-C8, one test per row, through the REAL application
// (XCTVapor's app.test: Vapor's own responder chain, the golden middleware and the router), each test on a freshly
// built runtime (store, settings, metrics, captured log). The server run for real is ProcessTests.swift; C10 is a
// recorded skip for Vapor (its OpenAPI support is a plugin, not in the approved set), C11 is proven there.
@testable import App

/// Collects the log lines a runtime writes (several requests may log from NIO threads).
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }
    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

final class ContractTests: XCTestCase {
    private func withApp(
        env: [String: String] = [:], store: ItemStore = MemoryStore(),
        _ body: (Application, Runtime, Lines) async throws -> Void
    ) async throws {
        let lines = Lines()
        let runtime = Runtime(settings: try Settings.fromEnv(env), store: store, log: lines.add, testRoutes: true)
        try await runtime.open()
        let app = try await Application.make(.testing)
        do {
            try configureGolden(app, runtime: runtime)
            try await body(app, runtime, lines)
        } catch {
            try await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }

    private struct Reply {
        let status: Int
        let raw: String
        let headers: HTTPHeaders
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] }
        var error: [String: Any]? { json?["error"] as? [String: Any] }
        var code: String? { error?["code"] as? String }
        func names(_ field: String) -> Bool {
            ((error?["fields"] as? [[String: Any]]) ?? []).contains { $0["field"] as? String == field }
        }
    }

    private func call(
        _ app: Application, _ method: HTTPMethod, _ path: String, body: String = "",
        rid: String? = nil
    ) async throws -> Reply {
        var headers = HTTPHeaders()
        if let rid { headers.add(name: "X-Request-ID", value: rid) }
        var reply: Reply?
        try await app.test(
            method, path, headers: headers, body: ByteBuffer(string: body),
            afterResponse: { res async in
                reply = Reply(status: Int(res.status.code), raw: res.body.string, headers: res.headers)
            })
        return reply!
    }

    func testMinimalContract() async throws {
        try await withApp { app, _, _ in
            let health = try await call(app, .GET, "/health")
            XCTAssertEqual(health.status, 200)
            XCTAssertEqual(health.json?["status"] as? String, "ok")
            let hello = try await call(app, .GET, "/hello")
            XCTAssertEqual(hello.json?["service"] as? String, "golden-swift-vapor-app")
            XCTAssertEqual(hello.json?["message"] as? String, "hello, weyland")
            XCTAssertEqual(serviceName, "golden-swift-vapor-app")
            let metrics = try await call(app, .GET, "/metrics")
            XCTAssertTrue(metrics.raw.contains("\ngolden_hello_requests_total 1\n"), metrics.raw)
        }
    }

    func testC1CreateGetList() async throws {
        try await withApp { app, _, _ in
            let made = try await call(app, .POST, "/items", body: #"{"name":"widget","tags":["a"]}"#)
            XCTAssertEqual(made.status, 201)
            XCTAssertEqual(made.json?["id"] as? Int, 1)
            XCTAssertEqual(made.json?["name"] as? String, "widget")
            XCTAssertEqual(made.json?["tags"] as? [String], ["a"])
            let got = try await call(app, .GET, "/items/1")
            XCTAssertEqual(got.raw, made.raw)
            let list = try await call(app, .GET, "/items")
            XCTAssertEqual((list.json?["items"] as? [Any])?.count, 1)
            XCTAssertEqual(list.json?["limit"] as? Int, 20)
            XCTAssertEqual(list.json?["offset"] as? Int, 0)
        }
    }

    func testC1LimitAndOffset() async throws {
        try await withApp { app, _, _ in
            for n in ["a", "b", "c"] { _ = try await call(app, .POST, "/items", body: #"{"name":"\#(n)"}"#) }
            let page = try await call(app, .GET, "/items?limit=1&offset=1")
            let items = page.json?["items"] as? [[String: Any]] ?? []
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(items.first?["id"] as? Int, 2)
            XCTAssertEqual(items.first?["name"] as? String, "b")
            XCTAssertEqual(page.json?["limit"] as? Int, 1)
            XCTAssertEqual(page.json?["offset"] as? Int, 1)
            XCTAssertTrue(page.raw.contains(#""tags":[]"#), page.raw)
        }
    }

    func testC2InvalidBody() async throws {
        try await withApp { app, _, _ in
            let cases: [(String, String)] = [
                (#"{"name":""}"#, "name"), (#"{"name":"\#(String(repeating: "x", count: 65))"}"#, "name"),
                (#"{"tags":[]}"#, "name"), (#"{"name":"ok","tags":["1","2","3","4","5","6"]}"#, "tags"),
                (#"{"name":"ok","tags":[1]}"#, "tags"), (#"{"name":"ok","tags":"not-a-list"}"#, "tags"),
                (#"{"name":1}"#, "name"), ("[1]", "body"),
            ]
            for (body, field) in cases {
                let r = try await call(app, .POST, "/items", body: body)
                XCTAssertEqual(r.status, 422, body)
                XCTAssertEqual(r.code, "validation_failed", body)
                XCTAssertTrue(r.names(field), "\(body) -> \(r.raw)")
            }
            // 64 characters (code points), not UTF-8 bytes: a multi-byte name at the limit is valid
            let ok = try await call(
                app, .POST, "/items", body: #"{"name":"\#(String(repeating: "\u{e9}", count: 64))"}"#)
            XCTAssertEqual(ok.status, 201, ok.raw)
        }
    }

    func testC2InvalidQueryOrId() async throws {
        try await withApp { app, _, _ in
            for (path, field) in [
                ("/items?limit=0", "limit"), ("/items?limit=101", "limit"), ("/items?offset=-1", "offset"),
                ("/items?limit=x", "limit"), ("/items/abc", "id"), ("/items/0", "id"),
            ] {
                let r = try await call(app, .GET, path)
                XCTAssertEqual(r.status, 422, path)
                XCTAssertTrue(r.names(field), "\(path) -> \(r.raw)")
            }
        }
    }

    func testC2MalformedJSON() async throws {
        try await withApp { app, _, _ in
            let r = try await call(app, .POST, "/items", body: #"{"name":"#)
            XCTAssertEqual(r.status, 422)
            XCTAssertEqual(r.code, "validation_failed")
        }
    }

    func testC3UnknownIdIsEnvelope() async throws {
        try await withApp { app, _, _ in
            let r = try await call(app, .GET, "/items/999", rid: "rid-404")
            XCTAssertEqual(r.status, 404)
            XCTAssertEqual(r.code, "not_found")
            XCTAssertEqual(r.error?["message"] as? String, "item 999 not found")
            XCTAssertEqual(r.error?["request_id"] as? String, "rid-404")
            XCTAssertEqual(r.error?.count, 3, r.raw)
        }
    }

    func testC3UnknownRouteIsEnvelope() async throws {
        try await withApp { app, _, _ in
            let r = try await call(app, .GET, "/nope", rid: "rid-nope")
            XCTAssertEqual(r.status, 404)
            XCTAssertEqual(r.code, "not_found")
            XCTAssertEqual(r.error?["request_id"] as? String, "rid-nope")
        }
    }

    func testC3WrongMethodIsEnvelope() async throws {
        try await withApp { app, _, _ in
            let r = try await call(app, .DELETE, "/health", rid: "rid-method")
            XCTAssertTrue([404, 405].contains(r.status))
            XCTAssertEqual(r.error?["request_id"] as? String, "rid-method")
        }
    }

    func testC3UnhandledErrorHidesDetail() async throws {
        try await withApp { app, _, lines in
            let r = try await call(app, .GET, "/boom", rid: "rid-boom")
            XCTAssertEqual(r.status, 500)
            XCTAssertEqual(r.code, "internal")
            XCTAssertEqual(r.error?["request_id"] as? String, "rid-boom")
            XCTAssertFalse(r.raw.contains("secret detail"))
            XCTAssertTrue(lines.all.contains { $0.contains("secret detail") })
            let health = try await call(app, .GET, "/health")
            XCTAssertEqual(health.status, 200)
        }
    }

    func testC3StoreFailureIsA500() async throws {
        try await withApp(store: BrokenStore()) { app, _, lines in
            for (method, path, body) in [
                (HTTPMethod.POST, "/items", #"{"name":"x"}"#), (.GET, "/items/1", ""), (.GET, "/items", ""),
            ] {
                let r = try await call(app, method, path, body: body)
                XCTAssertEqual(r.status, 500, path)
                XCTAssertEqual(r.code, "internal", path)
                XCTAssertFalse(r.raw.contains("store detail"), path)
            }
            XCTAssertEqual(lines.all.filter { $0.contains("store detail") }.count, 3)
        }
    }

    func testC4RequestIdEchoedOrGenerated() async throws {
        try await withApp { app, _, _ in
            let echoed = try await call(app, .GET, "/health", rid: "abc-123")
            XCTAssertEqual(echoed.headers.first(name: "X-Request-ID"), "abc-123")
            let generated = try await call(app, .GET, "/health")
            let id = generated.headers.first(name: "X-Request-ID") ?? ""
            XCTAssertEqual(id.count, 32)
            XCTAssertTrue(id.allSatisfy { $0.isHexDigit && !$0.isUppercase }, id)
        }
    }

    func testC4OneAccessLine() async throws {
        try await withApp { app, _, lines in
            _ = try await call(app, .GET, "/items/42", rid: "log-rid")
            let mine = lines.all.filter { $0.contains(#""path":"/items/42""#) }
            XCTAssertEqual(mine.count, 1)
            let pattern =
                #"^\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+\}$"#
            XCTAssertNotNil(mine.first?.range(of: pattern, options: .regularExpression), mine.first ?? "")
        }
    }

    func testC5MetricsByTemplate() async throws {
        try await withApp { app, _, _ in
            _ = try await call(app, .GET, "/items/12345")
            let raw = try await call(app, .GET, "/metrics").raw
            XCTAssertTrue(raw.contains("\nhttp_requests_total{route=\"/items/{id}\",status=\"404\"} 1\n"), raw)
            XCTAssertTrue(raw.contains("\nhttp_request_duration_seconds_bucket{"), raw)
            XCTAssertFalse(raw.contains("route=\"/items/12345\""), raw)
        }
    }

    func testC6GreetingAndEmptyRefused() async throws {
        try await withApp(env: ["GOLDEN_GREETING": "hi there"]) { app, _, _ in
            let r = try await call(app, .GET, "/hello")
            XCTAssertEqual(r.json?["message"] as? String, "hi there")
        }
        XCTAssertThrowsError(try Settings.fromEnv(["GOLDEN_GREETING": " "])) { error in
            XCTAssertTrue("\(error)".contains(emptyGreeting), "\(error)")
        }
    }

    func testC6BackendThisBuildLacksIsRefused() {
        XCTAssertFalse(missingBackends().isEmpty)  // the image's build has no Postgres store: integration/ registers it
        XCTAssertThrowsError(try storeFromEnv(["GOLDEN_DATABASE_URL": "postgresql://x"])) { error in
            XCTAssertTrue("\(error)".contains(withoutBackends), "\(error)")
        }
    }

    func testC7InjectedStoreServes() async throws {
        let store = MemoryStore()
        _ = try await store.create(name: "pre-seeded", tags: ["di"])
        try await withApp(store: store) { app, _, _ in
            let r = try await call(app, .GET, "/items/1")
            XCTAssertEqual(r.json?["name"] as? String, "pre-seeded")
        }
    }

    func testC8ReadyThenDrainingThenClosed() async throws {
        let store = MemoryStore()
        try await withApp(store: store) { app, runtime, _ in
            let ready = try await call(app, .GET, "/ready")
            XCTAssertEqual(ready.status, 200)
            runtime.draining()
            let r = try await call(app, .GET, "/ready")
            XCTAssertEqual(r.status, 503)
            XCTAssertEqual(r.code, "not_ready")
            try await runtime.close()
            let closed = await store.isClosed
            XCTAssertTrue(closed)
        }
    }
}

/// A store whose every call fails (C3): the detail must reach the log, never the client.
struct BrokenStore: ItemStore {
    struct Failure: Error, CustomStringConvertible { var description: String { "store detail: connection reset" } }
    func open() async throws {}
    func close() async throws {}
    func create(name: String, tags: [String]) async throws -> Item { throw Failure() }
    func get(id: Int) async throws -> Item? { throw Failure() }
    func list(limit: Int, offset: Int) async throws -> [Item] { throw Failure() }
}
