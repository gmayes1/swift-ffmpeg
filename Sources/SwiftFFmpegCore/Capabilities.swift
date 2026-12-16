import Foundation

public enum Capabilities {
    public static let version = "0.2.0"
    public static let swiftVersionDescription = "Swift 6.4 / Apple AVFoundation + VideoToolbox + AudioToolbox + Accelerate + ImageIO"

    public struct FormatInfo: Sendable {
        public let name: String
        public let description: String
        public let canDemux: Bool
        public let canMux: Bool
    }

    public struct CodecInfo: Sendable {
        public let name: String
        public let description: String
        public let kind: String // V, A, S
        public let canDecode: Bool
        public let canEncode: Bool
        public let isIntraOnly: Bool
        public let isLossy: Bool
        public let isLossless: Bool
    }

    public struct FilterInfo: Sendable {
        public let name: String
        public let signature: String
        public let description: String
    }

    public static let formats: [FormatInfo] = [
        .init(name: "aiff", description: "Audio IFF", canDemux: true, canMux: true),
        .init(name: "caf", description: "Apple Core Audio Format", canDemux: true, canMux: true),
        .init(name: "f32le", description: "PCM 32-bit floating-point little-endian", canDemux: false, canMux: true),
        .init(name: "f64le", description: "PCM 64-bit floating-point little-endian", canDemux: false, canMux: true),
        .init(name: "flac", description: "raw FLAC", canDemux: true, canMux: false),
        .init(name: "heic", description: "High Efficiency Image File Format", canDemux: true, canMux: true),
        .init(name: "image2", description: "image2 sequence", canDemux: true, canMux: true),
        .init(name: "m4a", description: "QuickTime / MOV / M4A", canDemux: true, canMux: true),
        .init(name: "m4v", description: "raw MPEG-4 video / M4V", canDemux: true, canMux: true),
        .init(name: "mov", description: "QuickTime / MOV", canDemux: true, canMux: true),
        .init(name: "mp3", description: "MP3 (MPEG audio layer 3)", canDemux: true, canMux: false),
        .init(name: "mp4", description: "MP4 (MPEG-4 Part 14)", canDemux: true, canMux: true),
        .init(name: "null", description: "raw null video/audio", canDemux: false, canMux: true),
        .init(name: "rawvideo", description: "raw video", canDemux: true, canMux: true),
        .init(name: "s16be", description: "PCM signed 16-bit big-endian", canDemux: false, canMux: true),
        .init(name: "s16le", description: "PCM signed 16-bit little-endian", canDemux: false, canMux: true),
        .init(name: "s24le", description: "PCM signed 24-bit little-endian", canDemux: false, canMux: true),
        .init(name: "s32le", description: "PCM signed 32-bit little-endian", canDemux: false, canMux: true),
        .init(name: "u8", description: "PCM unsigned 8-bit", canDemux: false, canMux: true),
        .init(name: "wav", description: "WAV / WAVE (Waveform Audio)", canDemux: true, canMux: true),
    ]

