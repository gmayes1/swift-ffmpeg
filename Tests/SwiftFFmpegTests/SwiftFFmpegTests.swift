import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import System
import Testing
import VideoToolbox
@testable import SwiftFFmpegCore

@Suite("CLI & Capabilities")
struct CLICapabilitiesTests {
    @Test("Introspection flags parse and render non-empty output")
    func introspectionFlags() throws {
        let cases: [([String], String)] = [
            (["swift-ffmpeg", "-version"], "SwiftFFmpeg"),
            (["swift-ffmpeg", "-formats"], "File formats:"),
            (["swift-ffmpeg", "-demuxers"], "D "),
            (["swift-ffmpeg", "-muxers"], " E "),
            (["swift-ffmpeg", "-codecs"], "Codecs:"),
            (["swift-ffmpeg", "-filters"], "Filters:"),
            (["swift-ffmpeg", "-pix_fmts"], "Pixel formats:"),
            (["swift-ffmpeg", "-sample_fmts"], "name   depth"),
            (["ffprobe", "-version"], "ffprobe version"),
        ]

        for (argv, expected) in cases {
            let cmd = try CLIParser.parse(arguments: argv)
            let output: String
            switch cmd {
            case let .version(tool): output = Capabilities.renderVersion(toolName: tool)
            case let .formats(d, m): output = Capabilities.renderFormats(demuxersOnly: d, muxersOnly: m)
            case let .codecs(d, e): output = Capabilities.renderCodecs(decodersOnly: d, encodersOnly: e)
            case .filters: output = Capabilities.renderFilters()
            case .pixelFormats: output = Capabilities.renderPixelFormats()
            case .sampleFormats: output = Capabilities.renderSampleFormats()
            default:
                Issue.record("Unexpected parsed command for \(argv)")
                return
            }
            #expect(output.contains(expected))
        }
    }

    @Test("FFmpeg transcode flags parse accurately")
    func parseTranscodeFlags() throws {
        let cmd = try CLIParser.parse(arguments: [
            "swift-ffmpeg",
            "-y",
            "-ss", "00:01:05.5",
            "-f", "rawvideo",
            "-pix_fmt", "rgba",
            "-s", "hd720",
            "-r", "30000/1001",
            "-i", "input.raw",
            "-map", "0:v:0",
            "-map", "0:a:0",
            "-c:v", "hevc",
            "-b:v", "2.5M",
            "-c:a", "aac",
            "-b:a", "192k",
            "-ar", "48000",
            "-ac", "2",
            "-vf", "scale=640:-2,hflip",
            "-af", "volume=-6dB",
            "-movflags", "+faststart",
            "-t", "5.0",
            "-frames:v", "120",
            "-metadata", "title=Demo",
            "output.mp4",
        ])

        guard case let .transcode(job) = cmd else {
            Issue.record("Expected .transcode")
            return
        }
        #expect(job.overwriteExisting == true)
        #expect(job.optimizeForNetworkUse == true)
        #expect(job.startTimeSeconds == 65.5)
        #expect(job.inputFormat == "rawvideo")
        #expect(job.inputPixelFormat == .rgba)
        #expect(job.inputDimensions == (try VideoDimensions(width: 1280, height: 720)))
        #expect(abs((job.inputFrameRate ?? 0) - 29.97002997) < 0.001)
        #expect(job.maps == ["0:v:0", "0:a:0"])
        #expect(job.videoCodec == "hevc")
        #expect(job.videoBitrate == 2_500_000)
        #expect(job.audioCodec == "aac")
        #expect(job.audioBitrate == 192_000)
        #expect(job.sampleRate == 48_000)
        #expect(job.channels == 2)
        #expect(job.videoFilterGraph == "scale=640:-2,hflip")
        #expect(job.audioFilterGraph == "volume=-6dB")
        #expect(job.durationSeconds == 5.0)
        #expect(job.maxVideoFrames == 120)
        #expect(job.metadata["title"] == "Demo")
    }

    @Test("FFprobe flag parsing handles select_streams and output formats")
    func parseProbeFlags() throws {
        let cmd = try CLIParser.parse(arguments: [
            "ffprobe", "-v", "quiet", "-print_format", "compact",
            "-show_streams", "-select_streams", "v:0", "sample.mp4",
        ])
        guard case let .probe(opts) = cmd else {
            Issue.record("Expected .probe")
            return
        }
        #expect(opts.outputFormat == .compact)
        #expect(opts.showStreams == true)
        #expect(opts.showFormat == false)
        #expect(opts.selectStreams == "v:0")
        #expect(opts.path == "sample.mp4")
    }
}

