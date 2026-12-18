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
            w > 0, h > 0
        else {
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
    case csv
}

public struct ProbeOptions: Sendable {
    public var path: String
    public var outputFormat: ProbeOutputFormat = .json
    public var noPrintWrappers: Bool = false
    public var noKey: Bool = false
    public var showFormat: Bool = true
    public var showStreams: Bool = true
    public var showChapters: Bool = false
    public var showPackets: Bool = false
    public var showFrames: Bool = false
    public var countFrames: Bool = false
    public var countPackets: Bool = false
    public var selectStreams: String?
    public var showEntries: [String: Set<String>] = [:]
    public var readIntervals: String?
    public var logLevel: LogLevel = .info

    public init(
        path: String,
        outputFormat: ProbeOutputFormat = .json,
        noPrintWrappers: Bool = false,
        noKey: Bool = false,
        showFormat: Bool = true,
        showStreams: Bool = true,
        showChapters: Bool = false,
        showPackets: Bool = false,
        showFrames: Bool = false,
        countFrames: Bool = false,
        countPackets: Bool = false,
        selectStreams: String? = nil,
        showEntries: [String: Set<String>] = [:],
        readIntervals: String? = nil,
        logLevel: LogLevel = .info
    ) {
        self.path = path
        self.outputFormat = outputFormat
        self.noPrintWrappers = noPrintWrappers
        self.noKey = noKey
        self.showFormat = showFormat
        self.showStreams = showStreams
        self.showChapters = showChapters
        self.showPackets = showPackets
        self.showFrames = showFrames
        self.countFrames = countFrames
        self.countPackets = countPackets
        self.selectStreams = selectStreams
        self.showEntries = showEntries
        self.readIntervals = readIntervals
        self.logLevel = logLevel
    }
}

public struct InputSpec: Sendable {
    public var path: String
    public var format: String?
    public var pixelFormat: RawPixelFormat?
    public var dimensions: VideoDimensions?
    public var frameRate: Double?
    public var startTimeSeconds: Double?
    public var durationSeconds: Double?
    public var streamLoop: Int?
    public var startNumber: Int?

    public init(
        path: String,
        format: String? = nil,
        pixelFormat: RawPixelFormat? = nil,
        dimensions: VideoDimensions? = nil,
        frameRate: Double? = nil,
        startTimeSeconds: Double? = nil,
        durationSeconds: Double? = nil,
        streamLoop: Int? = nil,
        startNumber: Int? = nil
    ) {
        self.path = path
        self.format = format
        self.pixelFormat = pixelFormat
        self.dimensions = dimensions
        self.frameRate = frameRate
        self.startTimeSeconds = startTimeSeconds
        self.durationSeconds = durationSeconds
        self.streamLoop = streamLoop
        self.startNumber = startNumber
    }
}

public struct TranscodeJob: Sendable {
    public var inputs: [InputSpec]

    public var inputPath: String {
        get { inputs.first?.path ?? "" }
        set {
            if inputs.isEmpty {
                inputs = [InputSpec(path: newValue)]
            } else {
                inputs[0].path = newValue
            }
        }
    }

    public var inputFormat: String? {
        get { inputs.first?.format }
        set {
            if inputs.isEmpty { inputs = [InputSpec(path: "")] }
            inputs[0].format = newValue
        }
    }

    public var inputPixelFormat: RawPixelFormat? {
        get { inputs.first?.pixelFormat }
        set {
            if inputs.isEmpty { inputs = [InputSpec(path: "")] }
            inputs[0].pixelFormat = newValue
        }
    }

    public var inputDimensions: VideoDimensions? {
        get { inputs.first?.dimensions }
        set {
            if inputs.isEmpty { inputs = [InputSpec(path: "")] }
            inputs[0].dimensions = newValue
        }
    }

    public var inputFrameRate: Double? {
        get { inputs.first?.frameRate }
        set {
            if inputs.isEmpty { inputs = [InputSpec(path: "")] }
            inputs[0].frameRate = newValue
        }
    }

    public var outputPath: String
    public var outputFormat: String?
    public var outputPixelFormat: RawPixelFormat?
    public var outputDimensions: VideoDimensions?
    public var outputFrameRate: Double?

