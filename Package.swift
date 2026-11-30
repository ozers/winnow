// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "winnow",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WinnowKit", targets: ["WinnowKit"]),
        .executable(name: "winnow", targets: ["WinnowCLI"]),
        .executable(name: "WinnowApp", targets: ["WinnowApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "WinnowKit"),
        .executableTarget(
            name: "WinnowCLI",
            dependencies: [
                "WinnowKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(name: "WinnowApp", dependencies: ["WinnowKit"]),
        .testTarget(name: "WinnowKitTests", dependencies: ["WinnowKit"]),
    ]
)