@Suite("Raw Pixel Pipeline")
struct RawPixelPipelineTests {
    @Test("RGBA to BGRA conversion via pipe handles chunk boundaries and matches expected bytes")
    func pipeRGBAToBGRA() throws {
        let pixels: [UInt8] = [
            10, 20, 30, 40,
            255, 128, 64, 200,
            1, 2, 3, 4,
        ]
        let expected: [UInt8] = [
            30, 20, 10, 40,
            64, 128, 255, 200,
            3, 2, 1, 4,
        ]

        let inPipe = try FileDescriptor.pipe()
        let outPipe = try FileDescriptor.pipe()

        try inPipe.writeEnd.writeAll(pixels[0..<5])
        try inPipe.writeEnd.writeAll(pixels[5...])
        try inPipe.writeEnd.close()

        try RawPixelPipeline.convertRGBAToBGRA(
            inputFD: inPipe.readEnd,
            outputFD: outPipe.writeEnd
        )
        try inPipe.readEnd.close()
        try outPipe.writeEnd.close()

        var actual = [UInt8](repeating: 0, count: expected.count)
        let n = try actual.withUnsafeMutableBytes { try outPipe.readEnd.read(into: $0) }
        try outPipe.readEnd.close()

        #expect(n == expected.count)
        #expect(actual == expected)
    }

