import CoreMedia
import Foundation
import Testing

@testable import SwiftFFmpegGPU

extension GPUPipelineTests {
    private static func fixture(in directory: URL, audio: [String], audioOffset: Double = 0) throws -> URL {
        let url = directory.appending(path: "with-audio.mov")
        var arguments = ["-y", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=4,format=yuv420p10le"]
        for index in audio.indices {
            arguments += [
                "-itsoffset", "\(audioOffset)", "-f", "lavfi", "-i",
                "sine=frequency=\(440 * (index + 1)):sample_rate=48000:duration=4",
            ]
        }
        arguments += ["-map", "0:v"]
        for (index, codec) in audio.enumerated() {
            arguments += ["-map", "\(index + 1):a", "-c:a:\(index)", codec]
        }
        arguments += [
            "-metadata:s:a:0", "language=fra", "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-b:v", "5M",
            "-tag:v", "hvc1", url.path,
        ]
        try FFmpegTool.run(arguments)
        return url
    }

    private static func packetHash(_ url: URL, track: Int) throws -> String {
        let output = try FFmpegTool.run([
            "-i", url.path, "-map", "0:a:\(track)", "-c", "copy", "-f", "streamhash", "-hash", "md5", "-",
        ])
        return String(decoding: output, as: UTF8.self)
    }

    private static func samples(_ url: URL, track: Int) throws -> Data {
        try FFmpegTool.run(["-i", url.path, "-map", "0:a:\(track)", "-f", "s16le", "-"])
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), .timeLimit(.minutes(1)), arguments: [
        ["aac"], ["pcm_s24le"], ["alac"], ["aac", "alac"],
    ])
    func `audio packets are copied bit for bit`(codecs: [String]) async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try Self.fixture(in: directory, audio: codecs)
        let output = directory.appending(path: "out.mov")
        let report = try await GPUTranscoder(
            input: source, output: output, filters: [Scale(width: 320, height: 180)]
        ).run(context: context)
        #expect(report.frames == 120)
        #expect(report.telemetry.cpuPixelAccesses == 0)
        let copied = try await AudioPassthrough(url: output)
        #expect(copied.tracks.count == codecs.count)
        #expect(copied.tracks.first?.languageCode == "fra")
        for track in codecs.indices {
            #expect(try Self.packetHash(source, track: track) == Self.packetHash(output, track: track))
            #expect(try Self.samples(source, track: track) == Self.samples(output, track: track))
        }
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), .timeLimit(.minutes(1)), arguments: [0.5, -0.5])
    func `an audio offset survives the transcode`(offset: Double) async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try Self.fixture(in: directory, audio: ["aac"], audioOffset: offset)
        let output = directory.appending(path: "out.mov")
        _ = try await GPUTranscoder(input: source, output: output, filters: []).run(context: context)
        let before = try Self.monoSamples(source)
        let after = try Self.monoSamples(output)
        #expect(Self.leadingSilence(before) == Self.leadingSilence(after))
        #expect(before == after)
    }

    private static func monoSamples(_ url: URL) throws -> [Int16] {
        let data = try FFmpegTool.run([
            "-i", url.path, "-map", "0:a:0", "-af", "aresample=async=1:first_pts=0,atrim=end=3.4", "-f", "s16le", "-",
        ])
        return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    private static func leadingSilence(_ samples: [Int16]) -> Int {
        samples.firstIndex { abs(Int($0)) > 200 } ?? samples.count
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), .timeLimit(.minutes(1)))
    func `a trimmed clip keeps its cut in picture and sound`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try Self.fixture(in: directory, audio: ["aac"])
        let trimmed = directory.appending(path: "trimmed.mov")
        try FFmpegTool.run(["-ss", "0.5", "-i", source.path, "-c", "copy", trimmed.path])
        let output = directory.appending(path: "out.mov")
        let report = try await GPUTranscoder(input: trimmed, output: output, filters: []).run(context: context)
        #expect(report.frames == 105)
        var times: [Double] = []
        for try await frame in HardwareDecoder(url: output).frames(context: context) {
            times.append(frame.presentationTime.seconds)
        }
        #expect(times.count == 105)
        #expect(abs((times.first ?? 1) - 0) < 0.001)
        #expect(try Self.monoSamples(trimmed) == Self.monoSamples(output))
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), .timeLimit(.minutes(1)))
    func `discarding audio writes a video-only file`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try Self.fixture(in: directory, audio: ["aac"])
        let output = directory.appending(path: "out.mov")
        _ = try await GPUTranscoder(input: source, output: output, filters: [], audio: .discard).run(context: context)
        #expect(try await AudioPassthrough(url: output).tracks.isEmpty)
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), .timeLimit(.minutes(1)))
    func `audio the container cannot hold fails and leaves no file`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try Self.fixture(in: directory, audio: ["pcm_mulaw"])
        let output = directory.appending(path: "out.mp4")
        await #expect(throws: GPUError.self) {
            try await GPUTranscoder(input: source, output: output, filters: []).run(context: context)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func `writing over the input is refused and the input survives`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mov")
        let link = directory.appending(path: "link.mov")
        let contents = Data("source".utf8)
        try contents.write(to: source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        for output in [source, link] {
            await #expect(throws: GPUError.self) {
                try await GPUTranscoder(input: source, output: output, filters: []).run(context: context)
            }
        }
        #expect(try Data(contentsOf: source) == contents)
    }
}
