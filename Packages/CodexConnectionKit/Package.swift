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
    targets: [
        .target(
            name: "CodexConnectionKit"
        ),
        .executableTarget(
            name: "CodexConnectionCLI",
            dependencies: ["CodexConnectionKit"]
        )
    ]
)
