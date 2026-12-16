// swift-tools-version: 6.4
import PackageDescription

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
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .executableTarget(
            name: "swift-ffmpeg",
            dependencies: ["SwiftFFmpegCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "SwiftFFmpegTests",
            dependencies: ["SwiftFFmpegCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
