import Darwin
import Foundation
import SwiftFFmpegGPU

struct BenchError: Error, CustomStringConvertible {
    let description: String
}

struct ExternalRun: Codable {
    var wallSeconds: Double
    var cpuSeconds: Double
    var frames: Int
    var framesPerSecond: Double { wallSeconds > 0 ? Double(frames) / wallSeconds : 0 }
    var cpuMillisecondsPerFrame: Double { frames > 0 ? cpuSeconds * 1000 / Double(frames) : 0 }
}

struct QualityResult: Codable {
    var psnrY: Double
    var psnrU: Double
    var psnrV: Double
    var psnrAverage: Double
}

struct Row: Codable {
    var name: String
    var framesPerSecond: Double
    var cpuMillisecondsPerFrame: Double
    var wallSeconds: Double
    var psnrY: Double?
    var psnrU: Double?
    var psnrV: Double?
    var psnrAverage: Double?
}

struct Options {
    var scratch = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "scratch/bench")
    var input: URL?
    var width = 1920
    var height = 1080
    var bitRate = 12_000_000
    var seconds = 60
    var repeats = 2
    var ffmpeg = "/opt/homebrew/bin/ffmpeg"
    var parityFrames = 60

    init(arguments: [String]) throws {
        var iterator = arguments.dropFirst().makeIterator()
        while let flag = iterator.next() {
            guard let value = iterator.next() else { throw BenchError(description: "missing value for \(flag)") }
            switch flag {
            case "--scratch": scratch = URL(filePath: value)
            case "--input": input = URL(filePath: value)
            case "--width": width = Int(value) ?? width
            case "--height": height = Int(value) ?? height
            case "--bitrate": bitRate = Int(value) ?? bitRate
            case "--seconds": seconds = Int(value) ?? seconds
            case "--repeats": repeats = max(1, Int(value) ?? repeats)
            case "--ffmpeg": ffmpeg = value
            case "--parity-frames": parityFrames = max(1, Int(value) ?? parityFrames)
            default: throw BenchError(description: "unknown flag \(flag)")
            }
        }
    }
}

func childCPUSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_CHILDREN, &usage)
    func value(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) * 1e-6 }
    return value(usage.ru_utime) + value(usage.ru_stime)
}

@discardableResult
func run(_ executable: String, _ arguments: [String]) throws -> (wall: Double, cpu: Double, stderr: String) {
    let process = Process()
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments
    let errorPipe = Pipe()
    process.standardError = errorPipe
    process.standardOutput = FileHandle.nullDevice
    let cpuBefore = childCPUSeconds()
    let clock = ContinuousClock()
    let start = clock.now
    try process.run()
    let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let elapsed = clock.now - start
    let wall = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
    let stderr = String(decoding: errorData, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw BenchError(description: "\(executable) failed (\(process.terminationStatus)):\n\(stderr.suffix(2000))")
    }
    return (wall, childCPUSeconds() - cpuBefore, stderr)
}

func ensureFixture(_ options: Options) throws -> URL {
    if let input = options.input { return input }
    let url = options.scratch.appending(path: "fixture-4k-hevc-main10-hdr10-\(options.seconds)s.mov")
    if FileManager.default.fileExists(atPath: url.path) { return url }
    print("generating \(url.lastPathComponent)")
    try run(
        options.ffmpeg,
        [
            "-hide_banner", "-y", "-f", "lavfi", "-i",
            "testsrc2=size=3840x2160:rate=30,format=yuv420p10le,noise=alls=6:allf=t",
            "-t", "\(options.seconds)", "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-b:v", "60M",
            "-tag:v", "hvc1", "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc",
            "-color_range", "tv", "-bsf:v",
            "hevc_metadata=colour_primaries=9:transfer_characteristics=16:matrix_coefficients=9:video_full_range_flag=0",
            url.path,
        ])
    return url
}

