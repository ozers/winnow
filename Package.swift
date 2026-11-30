// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "winnow",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WinnowKit", targets: ["WinnowKit"]),
        .executable(name: "winnow", targets: ["WinnowCLI"]),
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
        .testTarget(name: "WinnowKitTests", dependencies: ["WinnowKit"]),
    ]
)
