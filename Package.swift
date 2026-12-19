// swift-tools-version: 6.2
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "micu-gemini",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "MicuCore",
            targets: ["MicuCore"]
        ),
        .executable(
            name: "micu-gemini",
            targets: ["MicuApp"]
        ),
        .executable(
            name: "MicuInput",
            targets: ["MicuInput"]
        )
    ],
    targets: [
        .target(
            name: "MicuCore"
        ),
        .target(name: "MicuInputBridge"),
        .target(name: "MicuAX"),
        .executableTarget(name: "MicuInput", dependencies: ["MicuInputBridge"]),
        .executableTarget(
            name: "MicuApp",
            dependencies: ["MicuCore", "MicuInputBridge", "MicuAX"]
        ),
        .testTarget(
            name: "MicuCoreTests",
            dependencies: ["MicuCore", "MicuInputBridge"]
        )
    ]
)
