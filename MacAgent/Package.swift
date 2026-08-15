// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PadDeckAgent",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "PadDeckAgent",
            path: "Sources/PadDeckAgent"
        )
    ]
)
