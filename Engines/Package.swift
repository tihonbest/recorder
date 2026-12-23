// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Engines",
    platforms: [.iOS("18.0")],
    products: [
        .library(name: "LocalText", targets: ["LocalText"]),
        .library(name: "LocalSpeech", targets: ["LocalSpeech"])
    ],
    targets: [
        .binaryTarget(name: "LlamaFramework",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b5046/llama-b5046-xcframework.zip",
            checksum: "c19be78b5f00d8d29a25da41042cb7afa094cbf6280a225abe614b03b20029ab"),
        .binaryTarget(name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/v1.8.2/whisper-v1.8.2-xcframework.zip",
            checksum: "3ffeec1df254d908f01ee3d87bf0aedb8fbc8f29cbf50dc8702741bb85381385"),
        .target(name: "LocalText", dependencies: ["LlamaFramework"]),
        .target(name: "LocalSpeech", dependencies: ["whisper"])
    ]
)
