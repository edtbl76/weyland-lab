// Deep contract v2, integration tier (B268): the Postgres store against a REAL Postgres, and this path's own handler
// on it. Run by `dart run` in integration/, printing TAP that scripts/ci/tap2junit.pl turns into JUnit (the
// integration-dart CI step). A missing GOLDEN_DATABASE_URL FAILS: never "passed".
import 'dart:convert';
import 'dart:io';

import 'package:golden_dart_shelf/golden.dart';
import 'package:golden_dart_shelf_integration/pg_store.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';

var _n = 0;
var _failed = 0;
void ok(bool cond, String name, [String detail = '']) {
  _n++;
  if (!cond) _failed++;
  stdout.writeln('${cond ? 'ok' : 'not ok'} $_n - $name');
  if (!cond && detail.isNotEmpty) stdout.writeln('# ${detail.replaceAll('\n', '\n# ')}');
}

Future<void> main() async {
  final database = Platform.environment['GOLDEN_DATABASE_URL'] ?? '';
  if (database.isEmpty) {
    stdout.writeln("Bail out! integration tier: GOLDEN_DATABASE_URL is missing; "
        "refusing to run (an unchecked backend is never 'passed')");
    exit(1);
  }
  registerPostgresStore(PgStore.new);
  final env = {'GOLDEN_DATABASE_URL': database};

  ok(migrationLock == 0x676F6C64656E && '$migrationLock' == '113728257549678',
      'the migration takes the same advisory lock as every other ecosystem');

  {
    final store = storeFromEnv(env);
    await store.open();
    final made = await store.create('pg-item', ['x']);
    final again = storeFromEnv(env);
    await again.open();
    final got = await again.get(made.id);
    ok(got != null && got.name == 'pg-item' && got.tags.join() == 'x' && got.id == made.id,
        'Postgres stores items across a reopen', '${got?.toJson()}');
    await store.close();
    await again.close();
  }

  // Replicas open the store at the same moment: proven on a database of its own (the race starts from no table), eight
  // opens at once, each on its own connection. CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the
  // advisory lock serialises them.
  {
    final admin = await Connection.open(PgStore.endpoint(database),
        settings: const ConnectionSettings(sslMode: SslMode.disable));
    await admin.execute('SET client_min_messages TO warning');
    // a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    await admin.execute('DROP DATABASE IF EXISTS golden_race_dart WITH (FORCE)');
    await admin.execute('CREATE DATABASE golden_race_dart');
    final race = database.replaceFirst(RegExp(r'/[^/]*$'), '/golden_race_dart');
    final stores = List.generate(8, (_) => storeFromEnv({'GOLDEN_DATABASE_URL': race}));
    final errors = <String>[];
    await Future.wait(stores.map((s) => s.open().catchError((Object e) => errors.add('$e'))));
    ok(errors.isEmpty, 'concurrent opens migrate the table once', errors.join('; '));
    await Future.wait(stores.map((s) => s.close().catchError((Object _) {})));
    await admin.execute('DROP DATABASE IF EXISTS golden_race_dart WITH (FORCE)');
    await admin.close();
  }

  // This path's own handler on Postgres: an item created through it is read back through a NEW runtime on a NEW store,
  // so the handler is on the database, not on memory.
  {
    Future<Runtime> installed() async {
      final rt = Runtime(settingsFromEnv({}), storeFromEnv(env), log: (_) {});
      await rt.open();
      return rt;
    }

    final first = await installed();
    final made = await buildHandler(first)(
        Request('POST', Uri.parse('http://localhost/items'), body: '{"name":"api-postgres","tags":["it"]}'));
    final madeBody = await made.readAsString();
    final id = (jsonDecode(madeBody) as Map<String, dynamic>)['id'];
    await first.close();
    final second = await installed();
    final got = await buildHandler(second)(Request('GET', Uri.parse('http://localhost/items/$id')));
    final gotBody = await got.readAsString();
    final item = jsonDecode(gotBody) as Map<String, dynamic>;
    ok(made.statusCode == 201 && got.statusCode == 200 && gotBody == madeBody && item['name'] == 'api-postgres' &&
        (item['tags'] as List<dynamic>).join() == 'it', 'the handler on Postgres',
        '${made.statusCode} $madeBody / ${got.statusCode} $gotBody');
    await second.close();
  }

  stdout.writeln('1..$_n');
  await stdout.flush();
  exit(_failed == 0 ? 0 : 1);
}
