// The process (B268): startup refusal (C6), the store opens before serving, and the graceful stop (C8). On SIGTERM
// Vapor stops the server and execute() returns at once, while a request may still be running; Vapor's own shutdown
// then runs lifecycle handlers BEFORE waiting for that request (probed: a store closed there closed under it). So the
// stop goes not ready and waits until no request is in flight, then closes the store, flushes tracing, and only then
// shuts Vapor down.
import Foundation
import Vapor

public enum GoldenServer {
    public static func run(environment env: [String: String] = ProcessInfo.processInfo.environment) async throws {
        let runtime: Runtime
        do {
            runtime = try Runtime.fromEnv(env)
        } catch {
            FileHandle.standardError.write(
                Data((jsonText(["event": "startup_refused", "error": "\(error)"]) + "\n").utf8))
            exit(1)
        }
        runtime.tracing?.start()
        let app = try await Application.make(Environment(name: "production", arguments: ["Run", "serve"]))
        app.logger.logLevel = .warning  // the golden middleware writes the access line
        // GOTCHA: Vapor defaults to 127.0.0.1, unreachable from outside the container.
        app.http.server.configuration.hostname = "0.0.0.0"
        app.http.server.configuration.port = Int(env["PORT"] ?? "8080") ?? 8080
        try configureGolden(app, runtime: runtime)
        try await runtime.open()
        runtime.log(jsonText(["event": "started", "service": serviceName]))
        try await app.execute()
        runtime.draining()
        while runtime.inFlight > 0 { try await Task.sleep(nanoseconds: 50_000_000) }
        try await runtime.close()
        runtime.log(#"{"event":"store_closed"}"#)
        await runtime.tracing?.shutdown()
        try await app.asyncShutdown()
    }
}
