// The ItemStore (C7). The in-memory one is the default; the Postgres one lives in integration/ (B268).
class Item {
  Item(this.id, this.name, this.tags);
  final int id;
  final String name;
  final List<String> tags;
  Map<String, Object> toJson() => {'id': id, 'name': name, 'tags': tags};
}

abstract class ItemStore {
  Future<void> open();
  Future<void> close();
  Future<Item> create(String name, List<String> tags);
  Future<Item?> get(int id);
  Future<List<Item>> list(int limit, int offset);
}

class MemoryStore implements ItemStore {
  final _items = <Item>[];
  bool closed = false;

  @override
  Future<void> open() async => closed = false;
  @override
  Future<void> close() async => closed = true;
  @override
  Future<Item> create(String name, List<String> tags) async {
    final item = Item(_items.length + 1, name, List.of(tags));
    _items.add(item);
    return item;
  }

  @override
  Future<Item?> get(int id) async => id >= 1 && id <= _items.length ? _items[id - 1] : null;
  @override
  Future<List<Item>> list(int limit, int offset) async =>
      offset >= _items.length ? [] : _items.sublist(offset, (offset + limit).clamp(0, _items.length));
}
