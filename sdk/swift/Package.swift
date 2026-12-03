// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KelivelaOpen",
    platforms: [.macOS(.v13)],
    products: [.library(name: "KelivelaOpen", targets: ["KelivelaOpen"])],
    targets: [
        .target(name: "KelivelaOpen"),
        .testTarget(name: "KelivelaOpenTests", dependencies: ["KelivelaOpen"]),
    ]
)
