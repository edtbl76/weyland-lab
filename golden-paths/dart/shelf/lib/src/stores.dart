// C7: the store the env asks for. Dart has no optional dependencies, so the Postgres store is registered by the
// integration package (integration/, this package + postgres); the image's build never carries one, and a configured
// GOLDEN_DATABASE_URL is a startup failure there, never a silent fallback to memory. B268.
import 'settings.dart';
import 'store.dart';

const withoutBackends = 'GOLDEN_DATABASE_URL is set but this build has no Postgres store';

/// Set by the integration package (registerPostgresStore); null in the image's build.
ItemStore Function(String url)? _postgresStore;

void registerPostgresStore(ItemStore Function(String url) make) => _postgresStore = make;

/// What a configured backend needs and this build lacks.
List<String> missingBackends() => _postgresStore == null ? ['postgres'] : [];

ItemStore storeFromEnv(Map<String, String> env) {
  final url = env['GOLDEN_DATABASE_URL'] ?? '';
  if (url.isEmpty) return MemoryStore();
  final make = _postgresStore;
  if (make == null) throw ConfigError('$withoutBackends (missing: ${missingBackends().join(', ')})');
  return make(url);
}
