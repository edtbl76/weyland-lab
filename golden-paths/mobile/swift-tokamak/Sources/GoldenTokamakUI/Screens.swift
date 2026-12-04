// The screens (adapted v2), SwiftUI-shaped: home, the list with its loading, empty and error states and the create
// form, and the detail screen for the id its route carries. The state views take their state as a value, so the
// tests render each one to HTML; the screens around them own the stores. B270.
import TokamakShim

/// The v2 error envelope, rendered: its message, its code and the request id to quote when asking about it.
public struct ErrorPanel: View {
  let error: ApiError

  public init(error: ApiError) { self.error = error }

  public var body: some View {
    VStack(alignment: .leading) {
      Text(error.message).foregroundColor(.red)
      Text(error.requestId.isEmpty ? error.code : "\(error.code) · request \(error.requestId)")
    }
  }
}

/// A field's error, beside the field; nothing when there is none.
public struct FieldErrorView: View {
  let message: String?

  public init(message: String?) { self.message = message }

  public var body: some View {
    if let message { Text(message).foregroundColor(.red) }
  }
}

public struct HomeView: View {
  let open: () -> Void

  public init(open: @escaping () -> Void) { self.open = open }

  public var body: some View {
    VStack {
      GreetingView()
      Button("Items", action: open)
    }
  }
}

/// The list's states.
public struct ItemsListView: View {
  let state: Loadable<ItemPage>
  let open: (Int) -> Void

  public init(state: Loadable<ItemPage>, open: @escaping (Int) -> Void) {
    self.state = state
    self.open = open
  }

  public var body: some View {
    switch state {
    case .loading:
      Text("Loading items…")
    case .failed(let error):
      ErrorPanel(error: error)
    case .ready(let page) where page.items.isEmpty:
      Text("No items yet.")
    case .ready(let page):
      VStack(alignment: .leading) {
        ForEach(page.items, id: \.id) { item in
          HStack {
            Text(item.name)
            Button("Open") { open(item.id) }
          }
        }
      }
    }
  }
}

/// The detail's states.
public struct ItemDetailView: View {
  let state: Loadable<Item>

  public init(state: Loadable<Item>) { self.state = state }

  public var body: some View {
    switch state {
    case .loading:
      Text("Loading item…")
    case .failed(let error):
      ErrorPanel(error: error)
    case .ready(let item):
      VStack(alignment: .leading) {
        Text(item.name).font(.title)
        if item.tags.isEmpty {
          Text("No tags.")
        } else {
          HStack { ForEach(item.tags, id: \.self) { Text($0) } }
        }
      }
    }
  }
}

public struct CreateItemFormView: View {
  @ObservedObject var model: CreateItemModel

  public init(model: CreateItemModel) { _model = ObservedObject(wrappedValue: model) }

  public var body: some View {
    VStack(alignment: .leading) {
      TextField("Name", text: $model.name)
      FieldErrorView(message: model.nameError)
      TextField("Tags (comma-separated)", text: $model.tags)
      FieldErrorView(message: model.tagsError)
      if let error = model.error { ErrorPanel(error: error) }
      Button(model.saving ? "Saving…" : "Create item") { model.submit() }
    }
  }
}

struct ItemsScreen: View {
  @StateObject var store: ItemsStore
  @StateObject var form: CreateItemModel
  let router: Router

  init(api: ItemsAPI, router: Router) {
    _store = StateObject(wrappedValue: ItemsStore(api: api))
    _form = StateObject(wrappedValue: CreateItemModel(api: api) { router.go(.item(String($0.id))) })
    self.router = router
  }

  var body: some View {
    VStack(alignment: .leading) {
      ItemsListView(state: store.state) { router.go(.item(String($0))) }
      CreateItemFormView(model: form)
    }
    .onAppear { store.load() }
  }
}

struct ItemScreen: View {
  @StateObject var store: ItemStore

  init(api: ItemsAPI, id: String) { _store = StateObject(wrappedValue: ItemStore(api: api, id: id)) }

  var body: some View {
    ItemDetailView(state: store.state).onAppear { store.load() }
  }
}

public struct NotFoundView: View {
  let path: String

  public init(path: String) { self.path = path }

  public var body: some View { Text("No page at \(path).") }
}

/// The app's root: the screen the current route names.
public struct RootView: View {
  @ObservedObject var router: Router
  let api: ItemsAPI

  public init(router: Router, api: ItemsAPI) {
    _router = ObservedObject(wrappedValue: router)
    self.api = api
  }

  public var body: some View {
    switch router.route {
    case .home: HomeView { router.go(.items) }
    case .items: ItemsScreen(api: api, router: router)
    case .item(let id): ItemScreen(api: api, id: id).id(id)
    case .notFound(let path): NotFoundView(path: path)
    }
  }
}
