// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeverSleep",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "WakeCore"),
        .executableTarget(name: "NeverSleep", dependencies: ["WakeCore"]),
        .executableTarget(name: "LidGuard", dependencies: ["WakeCore"]),
        .testTarget(name: "WakeCoreTests", dependencies: ["WakeCore"]),
    ]
)
