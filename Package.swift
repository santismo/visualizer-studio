// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "VisualizerStudio",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "VisualizerStudio", targets: ["VisualizerStudio"])
    ],
    targets: [
        .target(
            name: "TelemetryBridge",
            path: "Sources/TelemetryBridge",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "VisualizerStudio",
            dependencies: ["TelemetryBridge"],
            path: "Sources/VisualizerStudio"
        )
    ]
)