    public static let codecs: [CodecInfo] = [
        .init(name: "aac", description: "AAC (Advanced Audio Coding) via AudioToolbox", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "ac3", description: "ATSC A/52A (AC-3) via AudioToolbox", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "alac", description: "ALAC (Apple Lossless Audio Codec)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "av1", description: "Alliance for Open Media AV1 (hardware decode)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "eac3", description: "ATSC A/52B (E-AC-3) via AudioToolbox", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "flac", description: "FLAC (Free Lossless Audio Codec)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "h264", description: "H.264 / AVC / MPEG-4 AVC (VideoToolbox)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "hevc", description: "H.265 / HEVC (VideoToolbox)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "mjpeg", description: "Motion JPEG (VideoToolbox)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "mp3", description: "MP3 (MPEG audio layer 3)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "opus", description: "Opus (in CAF/MP4 via AudioToolbox)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "pcm_f32le", description: "PCM 32-bit floating point little-endian", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_s16be", description: "PCM signed 16-bit big-endian", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_s16le", description: "PCM signed 16-bit little-endian", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_s24le", description: "PCM signed 24-bit little-endian", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_s32le", description: "PCM signed 32-bit little-endian", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_u8", description: "PCM unsigned 8-bit", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "png", description: "PNG (Portable Network Graphics) image", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "prores", description: "Apple ProRes (VideoToolbox)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "rawvideo", description: "raw uncompressed video", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
    ]

    public static let filters: [FilterInfo] = [
        .init(name: "aformat", signature: "A->A", description: "Convert audio sample format, sample rate, or channels."),
        .init(name: "anull", signature: "A->A", description: "Pass audio source unchanged to the output."),
        .init(name: "aresample", signature: "A->A", description: "Resample audio data via AudioToolbox."),
        .init(name: "boxblur", signature: "V->V", description: "Blur the input video using Accelerate vImage box convolution."),
        .init(name: "crop", signature: "V->V", description: "Crop the input video to W:H[:X:Y]."),
        .init(name: "eq", signature: "V->V", description: "Adjust brightness, contrast, and saturation via Accelerate vImage."),
        .init(name: "format", signature: "V->V", description: "Convert the input video to one of the specified pixel formats."),
        .init(name: "fps", signature: "V->V", description: "Force constant frame rate."),
        .init(name: "gblur", signature: "V->V", description: "Apply Gaussian-like blur via Accelerate vImage tent convolution."),
        .init(name: "hflip", signature: "V->V", description: "Horizontally flip the input video."),
        .init(name: "null", signature: "V->V", description: "Pass video source unchanged to the output."),
        .init(name: "scale", signature: "V->V", description: "Scale the input video size via Accelerate vImage."),
        .init(name: "transpose", signature: "V->V", description: "Transpose rows with columns and optionally flip."),
        .init(name: "vflip", signature: "V->V", description: "Vertically flip the input video."),
        .init(name: "volume", signature: "A->A", description: "Change input audio volume (linear multiplier or dB)."),
    ]

    public static func renderVersion(toolName: String) -> String {
        """
        \(toolName) version \(version) (SwiftFFmpeg, FFmpeg 9.1 CLI compatibility)
        built with \(swiftVersionDescription)
        configuration: --native-swift --enable-avfoundation --enable-videotoolbox --enable-audiotoolbox --enable-accelerate --enable-imageio --enable-avfaudio
        AVFoundation   native macOS 27
        VideoToolbox   native macOS 27
        AudioToolbox   native macOS 27
        Accelerate     native vImage
        ImageIO        native CGImageDestination
        """
    }

    public static func renderFormats(demuxersOnly: Bool = false, muxersOnly: Bool = false) -> String {
        var lines = [
            "File formats:",
            " D. = Demuxing supported",
            " .E = Muxing supported",
            " --",
        ]
        for fmt in formats {
            if demuxersOnly && !fmt.canDemux { continue }
            if muxersOnly && !fmt.canMux { continue }
            let d = fmt.canDemux ? "D" : " "
            let e = fmt.canMux ? "E" : " "
            let padded = fmt.name.padding(toLength: 15, withPad: " ", startingAt: 0)
            lines.append(" \(d)\(e) \(padded) \(fmt.description)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderCodecs(decodersOnly: Bool = false, encodersOnly: Bool = false) -> String {
        var lines = [
            "Codecs:",
            " D..... = Decoding supported",
            " .E.... = Encoding supported",
            " ..V... = Video codec",
            " ..A... = Audio codec",
            " ...I.. = Intra frame-only codec",
            " ....L. = Lossy compression",
            " .....S = Lossless compression",
            " -------",
        ]
        for codec in codecs {
            if decodersOnly && !codec.canDecode { continue }
            if encodersOnly && !codec.canEncode { continue }
            let d = codec.canDecode ? "D" : "."
            let e = codec.canEncode ? "E" : "."
            let i = codec.isIntraOnly ? "I" : "."
            let l = codec.isLossy ? "L" : "."
            let s = codec.isLossless ? "S" : "."
            let padded = codec.name.padding(toLength: 20, withPad: " ", startingAt: 0)
            lines.append(" \(d)\(e)\(codec.kind)\(i)\(l)\(s) \(padded) \(codec.description)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderFilters() -> String {
        var lines = [
            "Filters:",
            "  T.. = Timeline support",
            "  .S. = Slice threading",
            "  A = Audio input/output",
            "  V = Video input/output",
            "  ------",
        ]
        for filter in filters {
            let paddedName = filter.name.padding(toLength: 17, withPad: " ", startingAt: 0)
            let paddedSig = filter.signature.padding(toLength: 10, withPad: " ", startingAt: 0)
            lines.append(" ... \(paddedName) \(paddedSig) \(filter.description)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderPixelFormats() -> String {
        var lines = [
            "Pixel formats:",
            "I.... = Supported Input  format for conversion",
            ".O... = Supported Output format for conversion",
            "FLAGS NAME            NB_COMPONENTS BITS_PER_PIXEL",
            "-----",
        ]
        for fmt in RawPixelFormat.allCases {
            let padded = fmt.rawValue.padding(toLength: 15, withPad: " ", startingAt: 0)
            lines.append("IO... \(padded) \(fmt.componentCount)             \(fmt.bitsPerPixel)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderSampleFormats() -> String {
        let samples: [(String, Int)] = [
            ("u8", 8),
            ("s16", 16),
            ("s32", 32),
            ("flt", 32),
            ("dbl", 64),
        ]
        var lines = ["name   depth"]
        for (name, depth) in samples {
            let padded = name.padding(toLength: 6, withPad: " ", startingAt: 0)
            lines.append("\(padded) \(depth)")
        }
        return lines.joined(separator: "\n")
    }
}
