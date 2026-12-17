// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HarnessGauge",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "HarnessGauge", path: "Sources/HarnessGauge"),
        .testTarget(name: "HarnessGaugeTests", dependencies: ["HarnessGauge"], path: "Tests/HarnessGaugeTests"),
    ]
)
