// TEST SUPPORT (B270): a transport that answers from the recorded CONTRACT FIXTURE (contract/items.json, recorded from
// the python/fastapi reference and synced from the frontends' shared contract). It stands in for the backend in the
// tests: what the deep contract answers, never backend coverage. The tests run as wasm in Node (carton test), whose
// WASI has no file access, so the fixture is read through Node's own fs.
import Foundation
import JavaScriptKit
@testable import GoldenTokamakUI

struct Recorded {
  let status: Int
  let body: String
}

/// The recorded answers, by name: list, list_empty, item, create, not_found, invalid_body, invalid_query, ...
let recorded: [String: Recorded] = {
  let fs = JSObject.global.require.function!("fs").object!
  let text = fs.readFileSync!("contract/items.json", "utf8").string!
  let root = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
  var out: [String: Recorded] = [:]
  for (name, value) in root["responses"] as! [String: Any] {
    let r = value as! [String: Any]
    let body = try! JSONSerialization.data(withJSONObject: r["body"]!, options: [.sortedKeys])
    out[name] = Recorded(status: r["status"] as! Int, body: String(decoding: body, as: UTF8.self))
  }
  return out
}()

/// The field messages a recorded 422 carries, in order.
func recordedFieldMessages(_ name: String) -> [String] {
  let root = try! JSONSerialization.jsonObject(with: Data(recorded[name]!.body.utf8)) as! [String: Any]
  let fields = (root["error"] as! [String: Any])["fields"] as! [[String: Any]]
  return fields.map { $0["message"] as! String }
}

/// A transport over the fixture. Routes: GET /items (list, list_empty, or failList), GET /items/1 (item), any other
/// id (not_found), POST /items (create; invalid_body when the tags break the contract's limit of five). Records every
/// call. With `hold`, answers wait until `release()`, so a test can look at the loading state.
final class FixtureTransport {
  var empty = false
  var failList: String?
  var down = false
  var hold = false
  private(set) var calls: [HTTPRequest] = []
  private var held: [() -> Void] = []

  init(empty: Bool = false, failList: String? = nil, down: Bool = false, hold: Bool = false) {
    self.empty = empty
    self.failList = failList
    self.down = down
    self.hold = hold
  }

  var transport: Transport {
    { [self] request, done in
      calls.append(request)
      let answer = { done(self.answer(request)) }
      if hold { held.append(answer) } else { answer() }
    }
  }

  func release() {
    let pending = held
    held = []
    pending.forEach { $0() }
  }

  private func answer(_ request: HTTPRequest) -> Result<HTTPResponse, TransportFailure> {
    if down { return .failure(TransportFailure(message: "Failed to fetch")) }
    var rest = Substring(request.url)
    if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...].drop(while: { $0 != "/" }) }
    let path = String(rest.split(separator: "?", omittingEmptySubsequences: false).first ?? "")
    let name: String
    if request.method == "POST" && path == "/items" {
      let body = try! JSONSerialization.jsonObject(with: Data((request.body ?? "{}").utf8)) as! [String: Any]
      name = (body["tags"] as! [String]).count > 5 ? "invalid_body" : "create"
    } else if path == "/items" {
      name = failList ?? (empty ? "list_empty" : "list")
    } else {
      name = path == "/items/1" ? "item" : "not_found"
    }
    let r = recorded[name]!
    return .success(HTTPResponse(status: r.status, body: r.body))
  }
}
