// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "CicadaASR",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/Neywa-Labs/mlx-audio-swift.git", revision: "ea001a1087a813abd1d73d7267fb9f807bddb319"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.33.0")
    ],
    targets: [
        .executableTarget(name: "CicadaASR", dependencies: [
            .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
            .product(name: "MLX", package: "mlx-swift")
        ])
    ],
    swiftLanguageModes: [.v5]
)
