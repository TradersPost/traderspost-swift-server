// swift-tools-version:6.0

import PackageDescription

let package = Package(
    name: "traderspost-swift-server",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/TradersPost/traderspost-swift-sdk", .upToNextMinor(from: "0.6.0")),
        .package(url: "https://github.com/hummingbird-project/hummingbird", from: "2.0.0"),
        .package(url: "https://github.com/swift-server/async-http-client", from: "1.24.0"),
    ],
    targets: [
        .target(
            name: "App",
            dependencies: [
                .product(name: "TradersPost", package: "traderspost-swift-sdk"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
            ]
        ),
        .executableTarget(name: "Main", dependencies: ["App"]),
        .testTarget(
            name: "AppTests",
            dependencies: [
                "App",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ]
        ),
    ]
)