func frameCount(_ options: Options, _ url: URL) throws -> Int {
    let process = Process()
    process.executableURL = URL(filePath: options.ffmpeg).deletingLastPathComponent().appending(path: "ffprobe")
    process.arguments = [
        "-v", "error", "-select_streams", "v:0", "-count_packets", "-show_entries", "stream=nb_read_packets", "-of",
        "csv=p=0", url.path,
    ]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard let count = Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
        throw BenchError(description: "ffprobe could not count frames in \(url.lastPathComponent)")
    }
    return count
}

func probe(_ options: Options, _ url: URL, _ entry: String) throws -> String {
    let process = Process()
    process.executableURL = URL(filePath: options.ffmpeg).deletingLastPathComponent().appending(path: "ffprobe")
    process.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=\(entry)", "-of", "csv=p=0", url.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func quality(_ options: Options, output: URL, source: URL, raw: Bool = false) throws -> QualityResult {
    let graph =
        "[1:v]scale=\(options.width):\(options.height):flags=lanczos+accurate_rnd+full_chroma_int,format=yuv420p10le[ref];"
        + "[0:v]format=yuv420p10le[test];[test][ref]psnr=shortest=1"
    let input =
        raw
        ? [
            "-f", "rawvideo", "-pix_fmt", "p010le", "-s", "\(options.width)x\(options.height)", "-r", "30",
            "-colorspace", try probe(options, source, "color_space"), "-color_range", try probe(options, source, "color_range"),
            "-i", output.path,
        ]
        : ["-i", output.path]
    let result = try run(
        options.ffmpeg, ["-hide_banner"] + input + ["-i", source.path, "-lavfi", graph, "-f", "null", "-"])
    guard let line = result.stderr.split(separator: "\n").last(where: { $0.contains("PSNR y:") }) else {
        throw BenchError(description: "no PSNR line in ffmpeg output")
    }
    func field(_ name: String) -> Double {
        guard let range = line.range(of: " \(name):") else { return .nan }
        let rest = line[range.upperBound...].prefix { !$0.isWhitespace }
        return rest == "inf" ? .infinity : Double(rest) ?? .nan
    }
    return QualityResult(psnrY: field("y"), psnrU: field("u"), psnrV: field("v"), psnrAverage: field("average"))
}

func writeRawScaled(_ options: Options, source: URL, to url: URL, context: GPUContext) async throws {
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    let scale = Scale(width: options.width, height: options.height)
    var written = 0
    for try await frame in HardwareDecoder(url: source).frames(context: context) {
        let scaled = try await scale.apply(to: frame, context: context)
        let planes = scaled.planeData()
        var data = Data()
        for (index, plane) in planes.enumerated() {
            let rowBytes = plane.width * 2 * (index == 0 ? 1 : 2)
            for y in 0..<plane.height {
                data.append(contentsOf: plane.bytes[(y * plane.bytesPerRow)..<(y * plane.bytesPerRow + rowBytes)])
            }
        }
        try handle.write(contentsOf: data)
        written += 1
        if written == options.parityFrames { break }
    }
}

func ffmpegZeroCopy(_ options: Options, source: URL, output: URL, codecArguments: [String]) throws -> ExternalRun {
    let result = try run(
        options.ffmpeg,
        [
            "-hide_banner", "-y", "-hwaccel", "videotoolbox", "-hwaccel_output_format", "videotoolbox_vld",
            "-i", source.path, "-vf", "scale_vt=w=\(options.width):h=\(options.height)",
        ] + codecArguments + [output.path])
    return ExternalRun(wallSeconds: result.wall, cpuSeconds: result.cpu, frames: 0)
}

@main
struct Bench {
    static func main() async {
        do {
            if CommandLine.arguments.dropFirst().first == "transcode" {
                try await transcodeChild(Array(CommandLine.arguments.dropFirst(2)))
                return
            }
            try await runBench()
        } catch {
            FileHandle.standardError.write(Data("bench failed: \(error)\n".utf8))
            exit(1)
        }
    }

