import Foundation

public enum RawPixelFormat: String, CaseIterable, Sendable {
    case rgba
    case bgra
    case argb
    case abgr
    case rgb24
    case bgr24
    case gray
    case nv12
    case yuv420p

    public init?(ffmpegName: String) {
        switch ffmpegName.lowercased() {
        case "rgba": self = .rgba
        case "bgra": self = .bgra
        case "argb": self = .argb
        case "abgr": self = .abgr
        case "rgb24": self = .rgb24
        case "bgr24": self = .bgr24
        case "gray", "gray8": self = .gray
        case "nv12": self = .nv12
        case "yuv420p": self = .yuv420p
        default: return nil
        }
    }

    public var componentCount: Int {
        switch self {
        case .rgba, .bgra, .argb, .abgr: 4
        case .rgb24, .bgr24, .nv12, .yuv420p: 3
        case .gray: 1
        }
    }

    public var bitsPerPixel: Int {
        switch self {
        case .rgba, .bgra, .argb, .abgr: 32
        case .rgb24, .bgr24: 24
        case .nv12, .yuv420p: 12
        case .gray: 8
        }
    }

    public var bytesPerPixelIfPacked: Int? {
        switch self {
        case .rgba, .bgra, .argb, .abgr: 4
        case .rgb24, .bgr24: 3
        case .gray: 1
        case .nv12, .yuv420p: nil
        }
    }

    public func frameByteCount(width: Int, height: Int) -> Int {
        switch self {
        case .rgba, .bgra, .argb, .abgr: width * height * 4
        case .rgb24, .bgr24: width * height * 3
        case .gray: width * height
        case .nv12, .yuv420p: (width * height * 3) / 2
        }
    }
}

public struct VideoDimensions: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) throws {
        guard width > 0, height > 0 else {
            throw FFmpegError.invalidDimensions("\(width)x\(height)")
        }
        self.width = width
        self.height = height
    }

    private init(presetWidth: Int, height: Int) {
        precondition(presetWidth > 0 && height > 0, "Preset dimensions must be positive.")
        self.width = presetWidth
        self.height = height
    }

    public init(parsing string: String) throws {
        let lower = string.lowercased()
        if let named = Self.namedPresets[lower] {
            self = named
            return
        }
        let parts = lower.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let w = Int(parts[0]),
              let h = Int(parts[1]),
              w > 0, h > 0 else {
            throw FFmpegError.invalidDimensions(string)
        }
        self.width = w
        self.height = h
    }

    private static let namedPresets: [String: VideoDimensions] = [
        "hd480": VideoDimensions(presetWidth: 852, height: 480),
        "hd720": VideoDimensions(presetWidth: 1280, height: 720),
        "hd1080": VideoDimensions(presetWidth: 1920, height: 1080),
        "uhd2160": VideoDimensions(presetWidth: 3840, height: 2160),
        "4k": VideoDimensions(presetWidth: 3840, height: 2160),
        "vga": VideoDimensions(presetWidth: 640, height: 480),
        "qvga": VideoDimensions(presetWidth: 320, height: 240),
    ]
}

public enum ProbeOutputFormat: String, Sendable {
    case json
    case compact
    case `default`
}

public struct ProbeOptions: Sendable {
    public var path: String
    public var outputFormat: ProbeOutputFormat = .json
    public var showFormat: Bool = true
    public var showStreams: Bool = true
    public var selectStreams: String?
    public var logLevel: LogLevel = .info

    public init(
        path: String,
        outputFormat: ProbeOutputFormat = .json,
        showFormat: Bool = true,
        showStreams: Bool = true,
        selectStreams: String? = nil,
        logLevel: LogLevel = .info
    ) {
        self.path = path
        self.outputFormat = outputFormat
        self.showFormat = showFormat
        self.showStreams = showStreams
        self.selectStreams = selectStreams
        self.logLevel = logLevel
    }
}

public struct TranscodeJob: Sendable {
    public var inputPath: String
    public var inputFormat: String?
    public var inputPixelFormat: RawPixelFormat?
    public var inputDimensions: VideoDimensions?
    public var inputFrameRate: Double?

