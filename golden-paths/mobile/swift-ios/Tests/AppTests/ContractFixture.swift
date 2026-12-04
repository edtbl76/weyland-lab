// TEST SUPPORT (B270): a transport that answers from the recorded CONTRACT FIXTURE (contract/items.json, recorded from
// the python/fastapi reference and synced from the frontends' shared contract). It stands in for the backend: what the
// deep contract answers, never backend coverage.
import Foundation
@testable import Items

private let fixtureURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("contract/items.json")

/// The recorded answers, by name: list, list_empty, item, create, not_found, invalid_body, invalid_query, ...
let recorded: [String: (status: Int, body: Data)] = {
    let root = try! JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
    var out: [String: (status: Int, body: Data)] = [:]
    for (name, value) in root["responses"] as! [String: Any] {
        let r = value as! [String: Any]
        out[name] = (r["status"] as! Int, try! JSONSerialization.data(withJSONObject: r["body"]!))
    }
    return out
}()

/// A recorded 422's field messages, by field.
func recordedFieldMessages(_ name: String) throws -> [String: String] {
    let root = try JSONSerialization.jsonObject(with: recorded[name]!.body) as! [String: Any]
    let fields = (root["error"] as! [String: Any])["fields"] as! [[String: String]]
    return Dictionary(uniqueKeysWithValues: fields.map { ($0["field"]!, $0["message"]!) })
}

/// A transport over the fixture. Routes: GET /items (list, list_empty, or failList), GET /items/1 (item), any other id
/// (not_found), POST /items (create; invalid_body when the tags break the contract's limit of five). Records every
/// call. With `hold`, answers wait for `release()`, so a test can look at the loading state.
@MainActor
final class FixtureTransport {
    let empty: Bool
    let failList: String?
    let down: Bool
    var hold: Bool
    private(set) var calls: [HTTPRequest] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    init(empty: Bool = false, failList: String? = nil, down: Bool = false, hold: Bool = false) {
        self.empty = empty
        self.failList = failList
        self.down = down
        self.hold = hold
    }

    /// The fixture as a client's transport (a main-actor class is Sendable, so the closure is too).
    nonisolated var transport: Transport { { [self] request in try await self.send(request) } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        calls.append(request)
        if hold { await withCheckedContinuation { held.append($0) } }
        if down { throw URLError(.cannotConnectToHost) }
        let path = URLComponents(string: request.url)?.path ?? ""
        let name: String
        if request.method == "POST" && path == "/items" {
            let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as! [String: Any]
            name = (body["tags"] as! [String]).count > 5 ? "invalid_body" : "create"
        } else if path == "/items" {
            name = failList ?? (empty ? "list_empty" : "list")
        } else {
            name = path == "/items/1" ? "item" : "not_found"
        }
        return HTTPResponse(status: recorded[name]!.status, body: recorded[name]!.body)
    }

    /// Waits until a request is being held.
    func waitForCall() async {
        while held.isEmpty { await Task.yield() }
    }

    func release() {
        let pending = held
        held = []
        pending.forEach { $0.resume() }
    }
}
