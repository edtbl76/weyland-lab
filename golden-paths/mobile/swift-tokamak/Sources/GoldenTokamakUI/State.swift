// The routing and the state idiom (ObservableObject stores, as SwiftUI's): the hash route, a request's loading,
// ready and failed states for the list and for one item, and the create form's model. B270.
import TokamakShim

/// The screens, addressed by the URL hash: #/, #/items, #/items/<id>.
public enum Route: Equatable {
  case home
  case items
  case item(String)
  case notFound(String)

  public init(hash: String) {
    let path = hash.hasPrefix("#") ? String(hash.dropFirst()) : hash
    let parts = path.split(separator: "/").map(String.init)
    switch parts.count {
    case 0: self = .home
    case 1 where parts[0] == "items": self = .items
    case 2 where parts[0] == "items": self = .item(parts[1])
    default: self = .notFound(path)
    }
  }

  public var hash: String {
    switch self {
    case .home: return "#/"
    case .items: return "#/items"
    case .item(let id): return "#/items/\(id)"
    case .notFound(let path): return "#\(path)"
    }
  }
}

/// The current route. `go` moves it and tells the host (the app sets location.hash, so the browser's back works).
public final class Router: ObservableObject {
  @Published public var route: Route
  let onNavigate: (String) -> Void

  public init(route: Route = .home, onNavigate: @escaping (String) -> Void = { _ in }) {
    self.route = route
    self.onNavigate = onNavigate
  }

  public func go(_ route: Route) {
    self.route = route
    onNavigate(route.hash)
  }
}

/// One request's state.
public enum Loadable<T> {
  case loading
  case ready(T)
  case failed(ApiError)
}

/// The list of items.
public final class ItemsStore: ObservableObject {
  @Published public private(set) var state: Loadable<ItemPage> = .loading
  let api: ItemsAPI

  public init(api: ItemsAPI) { self.api = api }

  public func load() {
    state = .loading
    api.list { [weak self] result in
      self?.state = result.map(Loadable.ready).get(or: Loadable.failed)
    }
  }
}

/// One item, by the id its route carries.
public final class ItemStore: ObservableObject {
  @Published public private(set) var state: Loadable<Item> = .loading
  let api: ItemsAPI
  public let id: String

  public init(api: ItemsAPI, id: String) {
    self.api = api
    self.id = id
  }

  public func load() {
    state = .loading
    api.get(id) { [weak self] result in
      self?.state = result.map(Loadable.ready).get(or: Loadable.failed)
    }
  }
}

/// The create-item form: its own validation catches what the client can know (a name is required); the backend
/// validates the rest, and a 422's field errors show beside their fields. On success it hands back the new item.
public final class CreateItemModel: ObservableObject {
  @Published public var name = ""
  @Published public var tags = ""
  @Published public private(set) var nameError: String?
  @Published public private(set) var tagsError: String?
  @Published public private(set) var error: ApiError?
  @Published public private(set) var saving = false
  let api: ItemsAPI
  let onCreated: (Item) -> Void

  public init(api: ItemsAPI, onCreated: @escaping (Item) -> Void) {
    self.api = api
    self.onCreated = onCreated
  }

  public func submit() {
    error = nil
    tagsError = nil
    nameError = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Name is required" : nil
    guard nameError == nil else { return }
    saving = true
    api.create(name: name, tags: parseTags(tags)) { [weak self] result in
      guard let self else { return }
      self.saving = false
      switch result {
      case .success(let item):
        self.onCreated(item)
      case .failure(let error):
        self.error = error
        self.nameError = error.fields["name"]
        self.tagsError = error.fields["tags"]
      }
    }
  }
}

extension Result {
  /// The success value, or the failure turned into one.
  func get(or recover: (Failure) -> Success) -> Success {
    switch self {
    case .success(let value): return value
    case .failure(let error): return recover(error)
    }
  }
}
