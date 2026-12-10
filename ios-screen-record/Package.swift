// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ios-screen-record",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ios-screen-record", path: "Sources")
    ]
)
