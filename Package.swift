// swift-tools-version: 6.4
import PackageDescription

let librarySwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let executableSwiftSettings: [SwiftSetting] = librarySwiftSettings

let package = Package(
    name: "SwiftFFmpeg",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "SwiftFFmpegCore", targets: ["SwiftFFmpegCore"]),
        .library(name: "SwiftFFmpegGPU", targets: ["SwiftFFmpegGPU"]),
        .executable(name: "swift-ffmpeg", targets: ["swift-ffmpeg"]),
        .executable(name: "swift-ffmpeg-bench", targets: ["swift-ffmpeg-bench"]),
    ],
    targets: [
        .target(
            name: "SwiftFFmpegCore",
            swiftSettings: librarySwiftSettings
        ),
        .target(
            name: "SwiftFFmpegGPU",
            swiftSettings: librarySwiftSettings
        ),
        .executableTarget(
            name: "swift-ffmpeg-bench",
            dependencies: ["SwiftFFmpegGPU"],
            swiftSettings: executableSwiftSettings
        ),
        .executableTarget(
            name: "swift-ffmpeg",
            dependencies: ["SwiftFFmpegCore"],
            swiftSettings: executableSwiftSettings
        ),
        .testTarget(
            name: "SwiftFFmpegTests",
            dependencies: ["SwiftFFmpegCore"],
            swiftSettings: librarySwiftSettings
        ),
        .testTarget(
            name: "SwiftFFmpegGPUTests",
            dependencies: ["SwiftFFmpegGPU"],
            swiftSettings: librarySwiftSettings
        ),
    ]
)
