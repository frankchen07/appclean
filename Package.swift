// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "appclean",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "appclean", targets: ["appclean"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "AppCleanCore"),
        .executableTarget(
            name: "appclean",
            dependencies: [
                "AppCleanCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(name: "AppCleanUI", dependencies: ["AppCleanCore"]),
        .testTarget(name: "AppCleanCoreTests", dependencies: ["AppCleanCore"]),
    ]
)
