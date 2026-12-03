// The ItemStore on Postgres (package:postgres), the long tail's integration tier: Postgres only, by design (B268).
// Registered with the service by registerPostgresStore (bin/items_backends.dart); the image's build never contains
// it. One connection per store, which queues concurrent requests' queries. Proven against a real Postgres, never a mock.
import 'dart:convert';

import 'package:golden_dart_shelf/golden.dart';
import 'package:postgres/postgres.dart';

/// The advisory-lock key the items migration holds; the same constant in every ecosystem ("golden").
const migrationLock = 0x676F6C64656E;

const _itemsTable = '''
CREATE TABLE IF NOT EXISTS items (
    id   BIGSERIAL PRIMARY KEY,
    name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
    tags TEXT[] NOT NULL DEFAULT '{}'
)''';
const _columns = 'id, name, array_to_json(tags)::text AS tags';

class PgStore implements ItemStore {
  PgStore(this.url);
  final String url;
  Connection? _conn;

  /// postgresql://user:password@host:port/database as the client's endpoint
  static Endpoint endpoint(String url) {
    final u = Uri.parse(url);
    final userInfo = u.userInfo.split(':');
    return Endpoint(
        host: u.host,
        port: u.hasPort ? u.port : 5432,
        database: u.path.replaceFirst('/', ''),
        username: Uri.decodeComponent(userInfo.first),
        password: userInfo.length > 1 ? Uri.decodeComponent(userInfo[1]) : null);
  }

  Connection get _c => _conn ?? (throw StateError('the store is not open'));

  /// Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue
  /// behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
  @override
  Future<void> open() async {
    _conn = await Connection.open(endpoint(url), settings: const ConnectionSettings(sslMode: SslMode.disable));
    await _c.runTx((tx) async {
      await tx.execute('SET LOCAL client_min_messages TO warning');
      await tx.execute('SELECT pg_advisory_xact_lock($migrationLock)');
      await tx.execute(_itemsTable);
    });
  }

  @override
  Future<void> close() async {
    await _conn?.close();
    _conn = null;
  }

  static Item _item(ResultRow row) => Item(row[0]! as int, row[1]! as String,
      (jsonDecode(row[2]! as String) as List<dynamic>).cast<String>());

  // tags travel as a JSON array (a text[] literal would need its own escaping)
  @override
  Future<Item> create(String name, List<String> tags) async => _item((await _c.execute(
          Sql.named('INSERT INTO items (name, tags) VALUES (@name, ARRAY(SELECT json_array_elements_text(CAST(@tags AS json)))) '
              'RETURNING $_columns'),
          parameters: {'name': name, 'tags': jsonEncode(tags)}))
      .first);

  @override
  Future<Item?> get(int id) async {
    final rows = await _c.execute(Sql.named('SELECT $_columns FROM items WHERE id = @id'), parameters: {'id': id});
    return rows.isEmpty ? null : _item(rows.first);
  }

  @override
  Future<List<Item>> list(int limit, int offset) async => [
        for (final row in await _c.execute(
            Sql.named('SELECT $_columns FROM items ORDER BY id LIMIT @limit OFFSET @offset'),
            parameters: {'limit': limit, 'offset': offset}))
          _item(row)
      ];
}
