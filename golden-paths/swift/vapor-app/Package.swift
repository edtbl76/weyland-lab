// swift-tools-version:5.10
// Golden path — Swift / Vapor (server-side Swift, swift.org Linux toolchain — NOT iOS).
//
// WHY THE DIRECTORY IS `vapor-app`, NOT `vapor`: SwiftPM 6.0 derives a filesystem package's identity
// from its DIRECTORY basename. A directory named `vapor` collides with the `vapor` dependency's
// identity, and SwiftPM then reports the package as depending on itself — "cyclic dependency
// golden-swift-vapor -> golden-swift-vapor requires tools-version 6.0 or later" (at tools < 6.0) or
// "product 'XCTVapor' ... not found in package 'vapor'" (at 6.0, because it searches THIS package for
// XCTVapor). Proven by isolation: the identical package builds cleanly from any dir NOT named `vapor`.
// There is no manifest-level identity override, so the fix is the directory name. Do NOT rename it back.
//
// Runnable, ephemeral, extendable. Conforms to the golden-path contract
// (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Scaffold FROM it:
//   scripts/new-service.sh swift/vapor-app <your-service>
//
// Two test targets on the one `swift test` runner:
//   AppTests       — deep contract v2 (B268): in-process through XCTVapor (ContractTests) and the built Run binary
//                    for real (ProcessTests).
//   SelfCheckTests — the deliberately-failing lane probe. Gated by GOLDEN_SELFCHECK=1 so a
//                    bare `swift test` SKIPS it (all green); the lane runs it with
//                    `GOLDEN_SELFCHECK=1 swift test --filter SelfCheckTests` and it FAILS.
import PackageDescription

let package = Package(
    name: "golden-swift-vapor-app",
    platforms: [.macOS(.v13)],
    // App as a library: integration/ (the Postgres tier, a package of its own) imports it
    products: [.library(name: "App", targets: ["App"])],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", from: "4.100.0"),
        // C11 (B268, owner-approved): OpenTelemetry over OTLP/HTTP
        .package(url: "https://github.com/swift-otel/swift-otel.git", exact: "1.6.0"),
        // already in Vapor's tree (Package.resolved pins them); declared because App imports Tracing and ServiceLifecycle
        .package(url: "https://github.com/apple/swift-distributed-tracing.git", from: "1.1.0"),
        .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.0.0"),
        // held for the 14-day rule (swift-otel would resolve 2.13.3 and 1.42.1, both under 14 days old); not used directly
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", exact: "2.13.0"),
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.41.0"),
        // swift-otel needs swift-distributed-tracing 1.7+, which absorbed ServiceContextModule; swift-service-context 1.3
        // (Vapor's) still declares it too ("conflicting name"); 1.4+ defers to tracing. 1.5.1: the newest 14+ days old.
        .package(url: "https://github.com/apple/swift-service-context.git", exact: "1.5.1"),
    ],
    targets: [
        .target(
            name: "App",
            dependencies: [
                .product(name: "Vapor", package: "vapor"),
                .product(name: "OTel", package: "swift-otel"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            ]
        ),
        .executableTarget(
            name: "Run",
            dependencies: [
                .target(name: "App"),
            ]
        ),
        .testTarget(
            name: "AppTests",
            dependencies: [
                .target(name: "App"),
                .product(name: "XCTVapor", package: "vapor"),
            ]
        ),
        .testTarget(
            name: "SelfCheckTests",
            dependencies: [
                .target(name: "App"),
            ]
        ),
    ]
)
