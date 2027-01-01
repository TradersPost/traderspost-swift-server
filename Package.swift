// swift-tools-version:6.0

import PackageDescription

let package = Package(
    name: "traderspost-swift-server",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/TradersPost/traderspost-swift-relay", .upToNextMinor(from: "0.1.0")),
        .package(url: "https://github.com/TradersPost/traderspost-swift-sdk", .upToNextMinor(from: "0.7.0")),
        .package(url: "https://github.com/vapor/postgres-nio", from: "1.25.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl", from: "2.30.0"),
        .package(url: "https://github.com/apple/swift-log", from: "1.6.0"),
    ],
    targets: [
        .target(
            name: "App",
            dependencies: [
                .product(name: "TradersPostRelay", package: "traderspost-swift-relay"),
                .product(name: "TradersPost", package: "traderspost-swift-sdk"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .executableTarget(name: "Main", dependencies: ["App"]),
        .testTarget(name: "AppTests", dependencies: ["App"]),
    ]
)
