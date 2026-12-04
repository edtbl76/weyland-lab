// Adapted deep contract v2 (B270), Swift iOS: the navigation model, the stores' loading, empty and error states, and
// the form's field errors (its own validation and the backend's 422), over the recorded CONTRACT FIXTURE. These run on
// Linux (`swift test`) over the Foundation-only Items module; the SwiftUI screens that bind to it are compile-only on
// macOS (no macOS in the lab, B168), so no on-device or simulator test is claimed.
import Foundation
import XCTest
@testable import Items

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let base = "http://items.test"

@MainActor
final class ItemsModelTests: XCTestCase {
    func testShowsLoadingThenTheRecordedItems() async {
        let fixture = FixtureTransport(hold: true)
        let model = ItemsModel(api: ItemsAPI(base: base, transport: fixture.transport))
        let loading = Task { await model.load() }
        await fixture.waitForCall()
        XCTAssertEqual(model.state, .loading)
        XCTAssertFalse(model.isEmpty) // loading is not the empty state
        fixture.release()
        await loading.value
        XCTAssertEqual(model.state.value?.items.map(\.name), ["widget", "gadget"])
        XCTAssertEqual(fixture.calls.map(\.url), ["\(base)/items?limit=20&offset=0"])
    }

    func testAReloadShowsTheLoadingStateAgainNeverTheStaleList() async {
        let fixture = FixtureTransport()
        let model = ItemsModel(api: ItemsAPI(base: base, transport: fixture.transport))
        await model.load()
        fixture.hold = true
        let reload = Task { await model.load() }
        await fixture.waitForCall()
        XCTAssertEqual(model.state, .loading)
        fixture.release()
        await reload.value
        XCTAssertNotNil(model.state.value)
    }

    func testAnUnexpectedFailureIsStillAnEnvelopeToRender() {
        struct Boom: Error {}
        XCTAssertEqual(asApiError(Boom()).code, "unexpected")
        let envelope = ApiError(status: 404, code: "not_found", message: "gone")
        XCTAssertEqual(asApiError(envelope), envelope)
    }

    func testTheRecordedEmptyListIsTheEmptyState() async {
        let model = ItemsModel(api: ItemsAPI(base: base, transport: FixtureTransport(empty: true).transport))
        await model.load()
        XCTAssertEqual(model.state.value?.items, [])
        XCTAssertTrue(model.isEmpty)
    }

    func testCarriesTheErrorEnvelopeItsMessageCodeAndRequestId() async {
        let model = ItemsModel(api: ItemsAPI(base: base, transport: FixtureTransport(failList: "invalid_query").transport))
        await model.load()
        XCTAssertEqual(model.state.error?.message, "the request is invalid")
        XCTAssertEqual(model.state.error?.detail, "validation_failed · request fixture-invalid_query")
    }

    func testAServiceThatDoesNotAnswerIsAnErrorStateToo() async {
        let model = ItemsModel(api: ItemsAPI(base: base, transport: FixtureTransport(down: true).transport))
        await model.load()
        XCTAssertEqual(model.state.error?.code, "unavailable")
        XCTAssertTrue(model.state.error?.message.hasPrefix("the items service did not answer") ?? false)
    }
}

@MainActor
final class ItemModelTests: XCTestCase {
    func testLoadsTheRecordedItemWithItsTags() async {
        let fixture = FixtureTransport()
        let model = ItemModel(api: ItemsAPI(base: base, transport: fixture.transport), id: 1)
        await model.load()
        XCTAssertEqual(model.state.value, Item(id: 1, name: "widget", tags: ["blue", "small"]))
        XCTAssertEqual(fixture.calls.map(\.url), ["\(base)/items/1"])
    }

    func testCarriesTheRecorded404sEnvelopeForAnUnknownId() async {
        let model = ItemModel(api: ItemsAPI(base: base, transport: FixtureTransport().transport), id: 999)
        await model.load()
        XCTAssertEqual(model.state.error?.message, "item 999 not found")
        XCTAssertEqual(model.state.error?.status, 404)
    }
}

@MainActor
final class RouterTests: XCTestCase {
    func testOpeningPushesOntoTheNavigationStackAndBackPops() {
        let router = Router()
        router.open(.items)
        router.open(.item(1))
        XCTAssertEqual(router.path, [.items, .item(1)])
        router.back()
        XCTAssertEqual(router.path, [.items])
    }

    func testTheRoutesAddressTheirScreensAsDeepLinks() {
        XCTAssertEqual(Route(path: "/items"), .items)
        XCTAssertEqual(Route(path: "/items/7"), .item(7))
        XCTAssertNil(Route(path: "/items/x"))
        XCTAssertNil(Route(path: "/nowhere"))
    }
}

