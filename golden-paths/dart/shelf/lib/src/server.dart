// The process (B268): startup refusal (C6), the store opens before serving, and the graceful stop (C8). Dart sees
// SIGTERM directly (ProcessSignal.sigterm.watch). HttpServer.close() stops accepting but returns at once, while
// requests are still running (probed: closing the store then cut the request in flight), so the stop waits until the
// server reports no active connection before the store closes. main() then returns and the VM exits with 0 once its
// event loop is empty.
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf_io.dart' as shelf_io;

import 'app.dart';
import 'runtime.dart';
import 'settings.dart';

Future<void> serve(Map<String, String> env) async {
  final Runtime rt;
  try {
    rt = Runtime.fromEnv(env);
  } on ConfigError catch (e) {
    stderr.writeln(jsonEncode({'event': 'startup_refused', 'error': '$e'}));
    exit(1);
  }
  final stop = ProcessSignal.sigterm.watch().first;
  await rt.open();
  final server = await shelf_io.serve(buildHandler(rt), InternetAddress.anyIPv4, int.parse(env['PORT'] ?? '8080'));
  rt.log(jsonEncode({'event': 'started', 'service': serviceName}));
  await stop;
  rt.draining();
  await server.close();
  while (server.connectionsInfo().active > 0) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  await rt.close();
  rt.log('{"event":"store_closed"}');
  // No exit(): the SDK's flush and shutdown return nothing to await while its exporter is still sending, so the
  // process ends when the event loop is empty, after that last export completes.
  rt.tracing?.shutdown();
}
