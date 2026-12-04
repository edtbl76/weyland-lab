import GoldenTokamakUI
import JavaScriptKit
import TokamakShim

/// @main entry mounted into the DOM by TokamakDOM's reconciler. `carton bundle` builds this product to `Bundle/`
/// (index.html + <hash>.wasm + JS glue), the headless web-bundle smoke. B270: the screens talk to the deep-contract
/// service through the browser's fetch, at `window.GOLDEN_API_URL` (set by the page that hosts the bundle; unset, the
/// calls go to the bundle's own origin), and the URL hash is the route, so the browser's back button works.
@main
struct GoldenApp: App {
  let router: Router
  let api: ItemsAPI

  init() {
    let location = JSObject.global.location.object!
    let router = Router(route: Route(hash: location["hash"].string ?? "")) { location["hash"] = .string($0) }
    let onHashChange = JSClosure { _ in
      let route = Route(hash: location["hash"].string ?? "")
      if route != router.route { router.route = route }
      return .undefined
    }
    _ = JSObject.global.addEventListener!("hashchange", onHashChange)
    self.router = router
    api = ItemsAPI(base: JSObject.global.GOLDEN_API_URL.string ?? "", transport: fetchTransport)
  }

  var body: some Scene {
    WindowGroup("golden") { RootView(router: router, api: api) }
  }
}

/// The browser's fetch as the client's transport: the status and the body text, or the failure when no answer came.
func fetchTransport(_ request: HTTPRequest, _ done: @escaping (Result<HTTPResponse, TransportFailure>) -> Void) {
  let options = JSObject.global.Object.function!.new()
  options.method = .string(request.method)
  if let body = request.body {
    let headers = JSObject.global.Object.function!.new()
    headers["content-type"] = .string("application/json")
    options.headers = .object(headers)
    options.body = .string(body)
  }
  let failed: (JSValue) -> JSValue = { reason in
    done(.failure(TransportFailure(message: reason.object?.message.string ?? "fetch failed")))
    return .undefined
  }
  guard let sent = JSObject.global.fetch!(request.url, options).object.flatMap(JSPromise.init) else {
    return done(.failure(TransportFailure(message: "fetch is unavailable")))
  }
  _ = sent.then(success: { response -> JSValue in
    let status = Int(response.status.number ?? 0)
    guard let text = response.object?.text?().object.flatMap(JSPromise.init) else { return failed(response) }
    _ = text.then(success: { body -> JSValue in
      done(.success(HTTPResponse(status: status, body: body.string ?? "")))
      return .undefined
    }, failure: failed)
    return .undefined
  }, failure: failed)
}
