import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import System
import VideoToolbox

public enum VideoColorMatrix: String, Sendable {
    case bt601
    case bt709

    public init?(ffmpegValue: String) {
        switch ffmpegValue.lowercased() {
        case "bt601", "smpte170m", "bt470bg": self = .bt601
        case "bt709": self = .bt709
        default: return nil
        }
    }
}

public struct DiagnosticContext: Sendable {
    private final class WarnStore: Sendable {
        let seen = Mutex<Set<String>>([])
    }

    @TaskLocal
    public static var current = DiagnosticContext(level: .info)

    public let level: LogLevel
    private let warnStore: WarnStore

    public init(level: LogLevel = .info) {
        self.level = level
        self.warnStore = WarnStore()
    }

    public func emit(_ messageLevel: LogLevel, prefix: String? = nil, _ message: String) {
        guard level != .quiet, messageLevel <= level else { return }
        let line =
            if let prefix, !prefix.isEmpty {
                "\(prefix): \(message)\n"
            } else {
                "\(message)\n"
            }
        FileHandle.standardError.write(Data(line.utf8))
    }

    public func warnOnce(key: String, _ message: String) {
        let shouldEmit = warnStore.seen.withLock { seen -> Bool in
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
        if shouldEmit {
            emit(.warning, message)
        }
    }
}

public enum OutputStaging {
    /// Resolves destination URL (`nil` for `pipe:1` / `-`), enforcing `-y` / `-n` / default overwrite semantics.
    public static func prepareDestination(
        path: String,
        overwrite: Bool?,
        allowPipe: Bool = false
    ) throws -> URL? {
        if path == "-" || path == "pipe:1" {
            guard allowPipe else {
                throw FFmpegError.unsupportedFormat(
                    "pipe:1 output is not supported for this output target.")
            }
            return nil
        }
        let destination = URL(filePath: path)
        let files = FileManager.default
        if files.fileExists(atPath: destination.path(percentEncoded: false)) {
            switch overwrite {
            case false:
                throw FFmpegError.outputCancelledExisting(path)
            case nil:
                throw FFmpegError.outputAlreadyExists(path)
            case true:
                break
            }
        }
        let parent = destination.deletingLastPathComponent()
        if !parent.path(percentEncoded: false).isEmpty {
            try files.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        return destination
    }

    public static func stageAndPublish(
        to destination: URL,
        overwrite: Bool?,
        body: (URL) async throws -> Void
    ) async throws {
        let pathString = destination.path(percentEncoded: false)
        _ = try prepareDestination(path: pathString, overwrite: overwrite, allowPipe: false)

        let files = FileManager.default
        let tempDir = destination.deletingLastPathComponent()
            .appending(component: ".swift-ffmpeg-" + UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: tempDir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: tempDir) }

        let staged = tempDir.appending(component: destination.lastPathComponent)
        try await body(staged)

        if overwrite == true && files.fileExists(atPath: pathString) {
            _ = try files.replaceItemAt(destination, withItemAt: staged)
        } else {
            try files.linkItem(at: staged, to: destination)
        }
    }

    public static func openWritableDescriptor(
        path: String,
        overwrite: Bool?
    ) throws -> (fd: FileDescriptor, shouldClose: Bool) {
        if path == "-" || path == "pipe:1" {
            return (.standardOutput, false)
        }
        let filePath = FilePath(path)
        let options: FileDescriptor.OpenOptions
        if overwrite == true {
            options = [.create, .truncate]
        } else {
            options = [.create, .exclusiveCreate]
        }
        do {
            let fd = try FileDescriptor.open(
                filePath,
                .writeOnly,
                options: options,
                permissions: [.ownerReadWrite, .groupRead, .otherRead]
            )
            return (fd, true)
        } catch Errno.fileExists {
            if overwrite == false {
                throw FFmpegError.outputCancelledExisting(path)
            }
            throw FFmpegError.outputAlreadyExists(path)
        } catch let errno as Errno {
            throw FFmpegError.ioError(operation: "open output \(path)", errno: errno)
        }
    }
}

public enum AssetReaderGuard {
    public static func verifyCompleted(_ reader: AVAssetReader, context: String) throws {
        if reader.status == .failed {
            let message = reader.error?.localizedDescription ?? "Unknown AVAssetReader failure"
            throw FFmpegError.mediaFailure("\(context): \(message)")
        }
        if reader.status == .cancelled {
            DiagnosticContext.current.emit(
                .warning, "\(context): reader cancelled before stream completion.")
        }
    }
}

public enum MediaWriterConfig {
    public static let ioSurfaceAvailable = Mutex<Bool>(true)