    public var maps: [String] = []
    public var videoCodec: String?
    public var audioCodec: String?
    public var subtitleCodec: String?
    public var videoBitrate: Int?
    public var audioBitrate: Int?
    public var sampleRate: Int?
    public var channels: Int?
    public var videoFilterGraph: String?
    public var audioFilterGraph: String?
    public var filterComplex: String?

    public var startTimeSeconds: Double?
    public var durationSeconds: Double?
    public var toTimeSeconds: Double?
    public var maxVideoFrames: Int?
    public var maxAudioFrames: Int?
    public var hlsSegmentSeconds: Double = 2.0
    public var hlsSegmentType: String = "mpegts"
    public var hlsListSize: Int?
    public var fragmentedMP4: Bool = false

    public var videoQuality: Double?
    public var preset: String?
    public var videoProfile: String?
    public var videoLevel: String?
    public var shortest: Bool = false
    public var colorSpace: VideoColorMatrix?

    public var disableVideo: Bool = false
    public var disableAudio: Bool = false
    public var disableSubtitles: Bool = false
    public var overwriteExisting: Bool? = nil  // true = -y, false = -n, nil = default
    public var optimizeForNetworkUse: Bool = false
    public var threads: Int?
    public var logLevel: LogLevel = .info
    public var metadata: [String: String] = [:]

    public init(inputPath: String, outputPath: String) {
        self.inputs = [InputSpec(path: inputPath)]
        self.outputPath = outputPath
    }

    public init(inputs: [InputSpec], outputPath: String) {
        self.inputs = inputs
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
    case protocols
    case listCaptureDevices
    case rgbaToBgra(threads: Int?, logLevel: LogLevel)
    case probe(ProbeOptions)
    case play(path: String, logLevel: LogLevel)
    case remux(input: String, output: String, overwrite: Bool?, threads: Int?, logLevel: LogLevel)
    case transcode(TranscodeJob)
}

public enum CLIParser {
    public static func parse(arguments: [String]) throws -> CLICommand {
        let executableName = (arguments.first as NSString?)?.lastPathComponent ?? "swift-ffmpeg"
        var args = Array(arguments.dropFirst())

        if executableName == "ffprobe" {
            return try parseProbe(args: args, toolName: "ffprobe")
        }
        if executableName == "ffplay" {
            return try parsePlay(args: args, toolName: "ffplay")
        }

        if let first = args.first {
            switch first {
            case "ffprobe":
                args.removeFirst()
                return try parseProbe(args: args, toolName: "ffprobe")
            case "probe":
                args.removeFirst()
                return try parseProbe(args: args, toolName: "swift-ffmpeg")
            case "ffplay", "play":
                args.removeFirst()
                return try parsePlay(args: args, toolName: first)
            case "rgba-to-bgra":
                args.removeFirst()
                return try parseRGBAToBGRA(args: args, toolName: executableName)
            case "remux":
                args.removeFirst()
                return try parseRemux(args: args, toolName: executableName)
            default:
                break
            }
        }

        if args.isEmpty {
            return .help(toolName: executableName)
        }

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
            case "-protocols": return .protocols
            default: break
            }
        }

