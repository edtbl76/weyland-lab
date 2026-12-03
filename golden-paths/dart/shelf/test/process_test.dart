// Deep contract v2 (B268), for real: the compiled server as a child process: start and stop (SIGTERM), the startup
// refusals (C6), the drain (C8) and an exported span (C11).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

late String exe;

Future<int> freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}

class Server {
  Server(this.process, this.port, this.out);
  final Process process;
  final int port;
  final StringBuffer out;
  int? exitCode;
}

Future<Server> start([Map<String, String> env = const {}]) async {
  final port = await freePort();
  final p = await Process.start(exe, [], environment: {...env, 'PORT': '$port'});
  final s = Server(p, port, StringBuffer());
  p.stdout.transform(utf8.decoder).listen(s.out.write);
  p.stderr.transform(utf8.decoder).listen(s.out.write);
  unawaited(p.exitCode.then((c) => s.exitCode = c));
  return s;
}

Future<int> status(int port, String path) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  try {
    final resp = await (await client.get('127.0.0.1', port, path)).close().timeout(const Duration(seconds: 5));
    await resp.drain<void>();
    return resp.statusCode;
  } on Object {
    return 0;
  } finally {
    client.close(force: true);
  }
}

Future<bool> waitReady(Server s) async {
  for (var i = 0; i < 240; i++) {
    if (s.exitCode != null) return false;
    if (await status(s.port, '/ready') == 200) return true;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return false;
}

Future<bool> waitExit(Server s) async {
  for (var i = 0; i < 600; i++) {
    if (s.exitCode != null) return true;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return false;
}

void main() {
  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('golden-dart');
    exe = '${dir.path}/server';
    final built = await Process.run(Platform.resolvedExecutable, ['compile', 'exe', 'bin/server.dart', '-o', exe]);
    expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
  });

  test('C8: serves until stopped (SIGTERM), then closes the store', () async {
    final s = await start();
    addTearDown(() => s.process.kill(ProcessSignal.sigkill));
    expect(await waitReady(s), isTrue, reason: '${s.out}');
    expect('${s.out}', contains('"event":"started"'));
    s.process.kill(ProcessSignal.sigterm);
    expect(await waitExit(s), isTrue, reason: '${s.out}');
    expect(s.exitCode, 0, reason: '${s.out}');
    expect('${s.out}', contains('"event":"store_closed"'));
  });

  test('C6: startup refuses bad configuration and exits', () async {
    final cases = {
      'GOLDEN_GREETING': [' ', 'GOLDEN_GREETING must not be empty'],
      'GOLDEN_DATABASE_URL': ['postgresql://x', 'GOLDEN_DATABASE_URL is set but this build has no'],
    };
    for (final c in cases.entries) {
      final s = await start({c.key: c.value[0]});
      expect(await waitExit(s), isTrue, reason: c.key);
      expect(s.exitCode, 1, reason: '${s.out}');
      expect('${s.out}', contains(c.value[1]));
      expect('${s.out}', isNot(contains('"event":"started"')));
    }
  });

  test('C8: a graceful stop drains an in-flight request before the store closes', () async {
    final gate = await Directory.systemTemp.createTemp('golden-gate');
    final s = await start({'GOLDEN_TEST_ROUTES': '1', 'GOLDEN_SLOW_GATE': gate.path});
    addTearDown(() => s.process.kill(ProcessSignal.sigkill));
    expect(await waitReady(s), isTrue, reason: '${s.out}');
    final client = HttpClient();
    final slow = client.get('127.0.0.1', s.port, '/slow').then((r) => r.close()).then((resp) async {
      return [resp.statusCode, await resp.transform(utf8.decoder).join()];
    });
    for (var i = 0; i < 200 && !File('${gate.path}/entered').existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(File('${gate.path}/entered').existsSync(), isTrue);
    s.process.kill(ProcessSignal.sigterm);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect('${s.out}', isNot(contains('store_closed'))); // the store stays open while a request is in flight
    File('${gate.path}/release').createSync();
    expect(await slow.timeout(const Duration(seconds: 20)), [200, '{"done":true}']);
    client.close(force: true);
    expect(await waitExit(s), isTrue, reason: '${s.out}');
    expect('${s.out}', contains('store_closed'));
  });

  test('C11: a request exports a server span over OTLP/HTTP', () async {
    final bodies = <List<int>>[];
    final receiver = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    receiver.listen((req) async {
      final body = await req.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      if (req.uri.path == '/v1/traces') bodies.add(body);
      req.response.statusCode = 200;
      await req.response.close();
    });
    addTearDown(() => receiver.close(force: true));
    final s = await start({'OTEL_EXPORTER_OTLP_ENDPOINT': 'http://127.0.0.1:${receiver.port}'});
    addTearDown(() => s.process.kill(ProcessSignal.sigkill));
    expect(await waitReady(s), isTrue, reason: '${s.out}');
    expect(await status(s.port, '/health'), 200);
    s.process.kill(ProcessSignal.sigterm);
    expect(await waitExit(s), isTrue, reason: '${s.out}');
    var text = '';
    for (var i = 0; i < 100 && !text.contains('GET /health'); i++) {
      text = bodies.map((b) => latin1.decode(b.where((c) => c != 0).toList())).join();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(text, contains('golden-dart-shelf'), reason: '${s.out}'); // the service is named
    expect(text, contains('GET /health')); // the span is named by the route
  });
}
