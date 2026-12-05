// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "L-Sweep",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "SweepCore"),
        .executableTarget(name: "LSweep", dependencies: ["SweepCore"]),
        .testTarget(name: "SweepCoreTests", dependencies: ["SweepCore"]),
    ]
)
