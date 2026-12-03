// The runtime (C7): settings, the store, the metrics, readiness, the log, the requests in flight and the tracer. The
// server builds one from the env; the tests build their own. B268.
import Foundation

public func stdoutLine(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

public final class Runtime: @unchecked Sendable {
    public let settings: Settings
    public let store: ItemStore
    public let log: @Sendable (String) -> Void
    public let testRoutes: Bool
    public let tracing: Tracing?
    let metrics = Metrics()
    private let lock = NSLock()
    private var _ready = false
    private var _inFlight = 0

    public init(
        settings: Settings, store: ItemStore, log: @escaping @Sendable (String) -> Void = stdoutLine,
        testRoutes: Bool = false, tracing: Tracing? = nil
    ) {
        self.settings = settings
        self.store = store
        self.log = log
        self.testRoutes = testRoutes
        self.tracing = tracing
    }

    /// C6 + C7 from the env: refuses a bad configuration before anything serves.
    public static func fromEnv(_ env: [String: String]) throws -> Runtime {
        Runtime(
            settings: try Settings.fromEnv(env), store: try storeFromEnv(env),
            testRoutes: env["GOLDEN_TEST_ROUTES"] == "1", tracing: try Tracing.fromEnv(env))
    }

    public var ready: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _ready
    }
    public var inFlight: Int {
        lock.lock()
        defer { lock.unlock() }
        return _inFlight
    }
    func enter() {
        lock.lock()
        _inFlight += 1
        lock.unlock()
    }
    func leave() {
        lock.lock()
        _inFlight -= 1
        lock.unlock()
    }

    /// C8: the store opens, then ready.
    public func open() async throws {
        try await store.open()
        lock.lock()
        _ready = true
        lock.unlock()
    }

    /// C8: the stop has begun.
    public func draining() {
        lock.lock()
        _ready = false
        lock.unlock()
    }

    public func close() async throws {
        draining()
        try await store.close()
    }
}
