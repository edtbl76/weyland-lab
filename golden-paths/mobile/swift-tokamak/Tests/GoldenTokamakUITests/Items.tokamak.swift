// Adapted deep contract v2 (B270), Swift Tokamak: the routing, the stores' loading, empty and error states, the form's
// field errors (its own validation and the backend's 422), and the screens rendered to HTML by Tokamak's static
// renderer, over the recorded CONTRACT FIXTURE. Wasm in Node only: no browser or device test is claimed.
import TokamakStaticHTML
import XCTest
@testable import GoldenTokamakUI

private let base = "http://items.test"

private func html<V: View>(_ view: V) -> String { StaticHTMLRenderer(view).render() }

final class RouterTests: XCTestCase {
  func testParsesTheHashRoutes() {
    XCTAssertEqual(Route(hash: ""), .home)
    XCTAssertEqual(Route(hash: "#/"), .home)
    XCTAssertEqual(Route(hash: "#/items"), .items)
    XCTAssertEqual(Route(hash: "#/items/1"), .item("1"))
    XCTAssertEqual(Route(hash: "#/nowhere"), .notFound("/nowhere"))
  }

  func testEachRouteRoundTripsThroughItsHash() {
    for route in [Route.home, .items, .item("7")] { XCTAssertEqual(Route(hash: route.hash), route) }
  }

  func testGoMovesTheRouterAndTellsTheHost() {
    var told: [String] = []
    let router = Router(onNavigate: { told.append($0) })
    router.go(.item("1"))
    XCTAssertEqual(router.route, .item("1"))
    XCTAssertEqual(told, ["#/items/1"])
  }
}

final class ItemsStoreTests: XCTestCase {
  func testShowsLoadingThenTheRecordedItems() {
    let fixture = FixtureTransport(hold: true)
    let store = ItemsStore(api: ItemsAPI(base: base, transport: fixture.transport))
    store.load()
    XCTAssertTrue(html(ItemsListView(state: store.state, open: { _ in })).contains("Loading items…"))
    fixture.release()
    let page = html(ItemsListView(state: store.state, open: { _ in }))
    XCTAssertTrue(page.contains("widget") && page.contains("gadget"), page)
    XCTAssertFalse(page.contains("Loading items…"))
    XCTAssertEqual(fixture.calls.map(\.url), ["\(base)/items?limit=20&offset=0"])
  }

  func testShowsTheEmptyStateForTheRecordedEmptyList() {
    let store = ItemsStore(api: ItemsAPI(base: base, transport: FixtureTransport(empty: true).transport))
    store.load()
    XCTAssertTrue(html(ItemsListView(state: store.state, open: { _ in })).contains("No items yet."))
  }

  func testRendersTheErrorEnvelopeItsMessageCodeAndRequestId() {
    let store = ItemsStore(api: ItemsAPI(base: base, transport: FixtureTransport(failList: "invalid_query").transport))
    store.load()
    let page = html(ItemsListView(state: store.state, open: { _ in }))
    XCTAssertTrue(page.contains("the request is invalid"), page)
    XCTAssertTrue(page.contains("validation_failed · request fixture-invalid_query"), page)
  }

  func testAServiceThatDoesNotAnswerIsAnErrorStateNeverABlankScreen() {
    let store = ItemsStore(api: ItemsAPI(base: base, transport: FixtureTransport(down: true).transport))
    store.load()
    XCTAssertTrue(html(ItemsListView(state: store.state, open: { _ in })).contains("the items service did not answer"))
  }

  func testTappingAnItemOpensIt() {
    var opened: [Int] = []
    let page = ItemsListView(state: .ready(ItemPage(items: [Item(id: 1, name: "widget", tags: [])], limit: 20, offset: 0)),
                             open: { opened.append($0) })
    page.open(1)
    XCTAssertEqual(opened, [1])
  }
}

final class ItemStoreTests: XCTestCase {
  func testRendersTheRecordedItemWithItsTags() {
    let fixture = FixtureTransport()
    let store = ItemStore(api: ItemsAPI(base: base, transport: fixture.transport), id: "1")
    store.load()
    let page = html(ItemDetailView(state: store.state))
    XCTAssertTrue(page.contains("widget") && page.contains("blue") && page.contains("small"), page)
    XCTAssertEqual(fixture.calls.map(\.url), ["\(base)/items/1"])
  }

