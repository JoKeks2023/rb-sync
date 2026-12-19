// swift-tools-version: 5.7
import PackageDescription
let package = Package(name: "RBSync", platforms: [.macOS(.v12)], products: [
    .executable(name: "rb-sync", targets: ["RBSync"])
], targets: [
    .executableTarget(name: "RBSync", path: "Sources"),
    .testTarget(name: "SyncTests", dependencies: ["RBSync"], path: "Tests")
])
