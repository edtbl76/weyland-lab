// The navigation and the state idiom (Observation's @Observable, as SwiftUI binds to it) — Foundation and Observation
// only, so they build and test on Linux: the NavigationStack's path, a request's loading, ready and failed states for
// the list and for one item, and the create form's model. The SwiftUI screens (Sources/App) are a skin over these.
import Foundation
import Observation

/// A screen on the navigation stack.
public enum Route: Hashable, Sendable {
    case items
    case item(Int)

    /// A deep link's path: /items, /items/<id>; nil for anything else.
    public init?(path: String) {
        let parts = path.split(separator: "/").map(String.init)
        switch parts.count {
        case 1 where parts[0] == "items": self = .items
        case 2 where parts[0] == "items": guard let id = Int(parts[1]) else { return nil }; self = .item(id)
        default: return nil
        }
    }
}

/// The NavigationStack's path, Home at its root.
@MainActor @Observable
public final class Router {
    public var path: [Route] = []

    public init() {}

    public func open(_ route: Route) { path.append(route) }

    public func back() { _ = path.popLast() }
}

/// One request's state.
public enum Loadable<T: Equatable>: Equatable {
    case loading
    case ready(T)
    case failed(ApiError)

    public var value: T? { if case .ready(let value) = self { value } else { nil } }
    public var error: ApiError? { if case .failed(let error) = self { error } else { nil } }
}

/// Any failure as the envelope a screen renders (the client throws only ApiError; anything else is unexpected).
func asApiError(_ error: Error) -> ApiError {
    error as? ApiError ?? ApiError(status: 0, code: "unexpected", message: "\(error)")
}

/// Runs a call into a state; its failure is the failed state.
private func load<T>(_ call: () async throws -> T) async -> Loadable<T> {
    do { return .ready(try await call()) } catch { return .failed(asApiError(error)) }
}

/// The list of items.
@MainActor @Observable
public final class ItemsModel {
    public private(set) var state: Loadable<ItemPage> = .loading
    let api: ItemsAPI

    public init(api: ItemsAPI) { self.api = api }

    public var isEmpty: Bool { state.value?.items.isEmpty ?? false }

    public func load() async {
        state = .loading
        state = await Items.load { try await api.list() }
    }
}

/// One item, by the id its route carries.
@MainActor @Observable
public final class ItemModel {
    public private(set) var state: Loadable<Item> = .loading
    let api: ItemsAPI
    public let id: Int

    public init(api: ItemsAPI, id: Int) {
        self.api = api
        self.id = id
    }

    public func load() async {
        state = .loading
        state = await Items.load { try await api.get(id) }
    }
}

/// The create-item form: its own validation catches what the client can know (a name is required); the backend
/// validates the rest, and a 422's field errors show beside their fields.
@MainActor @Observable
public final class CreateItemModel {
    public var name = ""
    public var tags = ""
    public private(set) var nameError: String?
    public private(set) var tagsError: String?
    public private(set) var error: ApiError?
    public private(set) var saving = false
    let api: ItemsAPI

    public init(api: ItemsAPI) { self.api = api }

    /// Sends the form; the created item, or nil with the errors set.
    public func submit() async -> Item? {
        error = nil
        tagsError = nil
        nameError = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Name is required" : nil
        guard nameError == nil else { return nil }
        saving = true
        defer { saving = false }
        do {
            return try await api.create(name: name, tags: parseTags(tags))
        } catch {
            let failure = asApiError(error)
            self.error = failure
            nameError = failure.fields["name"]
            tagsError = failure.fields["tags"]
            return nil
        }
    }
}