    public var outputPath: String
    public var outputFormat: String?
    public var outputPixelFormat: RawPixelFormat?
    public var outputDimensions: VideoDimensions?
    public var outputFrameRate: Double?

    public var maps: [String] = []
    public var videoCodec: String?
    public var audioCodec: String?
    public var videoBitrate: Int?
    public var audioBitrate: Int?
    public var sampleRate: Int?
    public var channels: Int?
    public var videoFilterGraph: String?
    public var audioFilterGraph: String?

    public var startTimeSeconds: Double?
    public var durationSeconds: Double?
    public var toTimeSeconds: Double?
    public var maxVideoFrames: Int?
    public var maxAudioFrames: Int?

    public var disableVideo: Bool = false
    public var disableAudio: Bool = false
    public var disableSubtitles: Bool = false
    public var overwriteExisting: Bool? = nil // true = -y, false = -n, nil = default
    public var optimizeForNetworkUse: Bool = false
    public var threads: Int?
    public var logLevel: LogLevel = .info
    public var metadata: [String: String] = [:]

    public init(inputPath: String, outputPath: String) {
        self.inputPath = inputPath
        self.outputPath = outputPath
    }
}

public enum CLICommand: Sendable {
    case version(toolName: String)
    case help(toolName: String)
    case formats(demuxersOnly: Bool, muxersOnly: Bool)
    case codecs(decodersOnly: Bool, encodersOnly: Bool)
    case filters
    case pixelFormats
    case sampleFormats
    case rgbaToBgra
    case probe(ProbeOptions)
    case remux(input: String, output: String, overwrite: Bool?)
    case transcode(TranscodeJob)
}

public enum CLIParser {
    public static func parse(arguments: [String]) throws -> CLICommand {
        let executableName = (arguments.first as NSString?)?.lastPathComponent ?? "swift-ffmpeg"
        var args = Array(arguments.dropFirst())

        if executableName == "ffprobe" {
            return try parseProbe(args: args, toolName: "ffprobe")
        }

        if let first = args.first {
            switch first {
            case "ffprobe":
                args.removeFirst()
                return try parseProbe(args: args, toolName: "ffprobe")
            case "probe":
                args.removeFirst()
                return try parseProbe(args: args, toolName: "swift-ffmpeg")
            case "rgba-to-bgra" where args.count == 1:
                return .rgbaToBgra
            case "remux" where args.count == 3:
                return .remux(input: args[1], output: args[2], overwrite: nil)
            default:
                break
            }
        }

        if args.isEmpty {
            return .help(toolName: executableName)
        }

        // Handle standalone introspection flags anywhere in simple invocations
        if args.count == 1 {
            switch args[0] {
            case "-version", "--version": return .version(toolName: executableName)
            case "-h", "-help", "--help": return .help(toolName: executableName)
            case "-formats": return .formats(demuxersOnly: false, muxersOnly: false)
            case "-demuxers": return .formats(demuxersOnly: true, muxersOnly: false)
            case "-muxers": return .formats(demuxersOnly: false, muxersOnly: true)
            case "-codecs": return .codecs(decodersOnly: false, encodersOnly: false)
            case "-decoders": return .codecs(decodersOnly: true, encodersOnly: false)
            case "-encoders": return .codecs(decodersOnly: false, encodersOnly: true)
            case "-filters": return .filters
            case "-pix_fmts": return .pixelFormats
            case "-sample_fmts": return .sampleFormats
            default: break
            }
        }

        return try parseFFmpeg(args: args, toolName: executableName)
    }

