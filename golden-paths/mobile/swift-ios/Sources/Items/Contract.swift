// The deep contract's /items, as the iOS client calls it (B270) — Foundation ONLY, so it builds and tests on Linux.
// The types, the v2 error envelope, and a client over an injected async transport: the app's is URLSession, the
// tests' is the recorded contract fixture. It mirrors the frontends' TypeScript client.
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct Item: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let tags: [String]

    public init(id: Int, name: String, tags: [String]) {
        self.id = id
        self.name = name
        self.tags = tags
    }
}

public struct ItemPage: Codable, Equatable, Sendable {
    public let items: [Item]
    public let limit: Int
    public let offset: Int
}

/// The v2 error envelope (C3) as an error. A network failure or a non-envelope answer is one too, so a screen renders
/// every failure the same way.
public struct ApiError: Error, Equatable, Sendable {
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

    /// The line under the message: the code, and the request id to quote when asking about it.
    public var detail: String { requestId.isEmpty ? code : "\(code) · request \(requestId)" }
}

public struct HTTPRequest: Sendable {
    public let method: String
    public let url: String
    public let body: Data?
}

public struct HTTPResponse: Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

/// Sends a request and returns the answer; throws when no answer came.
public typealias Transport = @Sendable (HTTPRequest) async throws -> HTTPResponse

/// URLSession as the transport: the app's.
public func urlSessionTransport(_ session: URLSession = .shared) -> Transport {
    { request in
        guard let url = URL(string: request.url) else { throw URLError(.badURL) }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        if let body = request.body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
            urlRequest.httpBody = body
        }
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return HTTPResponse(status: http.statusCode, body: data)
    }
}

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
public struct ItemsAPI: Sendable {
    public let base: String
    let transport: Transport

    public init(base: String, transport: @escaping Transport) {
        self.base = base
        self.transport = transport
    }

    public func list(limit: Int = 20, offset: Int = 0) async throws -> ItemPage {
        try await call(HTTPRequest(method: "GET", url: "\(base)/items?limit=\(limit)&offset=\(offset)", body: nil))
    }

    public func get(_ id: Int) async throws -> Item {
        try await call(HTTPRequest(method: "GET", url: "\(base)/items/\(id)", body: nil))
    }

    public func create(name: String, tags: [String]) async throws -> Item {
        struct NewItem: Encodable {
            let name: String
            let tags: [String]
        }
        let body = try JSONEncoder().encode(NewItem(name: name, tags: tags))
        return try await call(HTTPRequest(method: "POST", url: "\(base)/items", body: body))
    }

    private func call<T: Decodable>(_ request: HTTPRequest) async throws -> T {
        let response: HTTPResponse
        do {
            response = try await transport(request)
        } catch {
            throw ApiError(status: 0, code: "unavailable", message: "the items service did not answer (\(error))")
        }
        if response.status < 400, let value = try? JSONDecoder().decode(T.self, from: response.body) { return value }
        if let e = try? JSONDecoder().decode(Envelope.self, from: response.body).error {
            var fields: [String: String] = [:]
            for f in e.fields ?? [] where fields[f.field] == nil { fields[f.field] = f.message }
            throw ApiError(status: response.status, code: e.code, message: e.message, requestId: e.request_id ?? "",
                           fields: fields)
        }
        throw ApiError(status: response.status, code: "unavailable",
                       message: "the items service answered \(response.status)")
    }
}

/// "a, b ,c" -> ["a", "b", "c"]: the form's one tags field.
public func parseTags(_ text: String) -> [String] {
    text.split(separator: ",", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
}
