// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RecorderCore",
    platforms: [.iOS("18.0"), .macOS(.v13)],
    products: [.library(name: "RecorderCore", targets: ["RecorderCore"])],
    targets: [
        .target(name: "RecorderCore", path: "Core"),
        .testTarget(name: "RecorderCoreTests", dependencies: ["RecorderCore"], path: "Tests/RecorderCoreTests")
    ]
)
