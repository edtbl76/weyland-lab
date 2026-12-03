// Deep contract v2, integration tier (B268): the Postgres store against a REAL Postgres, and this path's own
// application on it. Printing TAP that scripts/ci/tap2junit.pl turns into JUnit (the integration-swift CI step). A
// missing GOLDEN_DATABASE_URL FAILS: never "passed".
import App
import Foundation
import PostgresNIO
import XCTVapor

var count = 0
var failed = 0
func ok(_ cond: Bool, _ name: String, _ detail: String = "") {
    count += 1
    if !cond { failed += 1 }
    print("\(cond ? "ok" : "not ok") \(count) - \(name)")
    if !cond, !detail.isEmpty { print("# " + detail.replacingOccurrences(of: "\n", with: "\n# ")) }
}

let database = ProcessInfo.processInfo.environment["GOLDEN_DATABASE_URL"] ?? ""
if database.isEmpty {
    print(
        "Bail out! integration tier: GOLDEN_DATABASE_URL is missing; refusing to run (an unchecked backend is never 'passed')"
    )
    exit(1)
}
registerPostgresStore { url in try PgStore(url: url) }
let env = ["GOLDEN_DATABASE_URL": database]

ok(
    migrationLock == 0x676F_6C64_656E && "\(migrationLock)" == "113728257549678",
    "the migration takes the same advisory lock as every other ecosystem")

do {
    let store = try storeFromEnv(env)
    try await store.open()
    let made = try await store.create(name: "pg-item", tags: ["x"])
    let again = try storeFromEnv(env)
    try await again.open()
    let got = try await again.get(id: made.id)
    ok(got == made, "Postgres stores items across a reopen", "\(String(describing: got)) vs \(made)")
    try await store.close()
    try await again.close()
} catch {
    ok(false, "Postgres stores items across a reopen", "\(error)")
}

// Replicas open the store at the same moment: proven on a database of its own (the race starts from no table), eight
// opens at once, each on its own connection. CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the
// advisory lock serialises them.
do {
    let admin = try PgStore(url: database)
    try await admin.open()  // also proves the main database is reachable
    try await admin.close()
    var comps = URLComponents(string: database)!
    let raceURL: String = {
        comps.path = "/golden_race_swift"
        return comps.string!
    }()
    let logger = Logger(label: "golden.race")
    let main = try await PostgresConnection.connect(
        configuration: PostgresConnection.Configuration(
            host: comps.host!, port: comps.port ?? 5432,
            username: comps.user ?? "postgres", password: comps.password,
            database: String(URLComponents(string: database)!.path.dropFirst()),
            tls: .disable), id: 2, logger: logger)
    try await run(main, "SET client_min_messages TO warning", logger)
    // a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    try await run(main, "DROP DATABASE IF EXISTS golden_race_swift WITH (FORCE)", logger)
    try await run(main, "CREATE DATABASE golden_race_swift", logger)
    let errors = await withTaskGroup(of: String?.self) { group -> [String] in
        for _ in 0..<8 {
            group.addTask {
                do {
                    let s = try storeFromEnv(["GOLDEN_DATABASE_URL": raceURL])
                    try await s.open()
                    try await s.close()
                    return nil
                } catch {
                    return String(reflecting: error)
                }
            }
        }
        var out: [String] = []
        for await e in group { if let e { out.append(e) } }
        return out
    }
    ok(errors.isEmpty, "concurrent opens migrate the table once", errors.joined(separator: "; "))
    try await run(main, "DROP DATABASE IF EXISTS golden_race_swift WITH (FORCE)", logger)
    let closing: EventLoopFuture<Void> = main.close()  // two close() overloads; this one is unambiguous
    try await closing.get()
} catch {
    ok(false, "concurrent opens migrate the table once", String(reflecting: error))
}

// This path's own application on Postgres: an item created through it is read back through a NEW runtime on a NEW
// store, so the handler is on the database, not on memory.
do {
    func installed() async throws -> (Application, Runtime) {
        let runtime = Runtime(settings: try Settings.fromEnv([:]), store: try storeFromEnv(env), log: { _ in })
        try await runtime.open()
        let app = try await Application.make(.testing)
        try configureGolden(app, runtime: runtime)
        return (app, runtime)
    }
    var made = (0, "")
    var got = (0, "")
    let (first, firstRuntime) = try await installed()
    try await first.test(
        .POST, "/items", body: ByteBuffer(string: #"{"name":"api-postgres","tags":["it"]}"#),
        afterResponse: { res async in made = (Int(res.status.code), res.body.string) })
    try await firstRuntime.close()
    try await first.asyncShutdown()
    let id = ((try? JSONSerialization.jsonObject(with: Data(made.1.utf8))) as? [String: Any])?["id"] as? Int ?? 0
    let (second, secondRuntime) = try await installed()
    try await second.test(
        .GET, "/items/\(id)", afterResponse: { res async in got = (Int(res.status.code), res.body.string) })
    try await secondRuntime.close()
    try await second.asyncShutdown()
    let item = (try? JSONSerialization.jsonObject(with: Data(got.1.utf8))) as? [String: Any]
    ok(
        made.0 == 201 && got.0 == 200 && got.1 == made.1 && item?["name"] as? String == "api-postgres"
            && item?["tags"] as? [String] == ["it"], "the handler on Postgres", "\(made) / \(got)")
} catch {
    ok(false, "the handler on Postgres", String(reflecting: error))
}

print("1..\(count)")
exit(failed == 0 ? 0 : 1)
