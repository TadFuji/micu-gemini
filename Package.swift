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
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
        ),
        .target(
            name: "MicuCore"
        ),
        .target(name: "MicuInputBridge"),
        .target(name: "MicuAX"),
        .executableTarget(name: "MicuInput", dependencies: ["MicuInputBridge"]),
        .executableTarget(
            name: "MicuApp",
            dependencies: ["MicuCore", "MicuInputBridge", "MicuAX", "Sparkle"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(
            name: "MicuCoreTests",
            dependencies: ["MicuCore", "MicuInputBridge"]
        )
    ]
)
