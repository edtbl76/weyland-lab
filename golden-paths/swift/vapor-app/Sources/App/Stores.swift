// C7: the store the env asks for. Swift has no optional dependencies, so the Postgres store is registered by the
// integration package (integration/: this package + PostgresNIO); the image's build never carries one, and a
// configured GOLDEN_DATABASE_URL is a startup failure there, never a silent fallback to memory. B268.
import Foundation

public let withoutBackends = "GOLDEN_DATABASE_URL is set but this build has no Postgres store"

private let registryLock = NSLock()
nonisolated(unsafe) private var postgresStore: (@Sendable (String) throws -> ItemStore)?

/// Called by the integration package; never in the image's build.
public func registerPostgresStore(_ make: @escaping @Sendable (String) throws -> ItemStore) {
    registryLock.lock()
    defer { registryLock.unlock() }
    postgresStore = make
}

/// What a configured backend needs and this build lacks.
public func missingBackends() -> [String] {
    registryLock.lock()
    defer { registryLock.unlock() }
    return postgresStore == nil ? ["postgres"] : []
}

public func storeFromEnv(_ env: [String: String]) throws -> ItemStore {
    let url = env["GOLDEN_DATABASE_URL"] ?? ""
    if url.isEmpty { return MemoryStore() }
    registryLock.lock()
    let make = postgresStore
    registryLock.unlock()
    guard let make else {
        throw ConfigError(description: "\(withoutBackends) (missing: \(missingBackends().joined(separator: ", ")))")
    }
    return try make(url)
}