    @Test("Incomplete pixel input throws incompletePixelData")
    func incompletePixelThrows() throws {
        let inPipe = try FileDescriptor.pipe()
        let outPipe = try FileDescriptor.pipe()
        try inPipe.writeEnd.writeAll([1, 2, 3, 4, 5])
        try inPipe.writeEnd.close()

        #expect(throws: FFmpegError.self) {
            try RawPixelPipeline.convertRGBAToBGRA(
                inputFD: inPipe.readEnd,
                outputFD: outPipe.writeEnd
            )
        }
        try? inPipe.readEnd.close()
        try? outPipe.writeEnd.close()
    }

    @Test("Frame conversions cover rgb24, bgr24, gray, yuv420p, and nv12")
    func multiFormatFrameConversions() throws {
        let dims = try VideoDimensions(width: 4, height: 4)
        var rgba = [UInt8](repeating: 0, count: 4 * 4 * 4)
        for i in 0..<16 {
            rgba[i * 4 + 0] = UInt8((i * 15) % 256)
            rgba[i * 4 + 1] = UInt8((i * 7 + 40) % 256)
            rgba[i * 4 + 2] = UInt8((i * 11 + 80) % 256)
            rgba[i * 4 + 3] = 255
        }

        var rgb24 = [UInt8](repeating: 0, count: RawPixelFormat.rgb24.frameByteCount(width: 4, height: 4))
        try RawPixelPipeline.convertFrame(src: rgba.span, srcFormat: .rgba, srcDims: dims, dst: &rgb24, dstFormat: .rgb24, dstDims: dims)
        #expect(rgb24[0] == rgba[0] && rgb24[1] == rgba[1] && rgb24[2] == rgba[2])

        var bgr24 = [UInt8](repeating: 0, count: rgb24.count)
        try RawPixelPipeline.convertFrame(src: rgb24.span, srcFormat: .rgb24, srcDims: dims, dst: &bgr24, dstFormat: .bgr24, dstDims: dims)
        #expect(bgr24[0] == rgba[2] && bgr24[1] == rgba[1] && bgr24[2] == rgba[0])

        var roundTrip = [UInt8](repeating: 0, count: rgba.count)
        try RawPixelPipeline.convertFrame(src: bgr24.span, srcFormat: .bgr24, srcDims: dims, dst: &roundTrip, dstFormat: .rgba, dstDims: dims)
        #expect(roundTrip == rgba)

        var yuv = [UInt8](repeating: 0, count: RawPixelFormat.yuv420p.frameByteCount(width: 4, height: 4))
        try RawPixelPipeline.convertFrame(src: rgba.span, srcFormat: .rgba, srcDims: dims, dst: &yuv, dstFormat: .yuv420p, dstDims: dims)
        var yuvBack = [UInt8](repeating: 0, count: rgba.count)
        try RawPixelPipeline.convertFrame(src: yuv.span, srcFormat: .yuv420p, srcDims: dims, dst: &yuvBack, dstFormat: .rgba, dstDims: dims)
        #expect(yuvBack[3] == 255)

        var nv12 = [UInt8](repeating: 0, count: RawPixelFormat.nv12.frameByteCount(width: 4, height: 4))
        try RawPixelPipeline.convertFrame(src: rgba.span, srcFormat: .rgba, srcDims: dims, dst: &nv12, dstFormat: .nv12, dstDims: dims)
        var nv12Back = [UInt8](repeating: 0, count: rgba.count)
        try RawPixelPipeline.convertFrame(src: nv12.span, srcFormat: .nv12, srcDims: dims, dst: &nv12Back, dstFormat: .rgba, dstDims: dims)
        #expect(nv12Back[3] == 255)

        var gray = [UInt8](repeating: 0, count: RawPixelFormat.gray.frameByteCount(width: 4, height: 4))
        try RawPixelPipeline.convertFrame(src: rgba.span, srcFormat: .rgba, srcDims: dims, dst: &gray, dstFormat: .gray, dstDims: dims)
        #expect(gray.count == 16)
    }

    @Test("FFmpeg parity for rawvideo rgba->bgra")
    func ffmpegRawParity() throws {
        guard let ffmpeg = TestFixtures.findFFmpeg() else { return }
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dims = try VideoDimensions(width: 64, height: 48)
        let inputURL = tempDir.appending(component: "in.rgba")
        let swiftOut = tempDir.appending(component: "swift.bgra")
        let refOut = tempDir.appending(component: "ref.bgra")

        var bytes = [UInt8](repeating: 0, count: dims.width * dims.height * 4)
        for i in bytes.indices {
            bytes[i] = UInt8((i &* 31 &+ 7) & 0xff)
        }
        try Data(bytes).write(to: inputURL)

        var job = TranscodeJob(inputPath: inputURL.path(percentEncoded: false), outputPath: swiftOut.path(percentEncoded: false))
        job.inputFormat = "rawvideo"
        job.inputPixelFormat = .rgba
        job.outputFormat = "rawvideo"
        job.outputPixelFormat = .bgra
        job.overwriteExisting = true
        try RawPixelPipeline.runRawVideo(job: job)

        try TestFixtures.runProcess(ffmpeg, args: [
            "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgba",
            "-s", "64x48", "-i", inputURL.path(percentEncoded: false),
            "-pix_fmt", "bgra", "-f", "rawvideo", refOut.path(percentEncoded: false),
        ])

        let actualData = try Data(contentsOf: swiftOut)
        let refData = try Data(contentsOf: refOut)
        #expect(actualData == refData)
    }
}

@Suite("MediaProbe, Remux, Audio, and Video Transcode")
struct MediaPipelineTests {
    @Test("VideoFilterGraph parses chains and performs pixel-accurate vImage filters and PNG/JPEG export")
    func videoFilterCropFlipScaleBlurEq() throws {
        let filters = try VideoFilter.parseChain("crop=2:2:1:0,hflip")
        let processor = VideoFilterProcessor(filters: filters)

        var srcPB = try TranscodePipeline.makeMutablePixelBuffer(width: 4, height: 2)
        srcPB.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first, let base = plane.bytes.baseAddress else { return }
            let bpr = plane.properties.bytesPerRow
            for y in 0..<2 {
                for x in 0..<4 {
                    let offset = y * bpr + x * 4
                    base.storeBytes(of: UInt8((x + 1) * 10), toByteOffset: offset, as: UInt8.self)
                    base.storeBytes(of: UInt8(y * 50), toByteOffset: offset + 1, as: UInt8.self)
                    base.storeBytes(of: UInt8(0), toByteOffset: offset + 2, as: UInt8.self)
                    base.storeBytes(of: UInt8(255), toByteOffset: offset + 3, as: UInt8.self)
                }
            }
        }

        let dstPB = try TranscodePipeline.makeMutablePixelBuffer(width: 2, height: 2)
        let srcRO = CVReadOnlyPixelBuffer(srcPB)
        processor.apply(from: srcRO, to: dstPB)

