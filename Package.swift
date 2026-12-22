// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "FileOrganizer",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Qwen 3.5 runs inside the app with Apple's MLX (on the Mac's GPU)
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.32.3"), traits: []),
        .package(url: "https://github.com/huggingface/swift-huggingface", from: "0.9.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.0"),
        // hearing (Parakeet), noticing when someone stops talking (Silero) and a natural voice (Kokoro), on the Neural Engine
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.8", traits: ["TTS", "NemoTextProcessing"]),
    ],
    targets: [
        .executableTarget(
            name: "FileOrganizer",
            dependencies: [
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/FileOrganizer",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
