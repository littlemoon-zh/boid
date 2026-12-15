// swift-tools-version:6.0
import PackageDescription

// The macOS app. Depends on the core package one level up and on Sparkle
// for auto-updates. Build it with scripts/package-app.sh to get boid.app.
let package = Package(
    name: "BoidApp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "BoidApp", targets: ["BoidApp"]),
    ],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.4"),
    ],
    targets: [
        .executableTarget(
            name: "BoidApp",
            dependencies: [
                .product(name: "BoidCore", package: "boid"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            resources: [.process("Logos")],
            linkerSettings: [
                // Find Sparkle.framework inside boid.app/Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "BoidAppTests", dependencies: [
            "BoidApp",
            .product(name: "BoidCore", package: "boid"),
        ]),
    ]
)