@MainActor
final class CreateItemModelTests: XCTestCase {
    func testItsOwnValidationRejectsAnEmptyNameAndNothingIsSent() async {
        let fixture = FixtureTransport()
        let form = CreateItemModel(api: ItemsAPI(base: base, transport: fixture.transport))
        let created = await form.submit()
        XCTAssertNil(created)
        XCTAssertEqual(form.nameError, "Name is required")
        XCTAssertTrue(fixture.calls.isEmpty)
    }

    func testCarriesTheRecorded422sFieldErrorsForTheirFields() async throws {
        let form = CreateItemModel(api: ItemsAPI(base: base, transport: FixtureTransport().transport))
        form.name = "widget"
        form.tags = "a, b, c, d, e, f"
        _ = await form.submit()
        let fields = try recordedFieldMessages("invalid_body")
        XCTAssertEqual(form.nameError, fields["name"])
        XCTAssertEqual(form.tagsError, fields["tags"])
        XCTAssertEqual(form.error?.code, "validation_failed")
    }

    func testSendsTheNameAndParsedTagsAndHandsBackTheCreatedItem() async throws {
        let fixture = FixtureTransport()
        let form = CreateItemModel(api: ItemsAPI(base: base, transport: fixture.transport))
        form.name = "widget"
        form.tags = "blue, small,"
        let created = await form.submit()
        XCTAssertEqual(created?.id, 1)
        let post = try XCTUnwrap(fixture.calls.first { $0.method == "POST" })
        let body = try JSONSerialization.jsonObject(with: post.body ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["name"] as? String, "widget")
        XCTAssertEqual(body?["tags"] as? [String], ["blue", "small"])
        XCTAssertFalse(form.saving)
    }

    func testAServiceThatDoesNotAnswerLeavesTheErrorOnTheForm() async {
        let form = CreateItemModel(api: ItemsAPI(base: base, transport: FixtureTransport(down: true).transport))
        form.name = "widget"
        let created = await form.submit()
        XCTAssertNil(created)
        XCTAssertEqual(form.error?.code, "unavailable")
        XCTAssertFalse(form.saving)
    }
}

final class ClientTests: XCTestCase {
    func testAnErrorAnswerThatIsNotTheV2EnvelopeIsStillAnApiError() async {
        let proxyPage: Transport = { _ in HTTPResponse(status: 502, body: Data("<html>bad gateway</html>".utf8)) }
        do {
            _ = try await ItemsAPI(base: base, transport: proxyPage).list()
            XCTFail("expected an ApiError")
        } catch let error as ApiError {
            XCTAssertEqual(error.message, "the items service answered 502")
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testAnEnvelopeWithoutARequestIdShowsJustItsCode() async {
        let body = Data(#"{"error":{"code":"unavailable","message":"the items service is starting"}}"#.utf8)
        let starting: Transport = { _ in HTTPResponse(status: 503, body: body) }
        do {
            _ = try await ItemsAPI(base: base, transport: starting).list()
            XCTFail("expected an ApiError")
        } catch let error as ApiError {
            XCTAssertEqual(error.message, "the items service is starting")
            XCTAssertEqual(error.detail, "unavailable")
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testParseTagsTrimsAndDropsEmptyEntries() {
        XCTAssertEqual(parseTags(" a, b ,,c, "), ["a", "b", "c"])
    }

    func testTheURLSessionTransportSendsTheRequestAndReturnsTheAnswer() async throws {
        StubProtocol.answer = (201, Data(#"{"id":1,"name":"widget","tags":[]}"#.utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let transport = urlSessionTransport(URLSession(configuration: configuration))
        let item = try await ItemsAPI(base: base, transport: transport).create(name: "widget", tags: [])
        XCTAssertEqual(item, Item(id: 1, name: "widget", tags: []))
        XCTAssertEqual(StubProtocol.seen?.httpMethod, "POST")
        XCTAssertEqual(StubProtocol.seen?.value(forHTTPHeaderField: "content-type"), "application/json")
    }

    func testTheURLSessionTransportReportsANetworkFailure() async {
        StubProtocol.answer = nil
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let transport = urlSessionTransport(URLSession(configuration: configuration))
        do {
            _ = try await ItemsAPI(base: base, transport: transport).get(1)
            XCTFail("expected an ApiError")
        } catch let error as ApiError {
            XCTAssertEqual(error.code, "unavailable")
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}

/// Answers every URLSession request with a canned status and body (or a network failure when `answer` is nil), and
/// remembers the request: URLSession's own seam for a transport test, no network.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var answer: (Int, Data)?
    nonisolated(unsafe) static var seen: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.seen = request
        guard let (status, body) = Self.answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
