// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Roundup",
    platforms: [.macOS(.v14)],
    products: [.library(name: "RoundupCore", targets: ["RoundupCore"])],
    targets: [
        .target(name: "RoundupCore"),
        .testTarget(name: "RoundupCoreTests", dependencies: ["RoundupCore"]),
    ]
)
