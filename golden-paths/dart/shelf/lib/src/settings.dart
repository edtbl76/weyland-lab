// C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B268.
const serviceName = 'golden-dart-shelf';
const defaultGreeting = 'hello, weyland';
const emptyGreeting = 'GOLDEN_GREETING must not be empty';

class ConfigError implements Exception {
  ConfigError(this.message);
  final String message;
  @override
  String toString() => message;
}

class Settings {
  Settings(this.greeting);
  final String greeting;
}

Settings settingsFromEnv(Map<String, String> env) {
  final greeting = env['GOLDEN_GREETING'] ?? defaultGreeting;
  if (greeting.trim().isEmpty) throw ConfigError(emptyGreeting);
  return Settings(greeting);
}
