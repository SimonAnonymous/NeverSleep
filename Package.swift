// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeverSleep",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "WakeCore"),
        .target(name: "LidEvents"),
        .executableTarget(name: "NeverSleep", dependencies: ["WakeCore", "LidEvents"]),
        .target(name: "LidService", dependencies: ["WakeCore"]),
        .executableTarget(name: "LidGuard", dependencies: ["LidService"]),
        .executableTarget(name: "NeverSleepCLI", dependencies: ["WakeCore", "LidService"]),
        .testTarget(name: "NeverSleepCLITests", dependencies: ["NeverSleepCLI"]),
        .testTarget(name: "WakeCoreTests", dependencies: ["WakeCore"]),
    ]
)