        dstPB.withUnsafeBuffer { dstBuf in
            CVPixelBufferLockBaseAddress(dstBuf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(dstBuf, .readOnly) }
            let base = CVPixelBufferGetBaseAddress(dstBuf)!
            let x0Blue = base.load(fromByteOffset: 0, as: UInt8.self)
            let x1Blue = base.load(fromByteOffset: 4, as: UInt8.self)
            #expect(x0Blue == 30)
            #expect(x1Blue == 20)
        }

        // Verify scale, transpose, eq, gblur, boxblur, and PNG/JPEG export all run cleanly
        let fullChain = try VideoFilter.parseChain("scale=16:8,transpose=1,eq=brightness=0.05:contrast=1.1:saturation=0.9,gblur=sigma=1.0,boxblur=2")
        let fullProcessor = VideoFilterProcessor(filters: fullChain)
        let (outW, outH, pngData, jpgData) = try dstPB.withUnsafeBuffer { buf in
            let outPB = fullProcessor.processBGRA(buf)
            return (
                outPB.width,
                outPB.height,
                try fullProcessor.encodeImage(from: outPB, formatExtension: "png"),
                try fullProcessor.encodeImage(from: outPB, formatExtension: "jpg")
            )
        }
        #expect(outW == 8)
        #expect(outH == 16)
        #expect(pngData.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(jpgData.starts(with: [0xFF, 0xD8, 0xFF]))
    }

    @Test("MP4 -> Probe -> Remux -> Trim -> Filter -> Image & Rawvideo round-trip")
    func endToEndVideoPipeline() async throws {
        guard let ffmpeg = TestFixtures.findFFmpeg() else { return }
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mp4Out = tempDir.appending(component: "source.mp4")
        let movRemux = tempDir.appending(component: "remuxed.mov")
        let trimmedMov = tempDir.appending(component: "trimmed.mov")
        let videoOnlyMov = tempDir.appending(component: "video_only.mov")
        let pngOut = tempDir.appending(component: "frame.png")
        let rawOut = tempDir.appending(component: "decoded.rgba")

        // Generate 1s 128x96 H.264 + AAC MP4 fixture via FFmpeg
        try TestFixtures.runProcess(ffmpeg, args: [
            "-y", "-v", "error",
            "-f", "lavfi", "-i", "testsrc=size=128x96:rate=30:duration=1",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
            mp4Out.path(percentEncoded: false),
        ])

        // 1. MediaProbe inspects H.264 + AAC MP4 (JSON & compact)
        let probe = try await MediaProbe.inspect(path: mp4Out.path(percentEncoded: false))
        #expect(probe.format?.nb_streams == 2)
        #expect(probe.streams?.first(where: { $0.codec_type == "video" })?.codec_name == "h264")
        #expect(probe.streams?.first(where: { $0.codec_type == "video" })?.width == 128)
        #expect(probe.streams?.first(where: { $0.codec_type == "video" })?.height == 96)
        #expect(probe.streams?.first(where: { $0.codec_type == "audio" })?.codec_name == "aac")

        let compact = try probe.render(format: .compact)
        #expect(compact.contains("codec_name=h264"))

        // 2. Remux MP4 -> MOV and verify overwrite protection
        try await RemuxPipeline.remux(input: mp4Out.path(percentEncoded: false), output: movRemux.path(percentEncoded: false))
        let remuxProbe = try await MediaProbe.inspect(path: movRemux.path(percentEncoded: false))
        #expect(remuxProbe.format?.nb_streams == 2)

        await #expect(throws: FFmpegError.self) {
            try await RemuxPipeline.remux(input: mp4Out.path(percentEncoded: false), output: movRemux.path(percentEncoded: false), overwrite: nil)
        }

        // 3. Stream selection (-an) and Trimmed passthrough via AVAssetReader.outputProvider + AVAssetWriter.inputReceiver
        try await RemuxPipeline.remux(
            input: mp4Out.path(percentEncoded: false),
            output: videoOnlyMov.path(percentEncoded: false),
            disableAudio: true
        )
        let voProbe = try await MediaProbe.inspect(path: videoOnlyMov.path(percentEncoded: false))
        #expect(voProbe.format?.nb_streams == 1)
        #expect(voProbe.streams?.first?.codec_type == "video")

        try await RemuxPipeline.remux(
            input: mp4Out.path(percentEncoded: false),
            output: trimmedMov.path(percentEncoded: false),
            startTimeSeconds: 0.2,
            durationSeconds: 0.4
        )
        let trimmedProbe = try await MediaProbe.inspect(path: trimmedMov.path(percentEncoded: false))
        let trimmedDur = Double(trimmedProbe.format?.duration ?? "0") ?? 0
        #expect(trimmedDur > 0.15 && trimmedDur < 0.7)

        // 4. Null sink decode on audio-only / passthrough works everywhere; full video frame decode & VideoToolbox encode require IOSurface/VideoToolbox access
        if TestFixtures.isVideoToolboxAvailable() {
            // Export filtered PNG frame (-vf scale=64:48,hflip,eq=contrast=1.1)
            var pngJob = TranscodeJob(inputPath: mp4Out.path(percentEncoded: false), outputPath: pngOut.path(percentEncoded: false))
            pngJob.videoFilterGraph = "scale=64:48,hflip,eq=contrast=1.1"
            pngJob.maxVideoFrames = 1
            try await TranscodePipeline.run(job: pngJob)
            let pngData = try Data(contentsOf: pngOut)
            #expect(pngData.starts(with: [0x89, 0x50, 0x4E, 0x47]))

            // Decode filtered video to rawvideo rgba
            var rawOutJob = TranscodeJob(inputPath: mp4Out.path(percentEncoded: false), outputPath: rawOut.path(percentEncoded: false))
            rawOutJob.outputFormat = "rawvideo"
            rawOutJob.outputPixelFormat = .rgba
            rawOutJob.videoFilterGraph = "scale=64:48,vflip"
            rawOutJob.maxVideoFrames = 2
            try await TranscodePipeline.run(job: rawOutJob)
            let decodedRaw = try Data(contentsOf: rawOut)
            let expectedRawBytes = 64 * 48 * 4 * 2
            #expect(decodedRaw.count == expectedRawBytes)

            // Hardware VideoToolbox transcode
            let filteredMP4 = tempDir.appending(component: "filtered.mp4")
            var vtJob = TranscodeJob(inputPath: mp4Out.path(percentEncoded: false), outputPath: filteredMP4.path(percentEncoded: false))
            vtJob.videoFilterGraph = "scale=64:48,hflip"
            vtJob.videoCodec = "h264"
            vtJob.audioCodec = "aac"
            try await TranscodePipeline.run(job: vtJob)
            let vtProbe = try await MediaProbe.inspect(path: filteredMP4.path(percentEncoded: false))
            #expect(vtProbe.streams?.first(where: { $0.codec_type == "video" })?.width == 64)
        }
    }

    @Test("Audio decoding & transcoding supports WAV, AIFF, AAC, ALAC, FLAC, PCM-MOV, resampling, and volume filter")
    func audioFormatsAndParity() async throws {
        guard let ffmpeg = TestFixtures.findFFmpeg() else { return }
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appending(component: "tone.wav")
        let aiffURL = tempDir.appending(component: "tone.aiff")
        let aacURL = tempDir.appending(component: "tone.m4a")
        let alacURL = tempDir.appending(component: "tone_alac.m4a")
        let flacURL = tempDir.appending(component: "tone.flac")
        let pcmMovURL = tempDir.appending(component: "tone_pcm.mov")

        try TestFixtures.runProcess(ffmpeg, args: [
            "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=0.5",
            "-ac", "2", wavURL.path(percentEncoded: false),
        ])
        try TestFixtures.runProcess(ffmpeg, args: ["-y", "-v", "error", "-i", wavURL.path(percentEncoded: false), aiffURL.path(percentEncoded: false)])
        try TestFixtures.runProcess(ffmpeg, args: ["-y", "-v", "error", "-i", wavURL.path(percentEncoded: false), "-c:a", "aac", aacURL.path(percentEncoded: false)])
        try TestFixtures.runProcess(ffmpeg, args: ["-y", "-v", "error", "-i", wavURL.path(percentEncoded: false), "-c:a", "alac", alacURL.path(percentEncoded: false)])
        try TestFixtures.runProcess(ffmpeg, args: ["-y", "-v", "error", "-i", wavURL.path(percentEncoded: false), "-c:a", "flac", flacURL.path(percentEncoded: false)])
        try TestFixtures.runProcess(ffmpeg, args: ["-y", "-v", "error", "-i", wavURL.path(percentEncoded: false), "-c:a", "pcm_s16le", pcmMovURL.path(percentEncoded: false)])

        // All lossless sources must match FFmpeg s16le byte-for-byte
        for (label, url) in [("wav", wavURL), ("aiff", aiffURL), ("alac", alacURL), ("flac", flacURL), ("pcm_mov", pcmMovURL)] {
            let swiftPCM = tempDir.appending(component: "\(label)_swift.pcm")
            let refPCM = tempDir.appending(component: "\(label)_ref.pcm")

            var job = TranscodeJob(inputPath: url.path(percentEncoded: false), outputPath: swiftPCM.path(percentEncoded: false))
            job.maps = ["0:a:0"]
            job.outputFormat = "s16le"
            job.overwriteExisting = true
            try await AudioPipeline.decodeToRawPCM(job: job)

            try TestFixtures.runProcess(ffmpeg, args: [
                "-y", "-v", "error", "-i", url.path(percentEncoded: false),
                "-map", "0:a:0", "-f", "s16le", refPCM.path(percentEncoded: false),
            ])

            let actual = try Data(contentsOf: swiftPCM)
            let expected = try Data(contentsOf: refPCM)
            #expect(actual == expected, "Byte mismatch for lossless source \(label)")
        }

        // AAC M4A decodes cleanly to non-empty s16le PCM
        let aacPCM = tempDir.appending(component: "aac.pcm")
        var aacJob = TranscodeJob(inputPath: aacURL.path(percentEncoded: false), outputPath: aacPCM.path(percentEncoded: false))
        aacJob.maps = ["0:a:0"]
        aacJob.outputFormat = "s16le"
        aacJob.overwriteExisting = true
        try await AudioPipeline.decodeToRawPCM(job: aacJob)
        #expect(try Data(contentsOf: aacPCM).count > 40_000)

        // Resample + downmix + volume filter -> f32le
        let resampledF32 = tempDir.appending(component: "resampled.f32")
        var resampleJob = TranscodeJob(inputPath: wavURL.path(percentEncoded: false), outputPath: resampledF32.path(percentEncoded: false))
        resampleJob.outputFormat = "f32le"
        resampleJob.sampleRate = 24_000
        resampleJob.channels = 1
        resampleJob.audioFilterGraph = "volume=0.5"
        resampleJob.overwriteExisting = true
        try await AudioPipeline.decodeToRawPCM(job: resampleJob)
        let f32Data = try Data(contentsOf: resampledF32)
        // Polyphase resampler may trim a few tail samples (~47,500..48,100 bytes for 0.5s 24kHz mono f32)
        #expect((47_500...48_100).contains(f32Data.count))

        // Container audio transcode: WAV -> M4A (AAC) and WAV -> M4A (ALAC)
        let outAAC = tempDir.appending(component: "transcoded_aac.m4a")
        var aacEncodeJob = TranscodeJob(inputPath: wavURL.path(percentEncoded: false), outputPath: outAAC.path(percentEncoded: false))
        aacEncodeJob.audioCodec = "aac"
        aacEncodeJob.audioBitrate = 128_000
        try await TranscodePipeline.run(job: aacEncodeJob)
        let aacOutProbe = try await MediaProbe.inspect(path: outAAC.path(percentEncoded: false))
        #expect(aacOutProbe.streams?.first?.codec_name == "aac")

        let outALAC = tempDir.appending(component: "transcoded_alac.m4a")
        var alacEncodeJob = TranscodeJob(inputPath: wavURL.path(percentEncoded: false), outputPath: outALAC.path(percentEncoded: false))
        alacEncodeJob.audioCodec = "alac"
        try await TranscodePipeline.run(job: alacEncodeJob)
        let alacOutProbe = try await MediaProbe.inspect(path: outALAC.path(percentEncoded: false))
        #expect(alacOutProbe.streams?.first?.codec_name == "alac")
    }
}

private enum TestFixtures {
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func findFFmpeg() -> String? {
        for candidate in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func isVideoToolboxAvailable() -> Bool {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: 128,
            height: 96,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        if let session {
            VTCompressionSessionInvalidate(session)
        }
        return status == noErr
    }

    static func runProcess(_ executable: String, args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(filePath: executable)
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw FFmpegError.mediaFailure("Reference tool failed (\(proc.terminationStatus)): \(errText)")
        }
    }
}
