// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Roundup",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RoundupCore", targets: ["RoundupCore"]),
        .executable(name: "roundup", targets: ["roundup"]),
    ],
    dependencies: [.package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0")],
    targets: [
        .target(name: "RoundupCore"),
        .executableTarget(name: "roundup", dependencies: [
            "RoundupCore", .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
        .testTarget(name: "RoundupCoreTests", dependencies: ["RoundupCore", "roundup"]),
    ]
)
