// swift-tools-version: 6.4
import PackageDescription

let librarySwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let executableSwiftSettings: [SwiftSetting] = librarySwiftSettings + [
    .defaultIsolation(MainActor.self),
]

let package = Package(
    name: "SwiftFFmpeg",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "SwiftFFmpegCore", targets: ["SwiftFFmpegCore"]),
        .executable(name: "swift-ffmpeg", targets: ["swift-ffmpeg"]),
    ],
    targets: [
        .target(
            name: "SwiftFFmpegCore",
            swiftSettings: librarySwiftSettings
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
    ]
)
