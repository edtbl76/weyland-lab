// swift-tools-version:5.10
// The integration tier of the Swift golden path (B268): this path plus the Postgres client, a package of its own
// because Swift has no optional dependencies; the image builds the service package alone, so it never carries
// PostgresNIO. ItemsBackends runs the Postgres tests and prints TAP (the integration-swift CI step).
import PackageDescription

// A path dependency's identity is its directory's name (vapor-app here, the service's own name once scaffolded).
let servicePackage = Context.packageDirectory.split(separator: "/").dropLast().last.map(String.init) ?? "vapor-app"

let package = Package(
    name: "golden-swift-vapor-app-integration",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.100.0"),
        // owner-approved 1.33.3 (2026-11-07)
        .package(url: "https://github.com/vapor/postgres-nio.git", exact: "1.33.3"),
    ],
    targets: [
        .executableTarget(
            name: "ItemsBackends",
            dependencies: [
                .product(name: "App", package: servicePackage),
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "XCTVapor", package: "vapor"),
            ]
        ),
    ]
)
