// swift-tools-version: 5.10
import PackageDescription

// Generated workspace is assembled by Tools/xtool.sh.
let package = Package(
    name: "Recorder",
    platforms: [.iOS("18.0")],
    products: [.library(name: "Recorder", targets: ["Recorder"])],
    dependencies: [.package(path: "Engines")],
    targets: [
        .target(name: "RecorderCore", path: "Core"),
        .target(name: "Recorder", dependencies: [
            "RecorderCore",
            .product(name: "LocalText", package: "Engines"),
            .product(name: "LocalSpeech", package: "Engines")
        ], path: "App")
    ]
)
