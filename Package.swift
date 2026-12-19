// swift-tools-version: 5.7
import PackageDescription

let package = Package(name: "RBSync", platforms: [.macOS(.v12)], products: [
    .executable(name: "rb-sync", targets: ["RBSyncCLI"])
], targets: [
    .target(name: "RBSyncCore", path: "Sources/Core"),
    .executableTarget(name: "RBSyncCLI", dependencies: ["RBSyncCore"], path: "Sources/CLI"),
    .testTarget(name: "RBSyncTests", dependencies: ["RBSyncCore"], path: "Tests")
])
