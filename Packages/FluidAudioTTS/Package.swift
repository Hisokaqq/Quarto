// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FluidAudioTTS",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "FluidAudioTTS",
            targets: ["FluidAudioTTS"]
        )
    ],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio",
            from: "0.18.8",
            traits: ["TTS", "NemoTextProcessing"]
        )
    ],
    targets: [
        .target(
            name: "FluidAudioTTS",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio")
            ]
        )
    ]
)
