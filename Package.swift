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
    targets: [
        .target(
            name: "AgentPulseCore",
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
            dependencies: ["AgentPulseCore"],
            path: "Tests/AgentPulseCoreTests"
        ),
    ]
)
