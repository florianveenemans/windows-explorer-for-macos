// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Explorer",
    platforms: [.macOS("15.0")],
    targets: [
        // File logic without UI, so it can be tested.
        .target(name: "ExplorerCore", path: "Sources/ExplorerCore"),
        .executableTarget(name: "Explorer", dependencies: ["ExplorerCore"], path: "Sources/Explorer"),
        .testTarget(name: "ExplorerCoreTests", dependencies: ["ExplorerCore"], path: "Tests/ExplorerCoreTests"),
    ]
)
