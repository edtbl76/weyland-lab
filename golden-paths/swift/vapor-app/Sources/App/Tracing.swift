// C11: OpenTelemetry (swift-otel) over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set; the spans come from
// swift-distributed-tracing in the middleware. swift-otel's exporters are a Service, run in a ServiceGroup and shut
// down gracefully (which flushes) after the store has closed. Unset: no tracer at all. B268.
import Logging
import OTel
import ServiceLifecycle

public final class Tracing: @unchecked Sendable {
    private let group: ServiceGroup
    private var task: Task<Void, Error>?

    private init(group: ServiceGroup) { self.group = group }

    /// The tracer the env asks for, or nil when no endpoint is configured.
    public static func fromEnv(_ env: [String: String]) throws -> Tracing? {
        guard let endpoint = env["OTEL_EXPORTER_OTLP_ENDPOINT"], !endpoint.isEmpty else { return nil }
        var config = OTel.Configuration.default
        config.serviceName = env["OTEL_SERVICE_NAME"] ?? serviceName
        config.logs.enabled = false      // Vapor keeps its own logging
        config.metrics.enabled = false   // /metrics is the Prometheus endpoint
        let service = try OTel.bootstrap(configuration: config, environment: env)
        return Tracing(group: ServiceGroup(services: [service], logger: Logger(label: "golden.otel")))
    }

    func start() { task = Task { [group] in try await group.run() } }

    func shutdown() async {
        await group.triggerGracefulShutdown()
        _ = try? await task?.value
    }
}
