// The runtime (C7): settings, the store, the metrics, readiness, the log and the tracer. The server builds one from
// the env; the tests build their own. B268.
import 'dart:io';

import 'metrics.dart';
import 'settings.dart';
import 'store.dart';
import 'stores.dart';
import 'tracing.dart';

void _stdoutLine(String line) => stdout.writeln(line);

class Runtime {
  Runtime(this.settings, this.store, {void Function(String)? log, this.testRoutes = false, this.tracing})
      : log = log ?? _stdoutLine;

  /// C6 + C7 from the env: refuses a bad configuration before anything serves.
  factory Runtime.fromEnv(Map<String, String> env) => Runtime(settingsFromEnv(env), storeFromEnv(env),
      testRoutes: env['GOLDEN_TEST_ROUTES'] == '1', tracing: Tracing.fromEnv(env));

  final Settings settings;
  final ItemStore store;
  final void Function(String) log;
  final bool testRoutes;
  final Tracing? tracing;
  final metrics = Metrics();
  bool ready = false;

  /// C8: the store opens, then ready.
  Future<void> open() async {
    await store.open();
    ready = true;
  }

  /// C8: the stop has begun.
  void draining() => ready = false;

  Future<void> close() async {
    ready = false;
    await store.close();
  }
}
