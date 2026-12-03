// The ItemStore (C7). The in-memory one is the default; the Postgres one lives in integration/ (B268).
public struct Item: Codable, Sendable, Equatable {
    public let id: Int
    public let name: String
    public let tags: [String]
    public init(id: Int, name: String, tags: [String]) {
        self.id = id
        self.name = name
        self.tags = tags
    }
}

public protocol ItemStore: Sendable {
    func open() async throws
    func close() async throws
    func create(name: String, tags: [String]) async throws -> Item
    func get(id: Int) async throws -> Item?
    func list(limit: Int, offset: Int) async throws -> [Item]
}

public actor MemoryStore: ItemStore {
    private var items: [Item] = []
    public private(set) var isClosed = false
    public init() {}
    public func open() { isClosed = false }
    public func close() { isClosed = true }
    public func create(name: String, tags: [String]) -> Item {
        let item = Item(id: items.count + 1, name: name, tags: tags)
        items.append(item)
        return item
    }
    public func get(id: Int) -> Item? { id >= 1 && id <= items.count ? items[id - 1] : nil }
    public func list(limit: Int, offset: Int) -> [Item] {
        offset >= items.count ? [] : Array(items[offset..<min(offset + limit, items.count)])
    }
}
