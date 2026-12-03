// The ItemStore on Postgres (PostgresNIO), the long tail's integration tier: Postgres only, by design (B268).
// Registered with the service by registerPostgresStore (main.swift); the image's build never contains it. One
// connection per store, which queues concurrent requests' queries. Proven against a real Postgres, never a mock.
import App
import Foundation
import Logging
import PostgresNIO

/// The advisory-lock key the items migration holds; the same constant in every ecosystem ("golden").
let migrationLock: Int64 = 0x676F_6C64_656E

private let itemsTable = """
    CREATE TABLE IF NOT EXISTS items (
        id   BIGSERIAL PRIMARY KEY,
        name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
        tags TEXT[] NOT NULL DEFAULT '{}'
    )
    """

/// Runs one statement to completion. PostgresNIO's query returns before the statement has finished (its rows are a
/// stream): observed, a CREATE DATABASE had not happened yet when the next connection looked, and an undrained
/// statement's error would not surface. Draining the rows waits for the end and throws what the server sent.
@discardableResult
func run(_ connection: PostgresConnection, _ query: PostgresQuery, _ logger: Logger) async throws -> Int {
    var rows = 0
    for try await _ in try await connection.query(query, logger: logger) { rows += 1 }
    return rows
}

actor PgStore: ItemStore {
    private let configuration: PostgresConnection.Configuration
    private var connection: PostgresConnection?
    private let logger = Logger(label: "golden.pgstore")

    /// postgresql://user:password@host:port/database as the client's configuration
    init(url: String) throws {
        guard let u = URLComponents(string: url), let host = u.host else {
            throw ConfigError(description: "GOLDEN_DATABASE_URL is not a postgresql:// URL")
        }
        configuration = PostgresConnection.Configuration(
            host: host, port: u.port ?? 5432, username: u.user ?? "postgres", password: u.password,
            database: String(u.path.dropFirst()), tls: .disable)
    }

    private var conn: PostgresConnection {
        get throws {
            guard let connection else { throw ConfigError(description: "the store is not open") }
            return connection
        }
    }

    /// Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue
    /// behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
    func open() async throws {
        let c = try await PostgresConnection.connect(configuration: configuration, id: 1, logger: logger)
        connection = c
        do {
            try await run(c, "BEGIN", logger)
            try await run(c, "SET LOCAL client_min_messages TO warning", logger)
            try await run(c, "SELECT pg_advisory_xact_lock(\(migrationLock))", logger)
            try await run(c, PostgresQuery(unsafeSQL: itemsTable), logger)
            try await run(c, "COMMIT", logger)
        } catch {
            // a failed open releases its connection (PostgresNIO asserts on a connection dropped while still open)
            _ = try? await run(c, "ROLLBACK", logger)
            try? await c.close()
            connection = nil
            throw error
        }
    }

    func close() async throws {
        try await connection?.close()
        connection = nil
    }

    private func items(_ rows: PostgresRowSequence) async throws -> [Item] {
        var out: [Item] = []
        for try await (id, name, tags) in rows.decode((Int, String, String).self) {
            let list = (try? JSONSerialization.jsonObject(with: Data(tags.utf8))) as? [String] ?? []
            out.append(Item(id: id, name: name, tags: list))
        }
        return out
    }

    // tags travel as a JSON array (a text[] literal would need its own escaping)
    func create(name: String, tags: [String]) async throws -> Item {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: tags), as: UTF8.self)
        let rows = try await conn.query(
            """
            INSERT INTO items (name, tags) VALUES (\(name), ARRAY(SELECT json_array_elements_text(\(json)::json)))
            RETURNING id, name, array_to_json(tags)::text
            """, logger: logger)
        guard let item = try await items(rows).first else { throw ConfigError(description: "INSERT returned no row") }
        return item
    }

    func get(id: Int) async throws -> Item? {
        try await items(
            try await conn.query(
                "SELECT id, name, array_to_json(tags)::text FROM items WHERE id = \(id)", logger: logger)
        ).first
    }

    func list(limit: Int, offset: Int) async throws -> [Item] {
        try await items(
            try await conn.query(
                "SELECT id, name, array_to_json(tags)::text FROM items ORDER BY id LIMIT \(limit) OFFSET \(offset)",
                logger: logger))
    }
}
