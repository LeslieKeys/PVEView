// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PVEView",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "PVEView", targets: ["PVEView"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.31.0")
    ],
    targets: [
        .executableTarget(
            name: "PVEView",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "NIOTLS", package: "swift-nio")
            ],
            resources: [.copy("Resources/WebClient")]
        )
    ]
)