    public static func resolveAVVideoCodecType(_ name: String) throws -> AVVideoCodecType {
        switch name.lowercased() {
        case "h264", "libx264", "avc": return .h264
        case "hevc", "h265", "libx265": return .hevc
        case "prores", "prores_ks": return .proRes422
        case "prores_lt": return .proRes422LT
        case "prores_hq": return .proRes422HQ
        case "prores_proxy": return .proRes422Proxy
        case "prores4444": return .proRes4444
        case "mjpeg", "jpeg": return .jpeg
        default: throw FFmpegError.unsupportedCodec(name)
        }
    }

    public static func resolveProfileLevel(codec: AVVideoCodecType, profile: String?, level: String?)
        -> String?
    {
        let p = profile?.lowercased()
        let l = level?.replacingOccurrences(of: ".", with: "").lowercased()
        if codec == .h264 {
            switch (p, l) {
            case ("baseline", "30"): return AVVideoProfileLevelH264Baseline30
            case ("baseline", "31"): return AVVideoProfileLevelH264Baseline31
            case ("baseline", "41"): return AVVideoProfileLevelH264Baseline41
            case ("baseline", _): return AVVideoProfileLevelH264BaselineAutoLevel
            case ("main", "30"): return AVVideoProfileLevelH264Main30
            case ("main", "31"): return AVVideoProfileLevelH264Main31
            case ("main", "32"): return AVVideoProfileLevelH264Main32
            case ("main", "41"): return AVVideoProfileLevelH264Main41
            case ("main", "50"): return kVTProfileLevel_H264_Main_5_0 as String
            case ("main", _): return AVVideoProfileLevelH264MainAutoLevel
            case ("high", "40"): return AVVideoProfileLevelH264High40
            case ("high", "41"): return AVVideoProfileLevelH264High41
            case ("high", "50"): return kVTProfileLevel_H264_High_5_0 as String
            case ("high", "51"): return kVTProfileLevel_H264_High_5_1 as String
            case ("high", "52"): return kVTProfileLevel_H264_High_5_2 as String
            case ("high", _): return AVVideoProfileLevelH264HighAutoLevel
            default: return nil
            }
        }
        if codec == .hevc, let p {
            if p == "main10" { return kVTProfileLevel_HEVC_Main10_AutoLevel as String }
            if p == "main" { return kVTProfileLevel_HEVC_Main_AutoLevel as String }
        }
        return nil
    }

    public static func buildVideoOutputSettings(
        codecType: AVVideoCodecType,
        width: Int,
        height: Int,
        bitrate: Int? = nil,
        quality: Double? = nil,
        profile: String? = nil,
        level: String? = nil,
        preset: String? = nil
    ) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: codecType,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        var compression: [String: Any] = [:]
        if let bitrate {
            compression[AVVideoAverageBitRateKey] = bitrate
        }
        if let quality {
            compression[AVVideoQualityKey] = max(0.05, min(1.0, quality))
        }
        if let profileLevel = resolveProfileLevel(codec: codecType, profile: profile, level: level) {
            compression[AVVideoProfileLevelKey] = profileLevel
        }
        if let presetLower = preset?.lowercased() {
            switch presetLower {
            case "ultrafast", "superfast", "veryfast", "faster", "fast":
                compression[AVVideoAllowFrameReorderingKey] = false
                compression[kVTCompressionPropertyKey_RealTime as String] = true
            case "medium", "slow", "slower", "veryslow":
                compression[AVVideoAllowFrameReorderingKey] = true
                compression[kVTCompressionPropertyKey_RealTime as String] = false
            default:
                break
            }
        }
        if !compression.isEmpty {
            settings[AVVideoCompressionPropertiesKey] = compression
        }
        return settings
    }

