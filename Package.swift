// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "eLuka",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "eLuka", path: "Sources/eLuka")
    ]
)
