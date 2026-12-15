// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "pulse",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "pulse", targets: ["Pulse"]),
    ],
    dependencies: [
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.6.0")
    ],
    targets: [
        .target(
            name: "PulseCore",
            dependencies: [.product(name: "libzstd", package: "zstd")],
            path: "Sources/PulseCore",
            exclude: ["Resources"]
        ),
        .executableTarget(
            name: "Pulse",
            dependencies: ["PulseCore"],
            path: "Sources/Pulse"
        ),
        .testTarget(
            name: "PulseCoreTests",
            dependencies: ["PulseCore", .product(name: "libzstd", package: "zstd")],
            path: "Tests/PulseCoreTests"
        ),
    ]
)