    public static func buildPixelBufferAttributes(width: Int, height: Int, allowIOSurface: Bool)
        -> CVPixelBufferCreationAttributes
    {
        var attrs = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: width, height: height),
            compatibility: allowIOSurface ? [.metalTexture] : []
        )
        attrs.backing = allowIOSurface ? .ioSurface : .memory
        return attrs
    }

    public static func buildMutablePixelBuffer(
        width: Int,
        height: Int,
        diagnostics: DiagnosticContext = .current
    ) throws -> CVMutablePixelBuffer {
        if ioSurfaceAvailable.withLock({ $0 }) {
            let ioAttrs = buildPixelBufferAttributes(width: width, height: height, allowIOSurface: true)
            if let buffer = try? CVMutablePixelBuffer(ioAttrs) {
                return buffer
            }
            ioSurfaceAvailable.withLock { $0 = false }
            diagnostics.warnOnce(
                key: "iosurface_fallback",
                "IOSurface CVPixelBuffer allocation unavailable; falling back to system memory buffers."
            )
        }
        let memAttrs = buildPixelBufferAttributes(width: width, height: height, allowIOSurface: false)
        return try CVMutablePixelBuffer(memAttrs)
    }

    public static func applyMetadata(_ metadata: [String: String], to writer: AVAssetWriter) {
        guard !metadata.isEmpty else { return }
        writer.metadata = metadata.map { key, value in
            let item = AVMutableMetadataItem()
            item.keySpace = .common
            item.key = key as NSString
            item.value = value as NSString
            return item
        }
    }
}

public func parseColorRGBA(_ text: String) -> (UInt8, UInt8, UInt8, UInt8) {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    let alphaParts = trimmed.split(separator: "@", maxSplits: 1)
    let colorName = String(alphaParts[0]).lowercased()
    var alpha: UInt8 = 255
    if alphaParts.count == 2, let aVal = Double(alphaParts[1]) {
        alpha = UInt8(max(0, min(255, Int((aVal * 255.0).rounded()))))
    }

    switch colorName {
    case "black": return (0, 0, 0, alpha)
    case "white": return (255, 255, 255, alpha)
    case "red": return (255, 0, 0, alpha)
    case "green": return (0, 255, 0, alpha)
    case "blue": return (0, 0, 255, alpha)
    case "yellow": return (255, 255, 0, alpha)
    case "cyan": return (0, 255, 255, alpha)
    case "magenta": return (255, 0, 255, alpha)
    case "gray", "grey": return (128, 128, 128, alpha)
    case "transparent", "none": return (0, 0, 0, 0)
    default:
        var hex = colorName
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.hasPrefix("0x") { hex.removeFirst(2) }
        if hex.count == 8, let rgba = UInt32(hex, radix: 16) {
            return (
                UInt8((rgba >> 24) & 0xff),
                UInt8((rgba >> 16) & 0xff),
                UInt8((rgba >> 8) & 0xff),
                UInt8(rgba & 0xff)
            )
        }
        if hex.count == 6, let rgb = UInt32(hex, radix: 16) {
            return (
                UInt8((rgb >> 16) & 0xff),
                UInt8((rgb >> 8) & 0xff),
                UInt8(rgb & 0xff),
                alpha
            )
        }
        return (0, 0, 0, alpha)
    }
}

public func formatSequencePath(pattern: String, index: Int) -> String {
    guard pattern.contains("%") else { return pattern }
    return String(format: pattern, index)
}