    private static func parseProbe(args: [String], toolName: String) throws(FFmpegError) -> CLICommand {
        if args.count == 1 && (args[0] == "-version" || args[0] == "--version") {
            return .version(toolName: toolName)
        }
        if args.isEmpty || (args.count == 1 && ["-h", "-help", "--help"].contains(args[0])) {
            return .help(toolName: toolName)
        }

        var path: String?
        var outputFormat: ProbeOutputFormat = .json
        var explicitShowFormat = false
        var explicitShowStreams = false
        var selectStreams: String?
        var logLevel: LogLevel = .info

        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-version", "--version":
                return .version(toolName: toolName)
            case "-h", "-help", "--help":
                return .help(toolName: toolName)
            case "-v", "-loglevel":
                idx += 1
                guard idx < args.count, let level = LogLevel(ffmpegValue: args[idx]) else {
                    throw .invalidArguments("Expected valid loglevel after \(arg)")
                }
                logLevel = level
            case "-print_format", "-of":
                idx += 1
                guard idx < args.count else {
                    throw .invalidArguments("Missing value for \(arg)")
                }
                let raw = args[idx].lowercased()
                guard let parsed = ProbeOutputFormat(rawValue: raw) else {
                    throw .unsupportedFormat("probe print_format '\(args[idx])'")
                }
                outputFormat = parsed
            case "-show_format":
                explicitShowFormat = true
            case "-show_streams":
                explicitShowStreams = true
            case "-select_streams":
                idx += 1
                guard idx < args.count else { throw .invalidArguments("Missing value for -select_streams") }
                selectStreams = args[idx]
            case "-show_entries":
                idx += 1
                guard idx < args.count else { throw .invalidArguments("Missing value for -show_entries") }
            case "-i":
                idx += 1
                guard idx < args.count else { throw .invalidArguments("Missing input path after -i") }
                path = args[idx]
            case "-hide_banner":
                break
            default:
                if arg.hasPrefix("-") {
                    throw .invalidArguments("Unsupported ffprobe option: \(arg)")
                }
                path = arg
            }
            idx += 1
        }

        guard let resolvedPath = path else {
            throw .missingInput
        }
        let showFormat = explicitShowFormat || !explicitShowStreams
        let showStreams = explicitShowStreams || !explicitShowFormat
        return .probe(ProbeOptions(
            path: resolvedPath,
            outputFormat: outputFormat,
            showFormat: showFormat,
            showStreams: showStreams,
            selectStreams: selectStreams,
            logLevel: logLevel
        ))
    }

    private static func parseFFmpeg(args: [String], toolName: String) throws -> CLICommand {
        var seenInput = false
        var inputPath: String?
        var inputFormat: String?
        var inputPixelFormat: RawPixelFormat?
        var inputDimensions: VideoDimensions?
        var inputFrameRate: Double?

        var outputPath: String?
        var outputFormat: String?
        var outputPixelFormat: RawPixelFormat?
        var outputDimensions: VideoDimensions?
        var outputFrameRate: Double?

        var maps: [String] = []
        var videoCodec: String?
        var audioCodec: String?
        var videoBitrate: Int?
        var audioBitrate: Int?
        var sampleRate: Int?
        var channels: Int?
        var videoFilterGraph: String?
        var audioFilterGraph: String?
        var startTime: Double?
        var duration: Double?
        var toTime: Double?
        var maxVideoFrames: Int?
        var maxAudioFrames: Int?
        var disableVideo = false
        var disableAudio = false
        var disableSubtitles = false
        var overwriteExisting: Bool?
        var optimizeForNetworkUse = false
        var threads: Int?
        var logLevel: LogLevel = .info
        var metadata: [String: String] = [:]

        func nextValue(_ flag: String, index: inout Int) throws(FFmpegError) -> String {
            index += 1
            guard index < args.count else {
                throw .invalidArguments("Missing value for \(flag)")
            }
            return args[index]
        }

        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-version", "--version":
                return .version(toolName: toolName)
            case "-h", "-help", "--help":
                return .help(toolName: toolName)
            case "-formats":
                return .formats(demuxersOnly: false, muxersOnly: false)
            case "-demuxers":
                return .formats(demuxersOnly: true, muxersOnly: false)
            case "-muxers":
                return .formats(demuxersOnly: false, muxersOnly: true)
            case "-codecs":
                return .codecs(decodersOnly: false, encodersOnly: false)
            case "-decoders":
                return .codecs(decodersOnly: true, encodersOnly: false)
            case "-encoders":
                return .codecs(decodersOnly: false, encodersOnly: true)
            case "-filters":
                return .filters
            case "-pix_fmts":
                return .pixelFormats
            case "-sample_fmts":
                return .sampleFormats
            case "-hide_banner", "-nostdin", "-stats", "-nostats", "-shortest":
                break
            case "-movflags":
                let val = try nextValue(arg, index: &idx).lowercased()
                if val.contains("faststart") {
                    optimizeForNetworkUse = true
                }
            case "-strict", "-preset", "-crf", "-tune", "-profile:v", "-level", "-pix_fmt_in":
                _ = try nextValue(arg, index: &idx)
            case "-y":
                overwriteExisting = true
            case "-n":
                overwriteExisting = false
            case "-vn":
                disableVideo = true
            case "-an":
                disableAudio = true
            case "-sn":
                disableSubtitles = true
            case "-v", "-loglevel":
                let val = try nextValue(arg, index: &idx)
                guard let level = LogLevel(ffmpegValue: val) else {
                    throw FFmpegError.invalidArguments("Unknown loglevel: \(val)")
                }
                logLevel = level
            case "-f":
                let val = try nextValue(arg, index: &idx).lowercased()
                if !seenInput {
                    inputFormat = val
                } else {
                    outputFormat = val
                }
            case "-pix_fmt":
                let val = try nextValue(arg, index: &idx)
                guard let pf = RawPixelFormat(ffmpegName: val) else {
                    throw FFmpegError.unsupportedPixelFormat(val)
                }
                if !seenInput {
                    inputPixelFormat = pf
                } else {
                    outputPixelFormat = pf
                }
            case "-s":
                let val = try nextValue(arg, index: &idx)
                let dims = try VideoDimensions(parsing: val)
                if !seenInput {
                    inputDimensions = dims
                } else {
                    outputDimensions = dims
                }
            case "-r":
                let val = try nextValue(arg, index: &idx)
                guard let rate = parseFrameRate(val), rate > 0 else {
                    throw FFmpegError.invalidArguments("Invalid frame rate: \(val)")
                }
                if !seenInput {
                    inputFrameRate = rate
                } else {
                    outputFrameRate = rate
                }
            case "-ss":
                let val = try nextValue(arg, index: &idx)
                guard let secs = parseTimestamp(val), secs >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid start timestamp: \(val)")
                }
                startTime = secs
            case "-t":
                let val = try nextValue(arg, index: &idx)
                guard let secs = parseTimestamp(val), secs >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid duration: \(val)")
                }
                duration = secs
            case "-to":
                let val = try nextValue(arg, index: &idx)
                guard let secs = parseTimestamp(val), secs >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid -to timestamp: \(val)")
                }
                toTime = secs
            case "-i":
                let val = try nextValue(arg, index: &idx)
                inputPath = val
                seenInput = true
            case "-map":
                let val = try nextValue(arg, index: &idx)
                maps.append(val)
            case "-c", "-codec":
                let val = try nextValue(arg, index: &idx).lowercased()
                videoCodec = val
                audioCodec = val
            case "-c:v", "-vcodec", "-codec:v":
                videoCodec = try nextValue(arg, index: &idx).lowercased()
            case "-c:a", "-acodec", "-codec:a":
                audioCodec = try nextValue(arg, index: &idx).lowercased()
            case "-b:v", "-vb":
                let val = try nextValue(arg, index: &idx)
                guard let bps = parseBitrate(val), bps > 0 else {
                    throw FFmpegError.invalidArguments("Invalid video bitrate: \(val)")
                }
                videoBitrate = bps
            case "-b:a", "-ab":
                let val = try nextValue(arg, index: &idx)
                guard let bps = parseBitrate(val), bps > 0 else {
                    throw FFmpegError.invalidArguments("Invalid audio bitrate: \(val)")
                }
                audioBitrate = bps
            case "-ar":
                let val = try nextValue(arg, index: &idx)
                guard let rate = Int(val), rate > 0 else {
                    throw FFmpegError.invalidArguments("Invalid sample rate: \(val)")
                }
                sampleRate = rate
            case "-ac":
                let val = try nextValue(arg, index: &idx)
                guard let ch = Int(val), ch > 0 else {
                    throw FFmpegError.invalidArguments("Invalid channel count: \(val)")
                }
                channels = ch
            case "-vf", "-filter:v":
                videoFilterGraph = try nextValue(arg, index: &idx)
            case "-af", "-filter:a":
                audioFilterGraph = try nextValue(arg, index: &idx)
            case "-frames:v", "-vframes":
                let val = try nextValue(arg, index: &idx)
                guard let count = Int(val), count > 0 else {
                    throw FFmpegError.invalidArguments("Invalid video frame count: \(val)")
                }
                maxVideoFrames = count
            case "-frames:a", "-aframes":
                let val = try nextValue(arg, index: &idx)
                guard let count = Int(val), count > 0 else {
                    throw FFmpegError.invalidArguments("Invalid audio frame count: \(val)")
                }
                maxAudioFrames = count
            case "-threads":
                let val = try nextValue(arg, index: &idx)
                guard let t = Int(val), t >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid thread count: \(val)")
                }
                threads = t
            case "-metadata":
                let val = try nextValue(arg, index: &idx)
                if let eq = val.firstIndex(of: "=") {
                    let key = String(val[..<eq])
                    let value = String(val[val.index(after: eq)...])
                    metadata[key] = value
                } else {
                    throw FFmpegError.invalidArguments("Expected key=value for -metadata, got: \(val)")
                }
            default:
                if arg.hasPrefix("-") && arg != "-" {
                    throw FFmpegError.invalidArguments("Unsupported option: \(arg)")
                }
                outputPath = arg
            }
            idx += 1
        }

        guard let resolvedInput = inputPath else {
            throw FFmpegError.missingInput
        }
        guard let resolvedOutput = outputPath else {
            throw FFmpegError.missingOutput
        }

        var job = TranscodeJob(inputPath: resolvedInput, outputPath: resolvedOutput)
        job.inputFormat = inputFormat
        job.inputPixelFormat = inputPixelFormat
        job.inputDimensions = inputDimensions
        job.inputFrameRate = inputFrameRate
        job.outputFormat = outputFormat
        job.outputPixelFormat = outputPixelFormat
        job.outputDimensions = outputDimensions
        job.outputFrameRate = outputFrameRate
        job.maps = maps
        job.videoCodec = videoCodec
        job.audioCodec = audioCodec
        job.videoBitrate = videoBitrate
        job.audioBitrate = audioBitrate
        job.sampleRate = sampleRate
        job.channels = channels
        job.videoFilterGraph = videoFilterGraph
        job.audioFilterGraph = audioFilterGraph
        job.startTimeSeconds = startTime
        job.durationSeconds = duration
        job.toTimeSeconds = toTime
        job.maxVideoFrames = maxVideoFrames
        job.maxAudioFrames = maxAudioFrames
        job.disableVideo = disableVideo
        job.disableAudio = disableAudio
        job.disableSubtitles = disableSubtitles
        job.overwriteExisting = overwriteExisting
        job.optimizeForNetworkUse = optimizeForNetworkUse
        job.threads = threads
        job.logLevel = logLevel
        job.metadata = metadata
        return .transcode(job)
    }

    public static func parseTimestamp(_ text: String) -> Double? {
        if let direct = Double(text) {
            return direct
        }
        let parts = text.split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let v = Double(part) else { return nil }
            total = total * 60.0 + v
        }
        return total
    }

    public static func parseBitrate(_ text: String) -> Int? {
        let lower = text.lowercased()
        if lower.hasSuffix("k"), let v = Double(lower.dropLast()) {
            return Int(v * 1000)
        }
        if lower.hasSuffix("m"), let v = Double(lower.dropLast()) {
            return Int(v * 1_000_000)
        }
        return Int(lower)
    }

    public static func parseFrameRate(_ text: String) -> Double? {
        if let direct = Double(text) {
            return direct
        }
        let parts = text.split(separator: "/")
        guard parts.count == 2,
              let num = Double(parts[0]),
              let den = Double(parts[1]),
              den != 0 else {
            return nil
        }
        return num / den
    }
}
