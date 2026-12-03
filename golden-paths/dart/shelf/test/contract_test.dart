// Deep contract v2 (B268), in-process: the minimal contract and C1-C8, one test per row, through the REAL handler
// (`buildHandler`: the Pipeline the server runs, middleware and router), each test on a freshly built runtime (store,
// settings, metrics, captured log). The server run for real is process_test.dart; C10 is a recorded skip for shelf
// (no native document), C11 is proven there.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'package:golden_dart_shelf/golden.dart';

class App {
  App(this.runtime, this.lines) : handler = buildHandler(runtime);
  final Runtime runtime;
  final List<String> lines;
  final Handler handler;
}

Future<App> fresh({Map<String, String> env = const {}, ItemStore? store}) async {
  final lines = <String>[];
  final rt = Runtime(settingsFromEnv(env), store ?? MemoryStore(), log: lines.add, testRoutes: true);
  await rt.open();
  return App(rt, lines);
}

class Reply {
  Reply(this.status, this.raw, this.headers);
  final int status;
  final String raw;
  final Map<String, String> headers;
  dynamic get body {
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  String? get code => (body as Map<String, dynamic>?)?['error']?['code'] as String?;
  bool names(String field) =>
      ((body as Map<String, dynamic>?)?['error']?['fields'] as List<dynamic>? ?? const [])
          .any((f) => (f as Map<String, dynamic>)['field'] == field);
}

Future<Reply> call(App app, String method, String path, {String body = '', String? rid}) async {
  final resp = await app.handler(Request(method, Uri.parse('http://localhost$path'),
      body: body, headers: {if (rid != null) 'x-request-id': rid}));
  return Reply(resp.statusCode, await resp.readAsString(), resp.headers);
}

/// A store whose every call fails (C3): the detail must reach the log, never the client.
class _BrokenStore extends MemoryStore {
  @override
  Future<Item> create(String name, List<String> tags) => throw StateError('store detail: connection reset');
  @override
  Future<Item?> get(int id) => throw StateError('store detail: connection reset');
  @override
  Future<List<Item>> list(int limit, int offset) => throw StateError('store detail: connection reset');
}

void main() {
  test('the minimal contract: /health, /hello and /metrics', () async {
    final app = await fresh();
    final health = await call(app, 'GET', '/health');
    expect([health.status, health.body], [200, {'status': 'ok'}]);
    expect((await call(app, 'GET', '/hello')).body, {'service': 'golden-dart-shelf', 'message': 'hello, weyland'});
    expect(serviceName, 'golden-dart-shelf');
    expect((await call(app, 'GET', '/metrics')).raw, contains('\ngolden_hello_requests_total 1\n'));
  });

  test('C1: create, get and list', () async {
    final app = await fresh();
    final made = await call(app, 'POST', '/items', body: '{"name":"widget","tags":["a"]}');
    expect([made.status, made.body], [201, {'id': 1, 'name': 'widget', 'tags': ['a']}]);
    expect((await call(app, 'GET', '/items/1')).body, made.body);
    expect((await call(app, 'GET', '/items')).body, {'items': [made.body], 'limit': 20, 'offset': 0});
  });

  test('C1: limit and offset page the list', () async {
    final app = await fresh();
    for (final n in ['a', 'b', 'c']) {
      await call(app, 'POST', '/items', body: jsonEncode({'name': n}));
    }
    final page = await call(app, 'GET', '/items?limit=1&offset=1');
    final items = (page.body as Map<String, dynamic>)['items'] as List<dynamic>;
    expect(items, hasLength(1));
    expect([(items.first as Map<String, dynamic>)['id'], (items.first as Map<String, dynamic>)['name']], [2, 'b']);
    expect([(page.body as Map<String, dynamic>)['limit'], (page.body as Map<String, dynamic>)['offset']], [1, 1]);
    expect(page.raw, contains('"tags":[]'));
  });

  test('C2: an invalid body is a 422 naming the field', () async {
    final app = await fresh();
    final cases = {
      '{"name":""}': 'name',
      jsonEncode({'name': 'x' * 65}): 'name',
      '{"tags":[]}': 'name',
      '{"name":"ok","tags":["1","2","3","4","5","6"]}': 'tags',
      '{"name":"ok","tags":[1]}': 'tags',
      '{"name":"ok","tags":"not-a-list"}': 'tags',
      '{"name":1}': 'name',
      '[1]': 'body',
    };
    for (final c in cases.entries) {
      final r = await call(app, 'POST', '/items', body: c.key);
      expect([r.status, r.code, r.names(c.value)], [422, 'validation_failed', true], reason: c.key);
    }
    // 64 characters, not UTF-16 units or bytes: a name of 64 astral characters is valid
    expect((await call(app, 'POST', '/items', body: jsonEncode({'name': '\u{1F600}' * 64}))).status, 201);
  });

  test('C2: an invalid query or id is a 422 naming it', () async {
    final app = await fresh();
    final cases = {
      '/items?limit=0': 'limit',
      '/items?limit=101': 'limit',
      '/items?offset=-1': 'offset',
      '/items?limit=x': 'limit',
      '/items/abc': 'id',
      '/items/0': 'id',
    };
    for (final c in cases.entries) {
      final r = await call(app, 'GET', c.key);
      expect([r.status, r.names(c.value)], [422, true], reason: c.key);
    }
  });

  test('C2: malformed JSON is a 422', () async {
    final r = await call(await fresh(), 'POST', '/items', body: '{"name":');
    expect([r.status, r.code], [422, 'validation_failed']);
  });

  test('C3: an unknown id is a 404 envelope with the request id', () async {
    final r = await call(await fresh(), 'GET', '/items/999', rid: 'rid-404');
    expect(r.status, 404);
    expect(r.body, {
      'error': {'code': 'not_found', 'message': 'item 999 not found', 'request_id': 'rid-404'}
    });
  });

  test('C3: an unknown route is a 404 envelope', () async {
    final r = await call(await fresh(), 'GET', '/nope', rid: 'rid-nope');
    expect([r.status, r.code, (r.body as Map<String, dynamic>)['error']['request_id']], [404, 'not_found', 'rid-nope']);
  });

  test('C3: a method the route does not take is an envelope', () async {
    final r = await call(await fresh(), 'DELETE', '/health', rid: 'rid-method');
    expect(r.status, anyOf(404, 405));
    expect((r.body as Map<String, dynamic>)['error']['request_id'], 'rid-method');
  });

  test('C3: an unhandled error is a 500 that hides the detail', () async {
    final app = await fresh();
    final r = await call(app, 'GET', '/boom', rid: 'rid-boom');
    expect([r.status, r.code, (r.body as Map<String, dynamic>)['error']['request_id']], [500, 'internal', 'rid-boom']);
    expect(r.raw, isNot(contains('secret detail')));
    expect(app.lines.any((l) => l.contains('secret detail')), isTrue);
    expect((await call(app, 'GET', '/health')).status, 200);
  });

  test('C3: a store failure is a 500 on every items route', () async {
    final app = await fresh(store: _BrokenStore());
    for (final r in [
      ['POST', '/items', '{"name":"x"}'],
      ['GET', '/items/1', ''],
      ['GET', '/items', '']
    ]) {
      final out = await call(app, r[0], r[1], body: r[2]);
      expect([out.status, out.code, out.raw.contains('store detail')], [500, 'internal', false], reason: r[1]);
    }
    expect(app.lines.where((l) => l.contains('store detail')), hasLength(3));
  });

  test('C4: the request id is echoed or generated', () async {
    final app = await fresh();
    expect((await call(app, 'GET', '/health', rid: 'abc-123')).headers['x-request-id'], 'abc-123');
    expect((await call(app, 'GET', '/health')).headers['x-request-id'], matches(RegExp(r'^[0-9a-f]{32}$')));
  });

  test('C4: one JSON access-log line per request', () async {
    final app = await fresh();
    await call(app, 'GET', '/items/42', rid: 'log-rid');
    final mine = app.lines.where((l) => l.contains('"path":"/items/42"')).toList();
    expect(mine, hasLength(1));
    expect(mine.single,
        matches(RegExp(r'^\{"method":"GET","path":"/items/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+\}$')));
  });

  test('C5: per-route counter and histogram by template', () async {
    final app = await fresh();
    await call(app, 'GET', '/items/12345');
    final raw = (await call(app, 'GET', '/metrics')).raw;
    expect(raw, contains('\nhttp_requests_total{route="/items/{id}",status="404"} 1\n'));
    expect(raw, contains('\nhttp_request_duration_seconds_bucket{'));
    expect(raw, isNot(contains('route="/items/12345"')));
  });

  test('C6: the greeting shapes /hello, and an empty one is refused', () async {
    final app = await fresh(env: {'GOLDEN_GREETING': 'hi there'});
    expect(((await call(app, 'GET', '/hello')).body as Map<String, dynamic>)['message'], 'hi there');
    expect(() => settingsFromEnv({'GOLDEN_GREETING': ' '}),
        throwsA(predicate((Object e) => e.toString().contains(emptyGreeting))));
  });

  test('C6: a backend this build does not carry is refused', () async {
    expect(missingBackends(), isNotEmpty); // the image's build has no Postgres store: integration/ registers it
    expect(() => storeFromEnv({'GOLDEN_DATABASE_URL': 'postgresql://x'}),
        throwsA(predicate((Object e) => e.toString().contains(withoutBackends))));
  });

  test('C7: the injected store serves the routes', () async {
    final store = MemoryStore();
    await store.create('pre-seeded', ['di']);
    final app = await fresh(store: store);
    expect(((await call(app, 'GET', '/items/1')).body as Map<String, dynamic>)['name'], 'pre-seeded');
  });

  test('C8: /ready is 503 once draining, and closing closes the store', () async {
    final store = MemoryStore();
    final app = await fresh(store: store);
    expect((await call(app, 'GET', '/ready')).status, 200);
    app.runtime.draining();
    final r = await call(app, 'GET', '/ready');
    expect([r.status, r.code], [503, 'not_ready']);
    await app.runtime.close();
    expect(store.closed, isTrue);
  });
}
