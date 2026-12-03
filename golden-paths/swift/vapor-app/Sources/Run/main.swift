// Golden-path entrypoint (Swift/Vapor, B268): the service on $PORT (default 8080); SIGTERM drains and stops.
import App

try await GoldenServer.run()