        return try parseFFmpeg(args: args, toolName: executableName)
    }

    private static func parseRGBAToBGRA(args: [String], toolName: String) throws -> CLICommand {
        var threads: Int?
        var logLevel: LogLevel = .info
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-h", "-help", "--help":
                return .help(toolName: toolName)
            case "-threads":
                idx += 1
                guard idx < args.count, let t = Int(args[idx]), t >= 0 else {
                    throw FFmpegError.invalidArguments("Expected non-negative integer after -threads")
                }
                threads = t
            case "-v", "-loglevel":
                idx += 1
                guard idx < args.count, let lv = LogLevel(ffmpegValue: args[idx]) else {
                    throw FFmpegError.invalidArguments("Expected valid loglevel after \(arg)")
                }
                logLevel = lv
            default:
                throw FFmpegError.invalidArguments("Unsupported option for rgba-to-bgra: \(arg)")
            }
            idx += 1
        }
        return .rgbaToBgra(threads: threads, logLevel: logLevel)
    }

    private static func parseRemux(args: [String], toolName: String) throws -> CLICommand {
        var overwrite: Bool?
        var threads: Int?
        var logLevel: LogLevel = .info
        var positional: [String] = []
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-h", "-help", "--help":
                return .help(toolName: toolName)
            case "-y":
                overwrite = true
            case "-n":
                overwrite = false
            case "-threads":
                idx += 1
                guard idx < args.count, let t = Int(args[idx]), t >= 0 else {
                    throw FFmpegError.invalidArguments("Expected non-negative integer after -threads")
                }
                threads = t
            case "-v", "-loglevel":
                idx += 1
                guard idx < args.count, let lv = LogLevel(ffmpegValue: args[idx]) else {
                    throw FFmpegError.invalidArguments("Expected valid loglevel after \(arg)")
                }
                logLevel = lv
            default:
                if arg.hasPrefix("-") && arg != "-" {
                    throw FFmpegError.unsupportedOption("Unsupported remux option: \(arg)")
                }
                positional.append(arg)
            }
            idx += 1
        }
        guard positional.count == 2 else {
            throw FFmpegError.invalidArguments("Usage: remux [-y|-n] <input> <output>")
        }
        return .remux(
            input: positional[0], output: positional[1], overwrite: overwrite, threads: threads,
            logLevel: logLevel)
    }

    private static func parsePlay(args: [String], toolName: String) throws -> CLICommand {
        if args.isEmpty || (args.count == 1 && ["-h", "-help", "--help"].contains(args[0])) {
            return .help(toolName: toolName)
        }
        if args.count == 1 && (args[0] == "-version" || args[0] == "--version") {
            return .version(toolName: toolName)
        }
        var path: String?
        var logLevel: LogLevel = .info
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-h", "-help", "--help":
                return .help(toolName: toolName)
            case "-i":
                idx += 1
                guard idx < args.count else {
                    throw FFmpegError.invalidArguments("Missing input path after -i")
                }
                path = args[idx]
            case "-v", "-loglevel":
                idx += 1
                guard idx < args.count, let lv = LogLevel(ffmpegValue: args[idx]) else {
                    throw FFmpegError.invalidArguments("Expected valid loglevel after \(arg)")
                }
                logLevel = lv
            case "-autoexit", "-nodisp", "-hide_banner":
                break
            default:
                if arg.hasPrefix("-") && arg != "-" {
                    throw FFmpegError.unsupportedOption("Unsupported ffplay option: \(arg)")
                }
                guard path == nil else {
                    throw FFmpegError.invalidArguments("Unexpected extra argument '\(arg)' for ffplay.")
                }
                path = arg
            }
            idx += 1
        }
        guard let path else { throw FFmpegError.missingInput }
        return .play(path: path, logLevel: logLevel)
    }

    private static func parseProbe(args: [String], toolName: String) throws -> CLICommand {
        if args.count == 1 && (args[0] == "-version" || args[0] == "--version") {
            return .version(toolName: toolName)
        }
        if args.isEmpty || (args.count == 1 && ["-h", "-help", "--help"].contains(args[0])) {
            return .help(toolName: toolName)
        }
        if args.count == 1 {
            switch args[0] {
            case "-formats": return .formats(demuxersOnly: false, muxersOnly: false)
            case "-demuxers": return .formats(demuxersOnly: true, muxersOnly: false)
            case "-muxers": return .formats(demuxersOnly: false, muxersOnly: true)
            case "-codecs": return .codecs(decodersOnly: false, encodersOnly: false)
            case "-decoders": return .codecs(decodersOnly: true, encodersOnly: false)
            case "-encoders": return .codecs(decodersOnly: false, encodersOnly: true)
            case "-filters": return .filters
            case "-pix_fmts": return .pixelFormats
            case "-sample_fmts": return .sampleFormats
            case "-protocols": return .protocols
            default: break
            }
        }

        var path: String?
        var outputFormat: ProbeOutputFormat = .json
        var noPrintWrappers = false
        var noKey = false
        var explicitShowFormat = false
        var explicitShowStreams = false
        var showChapters = false
        var showPackets = false
        var showFrames = false
        var countFrames = false
        var countPackets = false
        var selectStreams: String?
        var showEntries: [String: Set<String>] = [:]
        var readIntervals: String?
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
                    throw FFmpegError.invalidArguments("Expected valid loglevel after \(arg)")
                }
                logLevel = level
            case "-print_format", "-of":
                idx += 1
                guard idx < args.count else {
                    throw FFmpegError.invalidArguments("Missing value for \(arg)")
                }
                let rawSpec = args[idx].lowercased()
                let specParts = rawSpec.split(separator: "=", maxSplits: 1)
                let fmtName = String(specParts[0])
                guard let parsed = ProbeOutputFormat(rawValue: fmtName) else {
                    throw FFmpegError.unsupportedFormat("probe print_format '\(args[idx])'")
                }
                outputFormat = parsed
                if specParts.count == 2 {
                    for opt in specParts[1].split(separator: ":") {
                        let kv = opt.split(separator: "=", maxSplits: 1)
                        guard kv.count == 2 else {
                            throw FFmpegError.invalidArguments("Invalid \(arg) writer option '\(opt)'")
                        }
                        if kv[0] == "noprint_wrappers" || kv[0] == "nw" {
                            noPrintWrappers = (kv[1] == "1" || kv[1] == "true")
                        } else if kv[0] == "nokey" || kv[0] == "nk" {
                            noKey = (kv[1] == "1" || kv[1] == "true")
                        } else {
                            throw FFmpegError.unsupportedOption("Unsupported probe writer option '\(kv[0])'")
                        }
                    }
                }
            case "-show_format":
                explicitShowFormat = true
            case "-show_streams":
                explicitShowStreams = true
            case "-show_chapters":
                showChapters = true
            case "-show_packets":
                showPackets = true
            case "-show_frames":
                showFrames = true
            case "-count_frames":
                countFrames = true
            case "-count_packets":
                countPackets = true
            case "-select_streams":
                idx += 1
                guard idx < args.count else {
                    throw FFmpegError.invalidArguments("Missing value for -select_streams")
                }
                selectStreams = args[idx]
            case "-read_intervals":
                idx += 1
                guard idx < args.count else {
                    throw FFmpegError.invalidArguments("Missing value for -read_intervals")
                }
                readIntervals = args[idx]
            case "-show_entries":
                idx += 1
                guard idx < args.count else {
                    throw FFmpegError.invalidArguments("Missing value for -show_entries")
                }
                showEntries = parseShowEntries(args[idx])
            case "-i":
                idx += 1
                guard idx < args.count else {
                    throw FFmpegError.invalidArguments("Missing input path after -i")
                }
                path = args[idx]
            case "-hide_banner":
                break
            default:
                if arg.hasPrefix("-") && arg != "-" {
                    throw FFmpegError.unsupportedOption("Unsupported ffprobe option: \(arg)")
                }
                guard path == nil else {
                    throw FFmpegError.invalidArguments("Unexpected extra argument '\(arg)' for ffprobe.")
                }
                path = arg
            }
            idx += 1
        }

        guard let resolvedPath = path else {
            throw FFmpegError.missingInput
        }
        let hasEntries = !showEntries.isEmpty
        let hasAnyShowFlag =
            explicitShowFormat || explicitShowStreams || showChapters || showPackets || showFrames
        let showFormat =
            explicitShowFormat || (hasEntries ? showEntries["format"] != nil : !hasAnyShowFlag)
        let showStreams =
            explicitShowStreams || (hasEntries ? showEntries["stream"] != nil : !hasAnyShowFlag)
        let resolvedChapters = showChapters || showEntries["chapter"] != nil
        let resolvedPackets = showPackets || showEntries["packet"] != nil
        let resolvedFrames = showFrames || showEntries["frame"] != nil
        return .probe(
            ProbeOptions(
                path: resolvedPath,
                outputFormat: outputFormat,
                noPrintWrappers: noPrintWrappers,
                noKey: noKey,
                showFormat: showFormat,
                showStreams: showStreams,
                showChapters: resolvedChapters,
                showPackets: resolvedPackets,
                showFrames: resolvedFrames,
                countFrames: countFrames,
                countPackets: countPackets,
                selectStreams: selectStreams,
                showEntries: showEntries,
                readIntervals: readIntervals,
                logLevel: logLevel
            ))
    }

    private static func parseShowEntries(_ raw: String) -> [String: Set<String>] {
        var entries: [String: Set<String>] = [:]
        for sectionSpec in raw.split(separator: ":") {
            let parts = sectionSpec.split(separator: "=", maxSplits: 1)
            let section = String(parts[0]).lowercased()
            if parts.count == 2 {
                let fields = Set(parts[1].split(separator: ",").map { String($0) })
                entries[section, default: []].formUnion(fields)
            } else {
                entries[section, default: []] = []
            }
        }
        return entries
    }

    private static func parseFFmpeg(args: [String], toolName: String) throws -> CLICommand {
        var inputs: [InputSpec] = []
        var pendingFormat: String?
        var pendingPixelFormat: RawPixelFormat?
        var pendingDimensions: VideoDimensions?
        var pendingFrameRate: Double?
        var pendingStartTime: Double?
        var pendingDuration: Double?
        var pendingStreamLoop: Int?
        var pendingStartNumber: Int?
        var listDevices = false

        var outputPath: String?
        var outputFormat: String?
        var outputPixelFormat: RawPixelFormat?
        var outputDimensions: VideoDimensions?
        var outputFrameRate: Double?

        var maps: [String] = []
        var videoCodec: String?
        var audioCodec: String?
        var subtitleCodec: String?
        var videoBitrate: Int?
        var audioBitrate: Int?
        var videoQuality: Double?
        var preset: String?
        var videoProfile: String?
        var videoLevel: String?
        var sampleRate: Int?
        var channels: Int?
        var videoFilterGraph: String?
        var audioFilterGraph: String?
        var filterComplex: String?
        var startTime: Double?
        var duration: Double?
        var toTime: Double?
        var maxVideoFrames: Int?
        var maxAudioFrames: Int?
        var hlsSegmentSeconds = 2.0
        var hlsSegmentType = "mpegts"
        var hlsListSize: Int?
        var shortest = false
        var colorSpace: VideoColorMatrix?
        var disableVideo = false
        var disableAudio = false
        var disableSubtitles = false
        var overwriteExisting: Bool?
        var optimizeForNetworkUse = false
        var fragmentedMP4 = false
        var threads: Int?
        var logLevel: LogLevel = .info
        var metadata: [String: String] = [:]

        func nextValue(_ flag: String, index: inout Int) throws -> String {
            index += 1
            guard index < args.count else {
                throw FFmpegError.invalidArguments("Missing value for \(flag)")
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
            case "-protocols":
                return .protocols
            case "-list_devices":
                let val = try nextValue(arg, index: &idx).lowercased()
                listDevices = (val == "true" || val == "1")
            case "-hide_banner", "-nostdin", "-stats", "-nostats":
                break
            case "-shortest":
                shortest = true
            case "-movflags":
                let val = try nextValue(arg, index: &idx).lowercased()
                let tokens = val.replacingOccurrences(of: "+", with: " ").split(separator: " ").map(
                    String.init)
                for tok in tokens {
                    switch tok {
                    case "faststart": optimizeForNetworkUse = true
                    case "frag_keyframe", "empty_moov", "default_base_moof": fragmentedMP4 = true
                    default: throw FFmpegError.unsupportedOption("-movflags '\(tok)'")
                    }
                }
            case "-hls_time":
                let val = try nextValue(arg, index: &idx)
                guard let secs = Double(val), secs > 0 else {
                    throw FFmpegError.invalidArguments("Invalid -hls_time: \(val)")
                }
                hlsSegmentSeconds = secs
            case "-hls_segment_type":
                let val = try nextValue(arg, index: &idx).lowercased()
                guard val == "mpegts" || val == "fmp4" else {
                    throw FFmpegError.unsupportedOption(
                        "-hls_segment_type '\(val)' (expected mpegts or fmp4)")
                }
                hlsSegmentType = val
            case "-hls_list_size":
                let val = try nextValue(arg, index: &idx)
                guard let size = Int(val), size >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid -hls_list_size: \(val)")
                }
                hlsListSize = size
            case "-crf":
                let val = try nextValue(arg, index: &idx)
                guard let crf = Double(val), (0.0...51.0).contains(crf) else {
                    throw FFmpegError.invalidArguments("Invalid -crf value '\(val)' (expected 0..51)")
                }
                videoQuality = max(0.05, min(1.0, 1.0 - (crf / 51.0)))
            case "-q:v", "-qscale:v":
                let val = try nextValue(arg, index: &idx)
                guard let qv = Double(val), (1.0...31.0).contains(qv) else {
                    throw FFmpegError.invalidArguments("Invalid \(arg) value '\(val)' (expected 1..31)")
                }
                videoQuality = max(0.05, min(1.0, 1.0 - ((qv - 1.0) / 30.0)))
            case "-preset":
                preset = try nextValue(arg, index: &idx).lowercased()
            case "-profile:v", "-vprofile":
                videoProfile = try nextValue(arg, index: &idx).lowercased()
            case "-level":
                videoLevel = try nextValue(arg, index: &idx).lowercased()
            case "-pix_fmt_in":
                let val = try nextValue(arg, index: &idx)
                guard let pf = RawPixelFormat(ffmpegName: val) else {
                    throw FFmpegError.unsupportedPixelFormat(val)
                }
                pendingPixelFormat = pf
            case "-strict":
                let val = try nextValue(arg, index: &idx).lowercased()
                guard ["experimental", "-2", "normal", "0", "unofficial", "-1"].contains(val) else {
                    throw FFmpegError.unsupportedOption("-strict '\(val)'")
                }
            case "-tune":
                let val = try nextValue(arg, index: &idx)
                throw FFmpegError.unsupportedOption(
                    "-tune '\(val)' is not supported by VideoToolbox backend.")
            case "-colorspace", "-color_primaries":
                let val = try nextValue(arg, index: &idx)
                guard let cs = VideoColorMatrix(ffmpegValue: val) else {
                    throw FFmpegError.unsupportedOption("\(arg) '\(val)' (expected bt601 or bt709)")
                }
                colorSpace = cs
            case "-start_number":
                let val = try nextValue(arg, index: &idx)
                guard let num = Int(val), num >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid -start_number: \(val)")
                }
                pendingStartNumber = num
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
            case "-stream_loop":
                let val = try nextValue(arg, index: &idx)
                guard let count = Int(val) else {
                    throw FFmpegError.invalidArguments("Invalid -stream_loop: \(val)")
                }
                pendingStreamLoop = count
            case "-f":
                let val = try nextValue(arg, index: &idx).lowercased()
                if args.dropFirst(idx).contains("-i") {
                    pendingFormat = val
                } else {
                    outputFormat = val
                }
            case "-pix_fmt":
                let val = try nextValue(arg, index: &idx)
                guard let pf = RawPixelFormat(ffmpegName: val) else {
                    throw FFmpegError.unsupportedPixelFormat(val)
                }
                if args.dropFirst(idx).contains("-i") {
                    pendingPixelFormat = pf
                } else {
                    outputPixelFormat = pf
                }
            case "-s":
                let val = try nextValue(arg, index: &idx)
                let dims = try VideoDimensions(parsing: val)
                if args.dropFirst(idx).contains("-i") {
                    pendingDimensions = dims
                } else {
                    outputDimensions = dims
                }
            case "-r":
                let val = try nextValue(arg, index: &idx)
                guard let rate = parseFrameRate(val), rate > 0 else {
                    throw FFmpegError.invalidArguments("Invalid frame rate: \(val)")
                }
                if args.dropFirst(idx).contains("-i") {
                    pendingFrameRate = rate
                } else {
                    outputFrameRate = rate
                }
            case "-ss":
                let val = try nextValue(arg, index: &idx)
                guard let secs = parseTimestamp(val), secs >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid start timestamp: \(val)")
                }
                if args.dropFirst(idx).contains("-i") {
                    pendingStartTime = secs
                } else {
                    startTime = secs
                }
            case "-t":
                let val = try nextValue(arg, index: &idx)
                guard let secs = parseTimestamp(val), secs >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid duration: \(val)")
                }
                if args.dropFirst(idx).contains("-i") {
                    pendingDuration = secs
                } else {
                    duration = secs
                }
            case "-to":
                let val = try nextValue(arg, index: &idx)
                guard let secs = parseTimestamp(val), secs >= 0 else {
                    throw FFmpegError.invalidArguments("Invalid -to timestamp: \(val)")
                }
                toTime = secs
            case "-i":
                let val = try nextValue(arg, index: &idx)
                if listDevices && pendingFormat == "avfoundation" {
                    return .listCaptureDevices
                }
                inputs.append(
                    InputSpec(
                        path: val,
                        format: pendingFormat,
                        pixelFormat: pendingPixelFormat,
                        dimensions: pendingDimensions,
                        frameRate: pendingFrameRate,
                        startTimeSeconds: pendingStartTime,
                        durationSeconds: pendingDuration,
                        streamLoop: pendingStreamLoop,
                        startNumber: pendingStartNumber
                    ))
                pendingFormat = nil
                pendingPixelFormat = nil
                pendingDimensions = nil
                pendingFrameRate = nil
                pendingStartTime = nil
                pendingDuration = nil
                pendingStreamLoop = nil
                pendingStartNumber = nil
            case "-map":
                let val = try nextValue(arg, index: &idx)
                maps.append(val)
            case "-c", "-codec":
                let val = try nextValue(arg, index: &idx).lowercased()
                videoCodec = val
                audioCodec = val
                subtitleCodec = val
            case "-c:v", "-vcodec", "-codec:v":
                videoCodec = try nextValue(arg, index: &idx).lowercased()
            case "-c:a", "-acodec", "-codec:a":
                audioCodec = try nextValue(arg, index: &idx).lowercased()
            case "-c:s", "-scodec", "-codec:s":
                subtitleCodec = try nextValue(arg, index: &idx).lowercased()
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
            case "-filter_complex", "-lavfi":
                filterComplex = try nextValue(arg, index: &idx)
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
                    throw FFmpegError.unsupportedOption(arg)
                }
                guard outputPath == nil else {
                    throw FFmpegError.invalidArguments(
                        "Unexpected extra positional argument '\(arg)' (output '\(outputPath ?? "")' already set)."
                    )
                }
                outputPath = arg
            }
            idx += 1
        }

        if listDevices && pendingFormat == "avfoundation" {
            return .listCaptureDevices
        }

        guard !inputs.isEmpty else {
            throw FFmpegError.missingInput
        }
        guard let resolvedOutput = outputPath else {
            throw FFmpegError.missingOutput
        }

        var job = TranscodeJob(inputs: inputs, outputPath: resolvedOutput)
        job.outputFormat = outputFormat
        job.outputPixelFormat = outputPixelFormat
        job.outputDimensions = outputDimensions
        job.outputFrameRate = outputFrameRate
        job.maps = maps
        job.videoCodec = videoCodec
        job.audioCodec = audioCodec
        job.subtitleCodec = subtitleCodec
        job.videoBitrate = videoBitrate
        job.audioBitrate = audioBitrate
        job.videoQuality = videoQuality
        job.preset = preset
        job.videoProfile = videoProfile
        job.videoLevel = videoLevel
        job.sampleRate = sampleRate
        job.channels = channels
        job.videoFilterGraph = videoFilterGraph
        job.audioFilterGraph = audioFilterGraph
        job.filterComplex = filterComplex
        // Preserve top-level startTime/duration if specified before a single input (FFmpeg behavior)
        if inputs.count == 1 {
            job.startTimeSeconds = startTime ?? inputs[0].startTimeSeconds
            job.durationSeconds = duration ?? inputs[0].durationSeconds
        } else {
            job.startTimeSeconds = startTime
            job.durationSeconds = duration
        }
        job.toTimeSeconds = toTime
        job.maxVideoFrames = maxVideoFrames
        job.maxAudioFrames = maxAudioFrames
        job.hlsSegmentSeconds = hlsSegmentSeconds
        job.hlsSegmentType = hlsSegmentType
        job.hlsListSize = hlsListSize
        job.shortest = shortest
        job.colorSpace = colorSpace
        job.disableVideo = disableVideo
        job.disableAudio = disableAudio
        job.disableSubtitles = disableSubtitles
        job.overwriteExisting = overwriteExisting
        job.optimizeForNetworkUse = optimizeForNetworkUse
        job.fragmentedMP4 = fragmentedMP4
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
            den != 0
        else {
            return nil
        }
        return num / den
    }
}
