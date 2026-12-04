// The deep contract's /items, as the Tokamak client calls it (B270): the types, the v2 error envelope, and a client
// over an injected transport, so the tests hand it the recorded contract fixture instead of a network. The app's
// transport is the browser's fetch (GoldenTokamakApp). Callbacks, not async: the wasm tests run single-threaded in
// Node, and a callback transport needs no executor. It mirrors the frontends' TypeScript client.
import Foundation

public struct Item: Codable, Equatable {
  public let id: Int
  public let name: String
  public let tags: [String]

  public init(id: Int, name: String, tags: [String]) {
    self.id = id
    self.name = name
    self.tags = tags
  }
}

public struct ItemPage: Codable, Equatable {
  public let items: [Item]
  public let limit: Int
  public let offset: Int

  public init(items: [Item], limit: Int, offset: Int) {
    self.items = items
    self.limit = limit
    self.offset = offset
  }
}

/// The v2 error envelope (C3) as an error. A network failure or a non-envelope answer is one too, so a screen renders
/// every failure the same way.
public struct ApiError: Error, Equatable {
  public let status: Int
  public let code: String
  public let message: String
  public let requestId: String
  /// A 422's per-field messages, by field name.
  public let fields: [String: String]

  public init(status: Int, code: String, message: String, requestId: String = "", fields: [String: String] = [:]) {
    self.status = status
    self.code = code
    self.message = message
    self.requestId = requestId
    self.fields = fields
  }
}

public struct HTTPRequest {
  public let method: String
  public let url: String
  public let body: String?
}

public struct HTTPResponse {
  public let status: Int
  public let body: String

  public init(status: Int, body: String) {
    self.status = status
    self.body = body
  }
}

/// The request never got an answer (the service is down, or the network failed).
public struct TransportFailure: Error {
  public let message: String

  public init(message: String) { self.message = message }
}

/// The part of fetch the client uses.
public typealias Transport = (HTTPRequest, @escaping (Result<HTTPResponse, TransportFailure>) -> Void) -> Void

private struct Envelope: Decodable {
  struct Body: Decodable {
    struct Field: Decodable {
      let field: String
      let message: String
    }

    let code: String
    let message: String
    let request_id: String?
    let fields: [Field]?
  }

  let error: Body
}

/// The /items client. `base` is the deep-contract service's URL.
public struct ItemsAPI {
  public let base: String
  let transport: Transport

  public init(base: String, transport: @escaping Transport) {
    self.base = base
    self.transport = transport
  }

  public func list(limit: Int = 20, offset: Int = 0, _ done: @escaping (Result<ItemPage, ApiError>) -> Void) {
    call(HTTPRequest(method: "GET", url: "\(base)/items?limit=\(limit)&offset=\(offset)", body: nil), done)
  }

  public func get(_ id: String, _ done: @escaping (Result<Item, ApiError>) -> Void) {
    let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? id
    call(HTTPRequest(method: "GET", url: "\(base)/items/\(escaped)", body: nil), done)
  }

  public func create(name: String, tags: [String], _ done: @escaping (Result<Item, ApiError>) -> Void) {
    struct NewItem: Encodable {
      let name: String
      let tags: [String]
    }
    let body = String(decoding: try! JSONEncoder().encode(NewItem(name: name, tags: tags)), as: UTF8.self)
    call(HTTPRequest(method: "POST", url: "\(base)/items", body: body), done)
  }

  private func call<T: Decodable>(_ request: HTTPRequest, _ done: @escaping (Result<T, ApiError>) -> Void) {
    transport(request) { result in
      switch result {
      case .failure(let failure):
        done(.failure(ApiError(status: 0, code: "unavailable",
                               message: "the items service did not answer (\(failure.message))")))
      case .success(let response):
        done(Self.decode(response))
      }
    }
  }

  private static func decode<T: Decodable>(_ response: HTTPResponse) -> Result<T, ApiError> {
    let data = Data(response.body.utf8)
    if response.status < 400, let value = try? JSONDecoder().decode(T.self, from: data) { return .success(value) }
    if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
      let e = envelope.error
      return .failure(ApiError(status: response.status, code: e.code, message: e.message,
                               requestId: e.request_id ?? "",
                               fields: Dictionary((e.fields ?? []).map { ($0.field, $0.message) },
                                                  uniquingKeysWith: { first, _ in first })))
    }
    return .failure(ApiError(status: response.status, code: "unavailable",
                             message: "the items service answered \(response.status)"))
  }
}

/// "a, b ,c" -> ["a", "b", "c"]: the form's one tags field.
public func parseTags(_ text: String) -> [String] {
  text.split(separator: ",", omittingEmptySubsequences: false)
    .map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { !$0.isEmpty }
}
