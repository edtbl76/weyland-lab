// C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B268.

/// The service identity carried in the `/hello` payload — one token the scaffolder rewrites.
public let serviceName = "golden-swift-vapor-app"
public let defaultGreeting = "hello, weyland"
public let emptyGreeting = "GOLDEN_GREETING must not be empty"

public struct ConfigError: Error, CustomStringConvertible {
    public let description: String
    public init(description: String) { self.description = description }
}

public struct Settings: Sendable {
    public let greeting: String

    public static func fromEnv(_ env: [String: String]) throws -> Settings {
        let greeting = env["GOLDEN_GREETING"] ?? defaultGreeting
        if greeting.trimmingCharacters(in: .whitespaces).isEmpty { throw ConfigError(description: emptyGreeting) }
        return Settings(greeting: greeting)
    }
}
