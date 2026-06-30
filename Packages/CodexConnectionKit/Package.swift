// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CodexConnectionKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "CodexConnectionKit",
            targets: ["CodexConnectionKit"]
        ),
        .executable(
            name: "codex-connection-cli",
            targets: ["CodexConnectionCLI"]
        )
    ],
    dependencies: [
        .package(
            url: "https://github.com/CocoaLumberJack/CocoaLumberJack.git",
            from: "3.9.1"
        )
    ],
    targets: [
        .target(
            name: "CodexConnectionKit",
            dependencies: [
                .product(name: "CocoaLumberjackSwift", package: "CocoaLumberJack")
            ]
        ),
        .executableTarget(
            name: "CodexConnectionCLI",
            dependencies: ["CodexConnectionKit"]
        ),
        .testTarget(
            name: "CodexConnectionKitTests",
            dependencies: ["CodexConnectionKit"]
        )
    ]
)
