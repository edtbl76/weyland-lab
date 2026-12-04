// PARKED — the adapted deep contract v2's SwiftUI screens (B270). Compiles ONLY under Xcode/macOS.
//
// Behind `#if canImport(SwiftUI)`, so on Linux it reduces to nothing. The screens are a thin skin over the Items
// module (the client, the NavigationStack path, and the @Observable models), which IS built and tested on Linux;
// nothing here has been compiled or run in the lab (no macOS, B168), and no on-device or simulator test is claimed.
#if canImport(SwiftUI)
import Items
import SwiftUI

/// The v2 error envelope, rendered: its message, and its code with the request id to quote when asking about it.
struct ErrorPanel: View {
    let error: ApiError

    var body: some View {
        VStack(alignment: .leading) {
            Text(error.message).foregroundStyle(.red)
            Text(error.detail).font(.caption)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The list: its loading, empty and error states, the rows, and the create form.
struct ItemsScreen: View {
    @State private var model: ItemsModel
    @State private var form: CreateItemModel
    let router: Router

    init(api: ItemsAPI, router: Router) {
        _model = State(initialValue: ItemsModel(api: api))
        _form = State(initialValue: CreateItemModel(api: api))
        self.router = router
    }

    var body: some View {
        List {
            switch model.state {
            case .loading:
                ProgressView("Loading items…")
            case .failed(let error):
                ErrorPanel(error: error)
            case .ready(let page) where page.items.isEmpty:
                Text("No items yet.")
            case .ready(let page):
                ForEach(page.items) { item in
                    NavigationLink(item.name, value: Route.item(item.id))
                }
            }
            Section("New item") { CreateItemForm(form: form, router: router) }
        }
        .navigationTitle("Items")
        .task { await model.load() }
        .refreshable { await model.load() }
    }
}

/// The create form: the field errors (its own and the backend's 422) beside their fields.
struct CreateItemForm: View {
    @Bindable var form: CreateItemModel
    let router: Router

    var body: some View {
        TextField("Name", text: $form.name)
        if let message = form.nameError { Text(message).foregroundStyle(.red) }
        TextField("Tags (comma-separated)", text: $form.tags)
        if let message = form.tagsError { Text(message).foregroundStyle(.red) }
        if let error = form.error, form.nameError == nil, form.tagsError == nil { ErrorPanel(error: error) }
        Button(form.saving ? "Saving…" : "Create item") {
            Task {
                if let item = await form.submit() { router.open(.item(item.id)) }
            }
        }
        .disabled(form.saving)
    }
}

/// One item, by the id its route carries.
struct ItemScreen: View {
    @State private var model: ItemModel

    init(api: ItemsAPI, id: Int) { _model = State(initialValue: ItemModel(api: api, id: id)) }

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView("Loading item…")
            case .failed(let error):
                ErrorPanel(error: error)
            case .ready(let item):
                List {
                    Text(item.name).font(.title2)
                    if item.tags.isEmpty { Text("No tags.") } else { ForEach(item.tags, id: \.self) { Text($0) } }
                }
            }
        }
        .navigationTitle("Item \(model.id)")
        .task { await model.load() }
    }
}

/// The root: Home, with the NavigationStack's typed path; deep links (golden://items/1) open their screen.
struct RootView: View {
    @State private var router = Router()
    let api: ItemsAPI

    var body: some View {
        NavigationStack(path: $router.path) {
            VStack(spacing: 12) {
                ContentView()
                Button("Items") { router.open(.items) }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .items: ItemsScreen(api: api, router: router)
                case .item(let id): ItemScreen(api: api, id: id)
                }
            }
        }
        .onOpenURL { url in
            if let route = Route(path: url.path(percentEncoded: false)) { router.path = [route] }
        }
    }
}
#endif
