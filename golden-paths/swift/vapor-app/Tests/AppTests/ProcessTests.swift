// Deep contract v2 (B268), for real: the built Run binary as a child process: start and stop (SIGTERM), the startup
// refusals (C6), the drain (C8) and an exported span (C11).
import Foundation
import Vapor
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking  // URLSession on Linux
#endif
#if canImport(Glibc)
    import Glibc
#endif

final class ProcessTests: XCTestCase {
    /// The Run binary `swift test` built next to the test bundle.
    private var runBinary: URL {
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("Run").path), dir.path != "/" {
            dir.deleteLastPathComponent()
        }
        return dir.appendingPathComponent("Run")
    }

    /// A port the OS picked as free: bind port 0, read it back, release it.
    private func freePort() throws -> Int {
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0
            }
        }
        guard bound else { throw Abort(.internalServerError, reason: "no free port") }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    private final class Server {
        let process = Process()
        let port: Int
        let outFile: URL
        init(port: Int, outFile: URL) {
            self.port = port
            self.outFile = outFile
        }
        var output: String { (try? String(contentsOf: outFile, encoding: .utf8)) ?? "" }
    }

    private func start(_ env: [String: String] = [:]) throws -> Server {
        let port = try freePort()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("golden-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let s = Server(port: port, outFile: out)
        s.process.executableURL = runBinary
        var environment = ProcessInfo.processInfo.environment
        environment["PORT"] = "\(port)"
        for (k, v) in env { environment[k] = v }
        s.process.environment = environment
        let handle = try FileHandle(forWritingTo: out)
        s.process.standardOutput = handle
        s.process.standardError = handle
        try s.process.run()
        addTeardownBlock { if s.process.isRunning { kill(s.process.processIdentifier, SIGKILL) } }
        return s
    }

    private func status(_ port: Int, _ path: String) -> Int {
        let sem = DispatchSemaphore(value: 0)
        var code = 0
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.timeoutInterval = 2
        URLSession.shared.dataTask(with: request) { _, resp, _ in
            code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        sem.wait()
        return code
    }

    private func waitReady(_ s: Server, seconds: Double = 120) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !s.process.isRunning { return false }
            if status(s.port, "/ready") == 200 { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    private func waitExit(_ s: Server, seconds: Double = 60) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !s.process.isRunning { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    func testC8ServesUntilStoppedThenClosesTheStore() throws {
        let s = try start()
        XCTAssertTrue(waitReady(s), s.output)
        XCTAssertTrue(s.output.contains(#""event":"started""#), s.output)
        kill(s.process.processIdentifier, SIGTERM)
        XCTAssertTrue(waitExit(s), s.output)
        XCTAssertEqual(s.process.terminationStatus, 0, s.output)
        XCTAssertTrue(s.output.contains(#""event":"store_closed""#), s.output)
    }

    func testC6StartupRefusesBadConfiguration() throws {
        for (key, value, says) in [
            ("GOLDEN_GREETING", " ", "GOLDEN_GREETING must not be empty"),
            ("GOLDEN_DATABASE_URL", "postgresql://x", "GOLDEN_DATABASE_URL is set but this build has no"),
        ] {
            let s = try start([key: value])
            XCTAssertTrue(waitExit(s), key)
            XCTAssertEqual(s.process.terminationStatus, 1, s.output)
            XCTAssertTrue(s.output.contains(says), s.output)
            XCTAssertFalse(s.output.contains(#""event":"started""#), s.output)
        }
    }

    func testC8GracefulStopDrainsAnInFlightRequest() throws {
        let gate = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: true)
        let s = try start(["GOLDEN_TEST_ROUTES": "1", "GOLDEN_SLOW_GATE": gate.path])
        XCTAssertTrue(waitReady(s), s.output)
        let done = DispatchSemaphore(value: 0)
        var answer = (0, "")
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(s.port)/slow")!)
        request.timeoutInterval = 60
        URLSession.shared.dataTask(with: request) { data, resp, _ in
            answer = (
                (resp as? HTTPURLResponse)?.statusCode ?? 0, data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            )
            done.signal()
        }.resume()
        let entered = gate.appendingPathComponent("entered").path
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: entered) { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: entered))
        kill(s.process.processIdentifier, SIGTERM)
        Thread.sleep(forTimeInterval: 1)
        // the store stays open while a request is in flight
        XCTAssertFalse(s.output.contains("store_closed"), s.output)
        FileManager.default.createFile(atPath: gate.appendingPathComponent("release").path, contents: nil)
        XCTAssertEqual(done.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(answer.0, 200)
        XCTAssertEqual(answer.1, #"{"done":true}"#)
        XCTAssertTrue(waitExit(s), s.output)
        XCTAssertTrue(s.output.contains("store_closed"), s.output)
    }

    func testC11ARequestExportsAServerSpan() async throws {
        // a stand-in OTLP/HTTP receiver: a Vapor app on a free port, each /v1/traces body kept
        let receiver = try await Application.make(.testing)
        let bodies = Bodies()
        receiver.http.server.configuration.port = try freePort()
        receiver.on(.POST, "v1", "traces", body: .collect(maxSize: "10mb")) { req -> HTTPStatus in
            if let buffer = req.body.data { bodies.add(Array(buffer.readableBytesView)) }
            return .ok
        }
        try await receiver.server.start()
        let rport = receiver.http.server.configuration.port
        let s = try start(["OTEL_EXPORTER_OTLP_ENDPOINT": "http://127.0.0.1:\(rport)"])
        XCTAssertTrue(waitReady(s), s.output)
        XCTAssertEqual(status(s.port, "/health"), 200)
        kill(s.process.processIdentifier, SIGTERM)
        XCTAssertTrue(waitExit(s), s.output)
        var text = ""
        for _ in 0..<100 where !text.contains("GET /health") {
            text = bodies.text
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        await receiver.server.shutdown()
        try await receiver.asyncShutdown()
        XCTAssertTrue(text.contains("golden-swift-vapor-app"), s.output)  // the service is named
        XCTAssertTrue(text.contains("GET /health"), text)  // the span is named by the route
    }
}

/// The receiver's bodies, as text with NULs dropped (protobuf strings appear verbatim).
final class Bodies: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[UInt8]] = []
    func add(_ body: [UInt8]) {
        lock.lock()
        all.append(body)
        lock.unlock()
    }
    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return all.map { String(decoding: $0.filter { $0 != 0 }, as: UTF8.self) }.joined()
    }
}
