// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "boid",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BoidCore", targets: ["BoidCore"]),
        .executable(name: "boidctl", targets: ["boidctl"]),
        .executable(name: "BoidApp", targets: ["BoidApp"]),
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
        // SwiftUI shell. Builds only on macOS; on Linux it compiles to a stub.
        .executableTarget(name: "BoidApp", dependencies: ["BoidCore"]),
        .testTarget(
            name: "BoidCoreTests",
            dependencies: ["BoidCore"],
            exclude: ["Fixtures"]
        ),
    ]
)
