// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "agent-pulse",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "agent-pulse", targets: ["AgentPulse"]),
    ],
    dependencies: [
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.6.0")
    ],
    targets: [
        .target(
            name: "AgentPulseCore",
            dependencies: [.product(name: "libzstd", package: "zstd")],
            path: "Sources/AgentPulseCore",
            exclude: ["Resources"]
        ),
        .executableTarget(
            name: "AgentPulse",
            dependencies: ["AgentPulseCore"],
            path: "Sources/AgentPulse"
        ),
        .testTarget(
            name: "AgentPulseCoreTests",
            dependencies: ["AgentPulseCore", .product(name: "libzstd", package: "zstd")],
            path: "Tests/AgentPulseCoreTests"
        ),
    ]
)