    static func transcodeChild(_ arguments: [String]) async throws {
        guard arguments.count == 5, let width = Int(arguments[2]), let height = Int(arguments[3]),
            let bitRate = Int(arguments[4])
        else { throw BenchError(description: "usage: transcode <input> <output> <width> <height> <bitrate>") }
        guard let context = GPUContext.shared else { throw BenchError(description: "no Metal 4 device") }
        let report = try await GPUTranscoder(
            input: URL(filePath: arguments[0]), output: URL(filePath: arguments[1]),
            filters: [Scale(width: width, height: height)],
            settings: EncoderSettings(codec: .hevc, rateControl: .averageBitRate(bitRate))
        ).run(context: context)
        let encoder = JSONEncoder()
        FileHandle.standardOutput.write(try encoder.encode(report))
    }

    static func structure(_ options: Options, _ url: URL) throws -> String {
        let bFrames = try probe(options, url, "has_b_frames")
        let process = Process()
        process.executableURL = URL(filePath: options.ffmpeg).deletingLastPathComponent().appending(path: "ffprobe")
        process.arguments = [
            "-v", "error", "-select_streams", "v:0", "-skip_frame", "nokey", "-show_entries", "frame=pts_time", "-of",
            "csv=p=0", url.path,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let keyframes = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").count
        process.waitUntilExit()
        let bitRate = (Double(try probe(options, url, "bit_rate")) ?? 0) / 1_000_000
        return String(format: "%.2f Mb/s, B-frame reorder depth %@, %d keyframes", bitRate, bFrames, keyframes)
    }

    static func runBench() async throws {
        let options = try Options(arguments: CommandLine.arguments)
        try FileManager.default.createDirectory(at: options.scratch, withIntermediateDirectories: true)
        guard let context = GPUContext.shared else { throw BenchError(description: "no Metal 4 device") }
        let source = try ensureFixture(options)
        let frames = try frameCount(options, source)
        print("source \(source.lastPathComponent): \(frames) frames, device \(context.deviceName)")

        var rows: [Row] = []

        func best<T>(_ runs: () async throws -> T, _ key: (T) -> Double) async throws -> T {
            var results: [T] = []
            for _ in 0..<options.repeats { results.append(try await runs()) }
            return results.min { key($0) < key($1) }!
        }

        let oursHEVC = options.scratch.appending(path: "swift-ffmpeg-hevc.mov")
        let executable = CommandLine.arguments[0]
        let ours = try await best({
            let result = try run(
                executable,
                [
                    "transcode", source.path, oursHEVC.path, "\(options.width)", "\(options.height)",
                    "\(options.bitRate)",
                ])
            return ExternalRun(wallSeconds: result.wall, cpuSeconds: result.cpu, frames: frames)
        }, \.wallSeconds)
        let oursQuality = try quality(options, output: oursHEVC, source: source)
        rows.append(
            Row(
                name: "swift-ffmpeg: VT decode → Metal 4 Lanczos → VT HEVC Main10 (whole process)",
                framesPerSecond: ours.framesPerSecond, cpuMillisecondsPerFrame: ours.cpuMillisecondsPerFrame,
                wallSeconds: ours.wallSeconds, psnrY: oursQuality.psnrY, psnrU: oursQuality.psnrU, psnrV: oursQuality.psnrV, psnrAverage: oursQuality.psnrAverage))

        let ffmpegHEVC = options.scratch.appending(path: "ffmpeg-scale_vt-hevc.mov")
        let theirs = try await best({
            try ffmpegZeroCopy(
                options, source: source, output: ffmpegHEVC,
                codecArguments: [
                    "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-b:v", "\(options.bitRate)", "-g", "60",
                    "-bf", "2", "-tag:v", "hvc1",
                ])
        }, \.wallSeconds)
        let theirsQuality = try quality(options, output: ffmpegHEVC, source: source)
        rows.append(
            Row(
                name: "ffmpeg 9.1: -hwaccel videotoolbox → scale_vt → hevc_videotoolbox (whole process)",
                framesPerSecond: Double(frames) / theirs.wallSeconds,
                cpuMillisecondsPerFrame: theirs.cpuSeconds * 1000 / Double(frames), wallSeconds: theirs.wallSeconds,
                psnrY: theirsQuality.psnrY, psnrU: theirsQuality.psnrU, psnrV: theirsQuality.psnrV, psnrAverage: theirsQuality.psnrAverage))

        let oursRaw = options.scratch.appending(path: "swift-ffmpeg-scaled.p010")
        try await writeRawScaled(options, source: source, to: oursRaw, context: context)
        let oursRawQuality = try quality(options, output: oursRaw, source: source, raw: true)
        rows.append(
            Row(
                name: "scaler parity, raw P010, first \(options.parityFrames) frames: swift-ffmpeg Metal 4 Lanczos",
                framesPerSecond: .nan, cpuMillisecondsPerFrame: .nan, wallSeconds: .nan,
                psnrY: oursRawQuality.psnrY, psnrU: oursRawQuality.psnrU, psnrV: oursRawQuality.psnrV,
                psnrAverage: oursRawQuality.psnrAverage))

        let ffmpegRaw = options.scratch.appending(path: "ffmpeg-scale_vt-scaled.p010")
        try run(
            options.ffmpeg,
            [
                "-hide_banner", "-y", "-hwaccel", "videotoolbox", "-hwaccel_output_format", "videotoolbox_vld",
                "-i", source.path, "-frames:v", "\(options.parityFrames)", "-vf",
                "scale_vt=w=\(options.width):h=\(options.height),hwdownload,format=p010le", "-f", "rawvideo",
                ffmpegRaw.path,
            ])
        let ffmpegRawQuality = try quality(options, output: ffmpegRaw, source: source, raw: true)
        rows.append(
            Row(
                name: "scaler parity, raw P010, first \(options.parityFrames) frames: ffmpeg scale_vt",
                framesPerSecond: .nan, cpuMillisecondsPerFrame: .nan, wallSeconds: .nan,
                psnrY: ffmpegRawQuality.psnrY, psnrU: ffmpegRawQuality.psnrU, psnrV: ffmpegRawQuality.psnrV,
                psnrAverage: ffmpegRawQuality.psnrAverage))
        for url in [oursRaw, ffmpegRaw] { try? FileManager.default.removeItem(at: url) }

        print("")
        print("PSNR is parity with ffmpeg's software scale=lanczos+accurate_rnd+full_chroma_int of the same source:")
        print("it measures closeness to that one kernel, not perceptual quality; scale_vt uses a different kernel.")
        print("fps and CPU are whole-process (launch, setup, shader compile included), best of \(options.repeats) runs,")
        print("\(frames) frames 3840x2160 → \(options.width)x\(options.height)")
        print("")
        for row in rows {
            print(row.name)
            print(
                String(
                    format:
                        "  %7.1f fps   %6.2f ms CPU/frame   %6.2f s wall   PSNR Y %.2f  U %.2f  V %.2f  avg %.2f dB",
                    row.framesPerSecond, row.cpuMillisecondsPerFrame, row.wallSeconds, row.psnrY ?? .nan,
                    row.psnrU ?? .nan, row.psnrV ?? .nan, row.psnrAverage ?? .nan))
        }
        print("")
        print("swift-ffmpeg output: \(try structure(options, oursHEVC))")
        print("ffmpeg output:       \(try structure(options, ffmpegHEVC))")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "n/a")
        let reportURL = options.scratch.appending(path: "report.json")
        try encoder.encode(rows).write(to: reportURL)
        print("report: \(reportURL.path)")
    }
}