  func testRendersTheRecorded404sEnvelopeForAnUnknownId() {
    let store = ItemStore(api: ItemsAPI(base: base, transport: FixtureTransport().transport), id: "999")
    store.load()
    XCTAssertTrue(html(ItemDetailView(state: store.state)).contains("item 999 not found"))
  }
}

final class CreateItemFormTests: XCTestCase {
  private func model(_ fixture: FixtureTransport, created: @escaping (Item) -> Void = { _ in }) -> CreateItemModel {
    CreateItemModel(api: ItemsAPI(base: base, transport: fixture.transport), onCreated: created)
  }

  func testItsOwnValidationRejectsAnEmptyNameAndNothingIsSent() {
    let fixture = FixtureTransport()
    let form = model(fixture)
    form.submit()
    XCTAssertTrue(html(FieldErrorView(message: form.nameError)).contains("Name is required"))
    XCTAssertTrue(fixture.calls.isEmpty)
  }

  func testShowsTheRecorded422sFieldErrorsBesideTheirFields() {
    let form = model(FixtureTransport())
    form.name = "widget"
    form.tags = "a, b, c, d, e, f"
    form.submit()
    let shown = html(FieldErrorView(message: form.nameError)) + html(FieldErrorView(message: form.tagsError))
    for message in recordedFieldMessages("invalid_body") { XCTAssertTrue(shown.contains(message), message) }
  }

  func testSendsTheNameAndParsedTagsThenOpensTheCreatedItem() throws {
    let fixture = FixtureTransport()
    var created: [Int] = []
    let form = model(fixture) { created.append($0.id) }
    form.name = "widget"
    form.tags = "blue, small,"
    form.submit()
    XCTAssertEqual(created, [1])
    let post = try XCTUnwrap(fixture.calls.first { $0.method == "POST" })
    let body = try JSONSerialization.jsonObject(with: Data((post.body ?? "").utf8)) as? [String: Any]
    XCTAssertEqual(body?["name"] as? String, "widget")
    XCTAssertEqual(body?["tags"] as? [String], ["blue", "small"])
  }

  func testAServiceThatDoesNotAnswerLeavesTheFormWithTheErrorShown() {
    let form = model(FixtureTransport(down: true))
    form.name = "widget"
    form.submit()
    XCTAssertFalse(form.saving)
    XCTAssertTrue(html(ErrorPanel(error: form.error!)).contains("the items service did not answer"))
  }
}

final class ScreensTests: XCTestCase {
  // Tokamak's static renderer draws no Buttons (they are DOM-only), so a button's action is tested by calling it.
  func testHomeCarriesTheGreetingAndItsItemsActionOpensTheList() {
    let router = Router()
    XCTAssertTrue(html(HomeView(open: {})).contains("hello, weyland"))
    HomeView { router.go(.items) }.open()
    XCTAssertEqual(router.route, .items)
  }

  func testAnUnknownRouteIsANotFoundPage() {
    XCTAssertTrue(html(NotFoundView(path: "/nowhere")).contains("No page at /nowhere."))
  }

  func testTheRootViewShowsTheScreenItsRouteNames() {
    let api = ItemsAPI(base: base, transport: FixtureTransport(hold: true).transport)
    XCTAssertTrue(html(RootView(router: Router(), api: api)).contains("hello, weyland"))
    XCTAssertTrue(html(RootView(router: Router(route: .notFound("/x")), api: api)).contains("No page at /x."))
  }
}

final class ClientTests: XCTestCase {
  func testAnErrorAnswerThatIsNotTheV2EnvelopeIsStillAnApiError() {
    let proxyPage: Transport = { _, done in done(.success(HTTPResponse(status: 502, body: "<html>bad gateway</html>"))) }
    var result: Result<ItemPage, ApiError>?
    ItemsAPI(base: base, transport: proxyPage).list { result = $0 }
    guard case .failure(let error)? = result else { return XCTFail("expected a failure, got \(String(describing: result))") }
    XCTAssertEqual(error.message, "the items service answered 502")
  }

  func testParseTagsTrimsAndDropsEmptyEntries() {
    XCTAssertEqual(parseTags(" a, b ,,c, "), ["a", "b", "c"])
  }
}
