// swift-tools-version:6.0
import PackageDescription

// The portable core. The macOS app lives in App/ (its own package, so that
// this one stays dependency-free and builds on Linux).

let package = Package(
    name: "boid",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BoidCore", targets: ["BoidCore"]),
        .executable(name: "boidctl", targets: ["boidctl"]),
        .executable(name: "boidd", targets: ["boidd"]),
        .executable(name: "fakeagent", targets: ["fakeagent"]),
    ],
    targets: [
        // On Linux we link the system libsqlite3 through this module map.
        // On macOS BoidCore imports Apple's SQLite3 module directly.
        .systemLibrary(
            name: "CSQLite",
            path: "Sources/CSQLite",
            providers: [.apt(["libsqlite3-dev"])]
        ),
        .target(
            name: "BoidCore",
            dependencies: [
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
            ]
        ),
        .executableTarget(name: "boidctl", dependencies: ["BoidCore"]),
        .executableTarget(name: "boidd", dependencies: ["BoidCore"]),
        // Stands in for claude / codex / agy in tests and demo mode.
        .executableTarget(name: "fakeagent"),
        .testTarget(
            name: "BoidCoreTests",
            dependencies: ["BoidCore", "fakeagent", "boidctl", "boidd"],
            exclude: ["Fixtures"]
        ),
    ]
)
