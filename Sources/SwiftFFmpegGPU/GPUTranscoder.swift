import CoreMedia
import Darwin
import Foundation

public struct TranscodeReport: Sendable, Codable {
    public var frames: Int
    public var wallSeconds: Double
    public var cpuSeconds: Double
    public var framesPerSecond: Double { wallSeconds > 0 ? Double(frames) / wallSeconds : 0 }
    public var cpuMillisecondsPerFrame: Double { frames > 0 ? cpuSeconds * 1000 / Double(frames) : 0 }
    public var telemetry: GPUTelemetrySnapshot

    enum CodingKeys: String, CodingKey {
        case frames, wallSeconds, cpuSeconds, framesPerSecond, cpuMillisecondsPerFrame, telemetry
    }

    public init(frames: Int, wallSeconds: Double, cpuSeconds: Double, telemetry: GPUTelemetrySnapshot) {
        self.frames = frames
        self.wallSeconds = wallSeconds
        self.cpuSeconds = cpuSeconds
        self.telemetry = telemetry
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        frames = try container.decode(Int.self, forKey: .frames)
        wallSeconds = try container.decode(Double.self, forKey: .wallSeconds)
        cpuSeconds = try container.decode(Double.self, forKey: .cpuSeconds)
        telemetry = try container.decode(GPUTelemetrySnapshot.self, forKey: .telemetry)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(frames, forKey: .frames)
        try container.encode(wallSeconds, forKey: .wallSeconds)
        try container.encode(cpuSeconds, forKey: .cpuSeconds)
        try container.encode(framesPerSecond, forKey: .framesPerSecond)
        try container.encode(cpuMillisecondsPerFrame, forKey: .cpuMillisecondsPerFrame)
        try container.encode(telemetry, forKey: .telemetry)
    }
}

public enum ProcessCPUTime {
    public static func seconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func value(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) * 1e-6 }
        return value(usage.ru_utime) + value(usage.ru_stime)
    }
}

public struct GPUTranscoder: Sendable {
    public var input: URL
    public var output: URL
    public var filters: [any GPUFilter]
    public var settings: EncoderSettings
    public var audio: AudioMode
    public var framesInFlight: Int

    public init(
        input: URL, output: URL, filters: [any GPUFilter], settings: EncoderSettings = EncoderSettings(),
        audio: AudioMode = .passthrough, framesInFlight: Int = 3
    ) {
        self.input = input
        self.output = output
        self.filters = filters
        self.settings = settings
        self.audio = audio
        self.framesInFlight = max(1, framesInFlight)
    }

    public func run(context: GPUContext) async throws -> TranscodeReport {
        guard input.resolvingSymlinksInPath().standardizedFileURL != output.resolvingSymlinksInPath().standardizedFileURL
        else { throw GPUError.writerFailed("output would overwrite the input \(input.lastPathComponent)") }
        let startTelemetry = context.telemetry.snapshot
        let startCPU = ProcessCPUTime.seconds()
        let clock = ContinuousClock()
        let start = clock.now
        let chain = GPUFilterChain(filters)
        let window = framesInFlight
        let frames = try await withThrowingTaskGroup(of: (Int, GPUFrame).self) { group in
            var encoder: HardwareEncoder?
            var ready: [Int: GPUFrame] = [:]
            var nextToEncode = 0
            var submitted = 0
            var inFlight = 0

            func encodeReady() async throws {
                while let frame = ready.removeValue(forKey: nextToEncode) {
                    if encoder == nil {
                        encoder = try HardwareEncoder(
                            outputURL: output, width: frame.width, height: frame.height, color: frame.color,
                            bitDepth: frame.pixelFormat.bitDepth, settings: settings,
                            copyingAudioFrom: audio == .passthrough ? input : nil, context: context)
                    }
                    try await encoder?.encode(frame)
                    nextToEncode += 1
                }
            }

            func collectOne() async throws {
                guard let (index, frame) = try await group.next() else { return }
                inFlight -= 1
                ready[index] = frame
                try await encodeReady()
            }

            do {
                for try await frame in HardwareDecoder(url: input).frames(context: context) {
                    let index = submitted
                    group.addTask { (index, try await chain.apply(to: frame, context: context)) }
                    submitted += 1
                    inFlight += 1
                    if inFlight >= window { try await collectOne() }
                }
                while inFlight > 0 { try await collectOne() }
                guard let encoder else {
                    throw GPUError.readerFailed("no frames decoded from \(input.lastPathComponent)")
                }
                try await encoder.finish()
                return nextToEncode
            } catch {
                group.cancelAll()
                await encoder?.cancel()
                throw error
            }
        }

        let elapsed = clock.now - start
        let wall = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        let end = context.telemetry.snapshot
        let delta = GPUTelemetrySnapshot(
            gpuSubmissions: end.gpuSubmissions - startTelemetry.gpuSubmissions,
            gpuSubmissionSeconds: end.gpuSubmissionSeconds - startTelemetry.gpuSubmissionSeconds,
            framesDecoded: end.framesDecoded - startTelemetry.framesDecoded,
            framesEncoded: end.framesEncoded - startTelemetry.framesEncoded,
            cpuPixelAccesses: end.cpuPixelAccesses - startTelemetry.cpuPixelAccesses)
        return TranscodeReport(
            frames: frames, wallSeconds: wall, cpuSeconds: ProcessCPUTime.seconds() - startCPU, telemetry: delta)
    }
}
