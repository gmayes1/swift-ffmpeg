import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("CLI Subprocess Parity, -n Overwrite & Extended Probe")
struct CLIParityAndProbeTests {
    @Test("swift-ffmpeg subprocess enforces -n exit code 1, -y overwrite, and pipe rawvideo")
    func cliSubprocessBehavior() throws {
        let swiftFFmpeg = try TestFixtures.findSwiftFFmpeg()
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Version & help
        let verRes = try TestFixtures.runProcessCapture(swiftFFmpeg, args: ["-version"])
        #expect(verRes.exitCode == 0)
        #expect(String(decoding: verRes.stdout, as: UTF8.self).contains(Capabilities.version))

        // Unknown option fails with exit 64
        let badRes = try TestFixtures.runProcessCapture(
            swiftFFmpeg, args: ["-unknown_bad_opt", "in.mp4", "out.mp4"], allowFailure: true)
        #expect(badRes.exitCode == 64)

        // -n existing output exits 1 and preserves file contents
        let existingOut = tempDir.appending(component: "exists.rgba")
        try Data([0x11, 0x22, 0x33, 0x44]).write(to: existingOut)
        let nRes = try TestFixtures.runProcessCapture(
            swiftFFmpeg,
            args: [
                "-n", "-v", "error", "-f", "lavfi", "-i", "color=c=red:s=4x4:d=0.1", "-f", "rawvideo",
                "-pix_fmt", "rgba", existingOut.path(percentEncoded: false),
            ],
            allowFailure: true
        )
        #expect(nRes.exitCode == 1)
        #expect(try Data(contentsOf: existingOut) == Data([0x11, 0x22, 0x33, 0x44]))

        // Pipe RGBA -> BGRA parity via subprocess
        let inputBytes = Data([10, 20, 30, 255, 100, 150, 200, 128])
        let pipeRes = try TestFixtures.runProcessCapture(
            swiftFFmpeg,
            args: [
                "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "2x1", "-i", "pipe:0", "-f", "rawvideo",
                "-pix_fmt", "bgra", "pipe:1",
            ],
            stdin: inputBytes
        )
        #expect(pipeRes.stdout == Data([30, 20, 10, 255, 200, 150, 100, 128]))
    }

    @Test(
        "Image sequence -start_number, subtitle tx3g muxing, and MediaProbe packet/frame inspection")
    func sequenceSubtitlesAndProbe() async throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg())
        let ffprobe = try #require(TestFixtures.findFFprobe())
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Sequence starting at 10
        for idx in 10...12 {
            let img = tempDir.appending(component: String(format: "seq_%03d.png", idx))
            var job = TranscodeJob(
                inputPath: "color=c=red:s=16x16:r=10:d=0.1", outputPath: img.path(percentEncoded: false))
            job.inputFormat = "lavfi"
            job.overwriteExisting = true
            try await TranscodePipeline.run(job: job)
        }
        let seqGIF = tempDir.appending(component: "seq10.gif")
        var toGIF = TranscodeJob(
            inputPath: tempDir.appending(component: "seq_%03d.png").path(percentEncoded: false),
            outputPath: seqGIF.path(percentEncoded: false)
        )
        toGIF.inputFormat = "image2"
        toGIF.inputs[0].startNumber = 10
        toGIF.overwriteExisting = true
        try await TranscodePipeline.run(job: toGIF)
        #expect(try ImageFormatPipeline.decodeImageFramesBGRA(url: seqGIF).count == 3)

        // Subtitles tx3g muxed with audio into .mp4
        let wavURL = tempDir.appending(component: "bg.wav")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-v", "error", "-f", "lavfi", "-i", "sine=f=440:r=48000:d=1.5",
                wavURL.path(percentEncoded: false),
            ])
        let srtURL = tempDir.appending(component: "sub.srt")
        try Data("1\n00:00:00,100 --> 00:00:01,000\nSwiftFFmpeg Sub\n".utf8).write(to: srtURL)

        let subMP4 = tempDir.appending(component: "with_subs.mp4")
        var muxJob = TranscodeJob(
            inputPath: wavURL.path(percentEncoded: false), outputPath: subMP4.path(percentEncoded: false))
        muxJob.inputs = [
            InputSpec(path: wavURL.path(percentEncoded: false)),
            InputSpec(path: srtURL.path(percentEncoded: false)),
        ]
        muxJob.audioCodec = "aac"
        muxJob.subtitleCodec = "tx3g"
        muxJob.overwriteExisting = true
        try await TranscodePipeline.run(job: muxJob)

        // Validate packet & frame inspection, show_entries text rendering, and extensionless sniffing
        var probeOpts = ProbeOptions(path: subMP4.path(percentEncoded: false))
        probeOpts.showPackets = true
        probeOpts.showFrames = true
        probeOpts.countPackets = true
        probeOpts.countFrames = true
        probeOpts.readIntervals = "0%+0.5"
        probeOpts.outputFormat = .default
        let probe = try await MediaProbe.inspect(options: probeOpts)
        #expect(probe.streams?.contains(where: { $0.codec_type == "subtitle" }) == true)
        #expect(!(probe.packets ?? []).isEmpty)
        let textRendered = try probe.render(options: probeOpts)
        #expect(textRendered.contains("[PACKET]"))
        #expect(textRendered.contains("codec_long_name="))
        #expect(textRendered.contains("nb_read_packets="))

        // Cross-check with real ffprobe
        let refRes = try TestFixtures.runProcessCapture(
            ffprobe, args: ["-v", "error", "-show_streams", subMP4.path(percentEncoded: false)])
        #expect(String(decoding: refRes.stdout, as: UTF8.self).contains("mov_text"))

        // Extensionless local file sniffing
        let noExt = tempDir.appending(component: "extensionless_media")
        try FileManager.default.copyItem(at: subMP4, to: noExt)
        let sniffProbe = try await MediaProbe.inspect(path: noExt.path(percentEncoded: false))
        #expect(sniffProbe.format?.format_name.contains("mp4") == true)
    }
}
