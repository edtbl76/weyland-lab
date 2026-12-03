// The HTTP-side rules: the error envelope (C3), the request id and the access-log line (C4), the query and id rules
// (C2). A handler throws an ApiError; the middleware (App.swift) answers it. B268.
import Foundation
import Vapor

public struct FieldError: Codable, Sendable {
    public let field: String
    public let message: String
}

public struct ApiError: Error, Sendable {
    public let status: Int
    public let code: String
    public let message: String
    public var fields: [FieldError] = []
}

func invalid(_ fields: [FieldError]) -> ApiError {
    ApiError(status: 422, code: "validation_failed", message: "the request is invalid", fields: fields)
}
func notFound(_ message: String) -> ApiError { ApiError(status: 404, code: "not_found", message: message) }
func notReady() -> ApiError { ApiError(status: 503, code: "not_ready", message: "the service is starting") }
func internalError() -> ApiError { ApiError(status: 500, code: "internal", message: "internal error") }

private let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]  // sorted: Linux Foundation varies key order per call
    return e
}()

/// One JSON value as text ("/" not escaped: Foundation writes "\/" by default).
func jsonText<T: Encodable>(_ value: T) -> String {
    String(decoding: (try? encoder.encode(value)) ?? Data("null".utf8), as: UTF8.self)
}

func jsonResponse<T: Encodable>(_ status: Int, _ value: T) -> Response {
    var headers = HTTPHeaders()
    headers.contentType = .json
    return Response(
        status: HTTPResponseStatus(statusCode: status), headers: headers, body: .init(string: jsonText(value)))
}

private struct ErrorBody: Encodable {
    let code: String
    let message: String
    let requestId: String
    let fields: [FieldError]?
    enum CodingKeys: String, CodingKey {
        case code, message, fields
        case requestId = "request_id"
    }
}

/// C3's one error shape: {"error": {code, message, request_id[, fields]}}.
func envelope(_ e: ApiError, _ requestId: String) -> Response {
    jsonResponse(
        e.status,
        [
            "error": ErrorBody(
                code: e.code, message: e.message, requestId: requestId,
                fields: e.fields.isEmpty ? nil : e.fields)
        ])
}

/// The id to use: the one sent, or a new 32-hex one.
func requestId(_ sent: String?) -> String {
    if let sent, !sent.isEmpty { return sent }
    return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
}

/// C4's JSON access-log line, in the order every ecosystem writes it.
func accessLine(_ method: String, _ path: String, _ status: Int, _ rid: String, _ seconds: Double) -> String {
    "{\"method\":\(jsonText(method)),\"path\":\(jsonText(path)),\"status\":\(status),\"request_id\":\(jsonText(rid)),"
        + "\"duration_ms\":\(String(format: "%.3f", seconds * 1000))}"
}

/// C2's rule for a query parameter: the default when absent, else an Int in [low, high] or a 422 naming it.
func intParam(_ req: Request, _ name: String, _ fallback: Int, _ low: Int, _ high: Int) throws -> Int {
    guard let raw = req.query[String.self, at: name] else { return fallback }
    guard raw.range(of: #"^-?[0-9]{1,9}$"#, options: .regularExpression) != nil, let value = Int(raw) else {
        throw invalid([FieldError(field: name, message: "must be an integer")])
    }
    guard value >= low, value <= high else {
        throw invalid([FieldError(field: name, message: "must be between \(low) and \(high)")])
    }
    return value
}

/// C2's rule for the path id: a positive integer or a 422 naming it.
func itemId(_ raw: String?) throws -> Int {
    guard let raw, raw.range(of: #"^[0-9]{1,9}$"#, options: .regularExpression) != nil, let value = Int(raw), value >= 1
    else {
        throw invalid([FieldError(field: "id", message: "must be a positive integer")])
    }
    return value
}

/// C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field named.
func itemBody(_ raw: String) throws -> (name: String, tags: [String]) {
    let parsed: Any
    do {
        parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [.fragmentsAllowed])
    } catch {
        throw invalid([FieldError(field: "body", message: "malformed JSON")])
    }
    guard let body = parsed as? [String: Any] else {
        throw invalid([FieldError(field: "body", message: "must be a JSON object")])
    }
    var fields: [FieldError] = []
    let name = body["name"] as? String
    // characters are code points here, as in every other ecosystem (not UTF-8 bytes, not grapheme clusters)
    if name == nil || name!.unicodeScalars.isEmpty || name!.unicodeScalars.count > 64 {
        fields.append(FieldError(field: "name", message: "must be a string of 1-64 characters"))
    }
    var tags: [String] = []
    if let rawTags = body["tags"], !(rawTags is NSNull) {
        if let list = rawTags as? [Any], list.count <= 5, list.allSatisfy({ $0 is String }) {
            tags = list.compactMap { $0 as? String }
        } else {
            fields.append(FieldError(field: "tags", message: "must be a list of at most 5 strings"))
        }
    }
    if !fields.isEmpty { throw invalid(fields) }
    return (name!, tags)
}
