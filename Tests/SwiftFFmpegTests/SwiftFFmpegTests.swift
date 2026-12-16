import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import System
import Testing
@testable import SwiftFFmpegCore

@Suite("CLI & Capabilities")
struct CLICapabilitiesTests {
    @Test("Introspection flags parse and render non-empty output", arguments: [
        (["swift-ffmpeg", "-version"], "SwiftFFmpeg"),
        (["swift-ffmpeg", "-formats"], "File formats:"),
        (["swift-ffmpeg", "-demuxers"], "D "),
        (["swift-ffmpeg", "-muxers"], " E "),
        (["swift-ffmpeg", "-codecs"], "Codecs:"),
        (["swift-ffmpeg", "-filters"], "Filters:"),
        (["swift-ffmpeg", "-pix_fmts"], "Pixel formats:"),
        (["swift-ffmpeg", "-sample_fmts"], "name   depth"),
        (["swift-ffmpeg", "-protocols"], "Supported file protocols:"),
        (["ffprobe", "-version"], "ffprobe version"),
    ])
    func introspectionFlags(argv: [String], expected: String) throws {
        let cmd = try CLIParser.parse(arguments: argv)
        let output: String
        switch cmd {
        case let .version(tool): output = Capabilities.renderVersion(toolName: tool)
        case let .formats(d, m): output = Capabilities.renderFormats(demuxersOnly: d, muxersOnly: m)
        case let .codecs(d, e): output = Capabilities.renderCodecs(decodersOnly: d, encodersOnly: e)
        case .filters: output = Capabilities.renderFilters()
        case .pixelFormats: output = Capabilities.renderPixelFormats()
        case .sampleFormats: output = Capabilities.renderSampleFormats()
        case .protocols: output = Capabilities.renderProtocols()
        default:
            Issue.record("Unexpected parsed command for \(argv)")
            return
        }
        #expect(output.contains(expected))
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

    @Test("Multi-input, filter_complex, hls_time, show_entries, and ffplay flags parse accurately")
    func parseExtendedFlags() throws {
        let cmd = try CLIParser.parse(arguments: [
            "swift-ffmpeg", "-y",
            "-f", "lavfi", "-i", "testsrc=s=64x48:r=10:d=0.5",
            "-i", "overlay.png",
            "-filter_complex", "[0:v][1:v]overlay=4:8",
            "-hls_time", "2.0",
            "-c:s", "webvtt",
            "out.mkv",
        ])
        guard case let .transcode(job) = cmd else {
            Issue.record("Expected .transcode")
            return
        }
        #expect(job.inputs.count == 2)
        #expect(job.inputs[0].format == "lavfi")
        #expect(job.filterComplex == "[0:v][1:v]overlay=4:8")
        #expect(job.hlsSegmentSeconds == 2.0)
        #expect(job.subtitleCodec == "webvtt")

        let probeCmd = try CLIParser.parse(arguments: [
            "ffprobe", "-v", "error", "-show_chapters",
            "-show_entries", "stream=codec_name,width:format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1",
            "movie.mp4",
        ])
        guard case let .probe(probeOpts) = probeCmd else {
            Issue.record("Expected .probe")
            return
        }
        #expect(probeOpts.noPrintWrappers == true)
        #expect(probeOpts.noKey == true)
        #expect(probeOpts.showChapters == true)
        #expect(probeOpts.showEntries["stream"] == ["codec_name", "width"])
        #expect(probeOpts.showEntries["format"] == ["duration"])

        let playCmd = try CLIParser.parse(arguments: ["ffplay", "-nodisp", "tone.wav"])
        guard case let .play(playPath) = playCmd else {
            Issue.record("Expected .play")
            return
        }
        #expect(playPath == "tone.wav")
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

        try dstPB.withUnsafeBuffer { dstBuf in
            CVPixelBufferLockBaseAddress(dstBuf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(dstBuf, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(dstBuf))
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

        // 4. Hardware VideoToolbox decode/encode and IOSurface-backed AVAssetReader frame decode
        await withKnownIssue("VideoToolbox/IOSurface XPC services are unavailable inside the sandbox", isIntermittent: true) {
            var pngJob = TranscodeJob(inputPath: mp4Out.path(percentEncoded: false), outputPath: pngOut.path(percentEncoded: false))
            pngJob.videoFilterGraph = "scale=64:48,hflip,eq=contrast=1.1"
            pngJob.maxVideoFrames = 1
            try await TranscodePipeline.run(job: pngJob)
            let pngData = try Data(contentsOf: pngOut)
            #expect(pngData.starts(with: [0x89, 0x50, 0x4E, 0x47]))

            var rawOutJob = TranscodeJob(inputPath: mp4Out.path(percentEncoded: false), outputPath: rawOut.path(percentEncoded: false))
            rawOutJob.outputFormat = "rawvideo"
            rawOutJob.outputPixelFormat = .rgba
            rawOutJob.videoFilterGraph = "scale=64:48,vflip"
            rawOutJob.maxVideoFrames = 2
            try await TranscodePipeline.run(job: rawOutJob)
            let decodedRaw = try Data(contentsOf: rawOut)
            let expectedRawBytes = 64 * 48 * 4 * 2
            #expect(decodedRaw.count == expectedRawBytes)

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

    @Test("Lossless audio decoding matches FFmpeg s16le byte-for-byte", arguments: [
        ("wav", nil as String?),
        ("aiff", nil as String?),
        ("m4a", "alac"),
        ("flac", "flac"),
        ("mov", "pcm_s16le"),
    ])
    func losslessAudioParity(ext: String, codec: String?) async throws {
        guard let ffmpeg = TestFixtures.findFFmpeg() else { return }
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appending(component: "tone.wav")
        try TestFixtures.runProcess(ffmpeg, args: [
            "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=0.3",
            "-ac", "2", wavURL.path(percentEncoded: false),
        ])

        let sourceURL = ext == "wav" ? wavURL : tempDir.appending(component: "tone.\(ext)")
        if ext != "wav" {
            var genArgs = ["-y", "-v", "error", "-i", wavURL.path(percentEncoded: false)]
            if let codec { genArgs += ["-c:a", codec] }
            genArgs.append(sourceURL.path(percentEncoded: false))
            try TestFixtures.runProcess(ffmpeg, args: genArgs)
        }

        let swiftPCM = tempDir.appending(component: "swift.pcm")
        let refPCM = tempDir.appending(component: "ref.pcm")

        var job = TranscodeJob(inputPath: sourceURL.path(percentEncoded: false), outputPath: swiftPCM.path(percentEncoded: false))
        job.maps = ["0:a:0"]
        job.outputFormat = "s16le"
        job.overwriteExisting = true
        try await AudioPipeline.decodeToRawPCM(job: job)

        try TestFixtures.runProcess(ffmpeg, args: [
            "-y", "-v", "error", "-i", sourceURL.path(percentEncoded: false),
            "-map", "0:a:0", "-f", "s16le", refPCM.path(percentEncoded: false),
        ])

        let actual = try Data(contentsOf: swiftPCM)
        let expected = try Data(contentsOf: refPCM)
        #expect(actual == expected)
    }

    @Test("Audio decoding & transcoding supports AAC, resampling, volume filter, and M4A encoding")
    func audioLossyResampleAndEncode() async throws {
        guard let ffmpeg = TestFixtures.findFFmpeg() else { return }
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appending(component: "tone.wav")
        let aacURL = tempDir.appending(component: "tone.m4a")
        try TestFixtures.runProcess(ffmpeg, args: [
            "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=0.5",
            "-ac", "2", wavURL.path(percentEncoded: false),
        ])
        try TestFixtures.runProcess(ffmpeg, args: ["-y", "-v", "error", "-i", wavURL.path(percentEncoded: false), "-c:a", "aac", aacURL.path(percentEncoded: false)])

        let aacPCM = tempDir.appending(component: "aac.pcm")
        var aacJob = TranscodeJob(inputPath: aacURL.path(percentEncoded: false), outputPath: aacPCM.path(percentEncoded: false))
        aacJob.maps = ["0:a:0"]
        aacJob.outputFormat = "s16le"
        aacJob.overwriteExisting = true
        try await AudioPipeline.decodeToRawPCM(job: aacJob)
        #expect(try Data(contentsOf: aacPCM).count > 40_000)

        let resampledF32 = tempDir.appending(component: "resampled.f32")
        var resampleJob = TranscodeJob(inputPath: wavURL.path(percentEncoded: false), outputPath: resampledF32.path(percentEncoded: false))
        resampleJob.outputFormat = "f32le"
        resampleJob.sampleRate = 24_000
        resampleJob.channels = 1
        resampleJob.audioFilterGraph = "volume=0.5"
        resampleJob.overwriteExisting = true
        try await AudioPipeline.decodeToRawPCM(job: resampleJob)
        let f32Data = try Data(contentsOf: resampledF32)
        #expect((47_500...48_100).contains(f32Data.count))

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

@Suite("Synthetic Sources, Video & Audio DSP, Filter Complex")
struct SyntheticAndDSPTests {
    @Test("lavfi video sources generate rawvideo, PPM, and animated GIF")
    func lavfiVideoGeneration() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rawOut = tempDir.appending(component: "testsrc.rgba")
        var rawJob = TranscodeJob(inputPath: "testsrc=s=32x24:r=10:d=0.3", outputPath: rawOut.path(percentEncoded: false))
        rawJob.inputFormat = "lavfi"
        rawJob.outputFormat = "rawvideo"
        rawJob.outputPixelFormat = .rgba
        rawJob.overwriteExisting = true
        try await TranscodePipeline.run(job: rawJob)
        #expect(try Data(contentsOf: rawOut).count == 32 * 24 * 4 * 3)

        let ppmOut = tempDir.appending(component: "color.ppm")
        var ppmJob = TranscodeJob(inputPath: "color=c=red:s=16x16:r=10:d=0.1", outputPath: ppmOut.path(percentEncoded: false))
        ppmJob.inputFormat = "lavfi"
        ppmJob.videoFilterGraph = "negate,pad=24:20:4:2"
        ppmJob.overwriteExisting = true
        try await TranscodePipeline.run(job: ppmJob)
        let ppmProbe = try await MediaProbe.inspect(path: ppmOut.path(percentEncoded: false))
        #expect(ppmProbe.streams?.first?.width == 24)
        #expect(ppmProbe.streams?.first?.height == 20)

        let gifOut = tempDir.appending(component: "rgbtest.gif")
        var gifJob = TranscodeJob(inputPath: "rgbtestsrc=s=32x24:r=10:d=0.3", outputPath: gifOut.path(percentEncoded: false))
        gifJob.inputFormat = "lavfi"
        gifJob.overwriteExisting = true
        try await TranscodePipeline.run(job: gifJob)
        let gifData = try Data(contentsOf: gifOut)
        #expect(gifData.starts(with: Data("GIF8".utf8)))
        let decodedFrames = try ImageFormatPipeline.decodeImageFramesBGRA(url: gifOut)
        #expect(decodedFrames.count == 3)
    }

    @Test("lavfi audio sources generate s16le, WAV, and M4A", arguments: [
        "sine=f=440:r=48000:c=2:d=0.2",
        "anullsrc=r=44100:cl=stereo:d=0.1",
        "anoisesrc=a=0.1:r=22050:c=1:d=0.1",
    ])
    func lavfiAudioGeneration(spec: String) async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavOut = tempDir.appending(component: "lavfi.wav")
        var job = TranscodeJob(inputPath: spec, outputPath: wavOut.path(percentEncoded: false))
        job.inputFormat = "lavfi"
        job.audioFilterGraph = "highpass=f=100,lowpass=f=8000,afade=t=in:st=0:d=0.05"
        job.overwriteExisting = true
        try await TranscodePipeline.run(job: job)
        let probe = try await MediaProbe.inspect(path: wavOut.path(percentEncoded: false))
        #expect(probe.streams?.first?.codec_type == "audio")
    }

    @Test("Extended VideoFilterGraph filters execute cleanly and export PPM/PGM/PAM/BMP")
    func extendedVideoFiltersAndExport() throws {
        let chain = try VideoFilter.parseChain("pad=32:24:4:4:blue,drawbox=x=2:y=2:w=8:h=8:color=red,rotate=90,hue=s=1.2,unsharp=5:5:0.8,negate,fade=t=in:st=0:d=1,yadif,setpts=PTS-STARTPTS")
        let processor = VideoFilterProcessor(filters: chain)
        let pb = try TranscodePipeline.makeMutablePixelBuffer(width: 16, height: 12)
        let (outWidth, outHeight, encodedList) = try pb.withUnsafeBuffer { raw in
            let out = processor.processBGRA(raw, timeSeconds: 0.5)
            let bytes = try ["ppm", "pgm", "pam", "bmp"].map { ext in
                try processor.encodeImage(from: out, formatExtension: ext)
            }
            return (out.width, out.height, bytes)
        }
        #expect(outWidth == 32)
        #expect(outHeight == 24)
        for encoded in encodedList {
            #expect(!encoded.isEmpty)
        }
    }

    @Test("AudioDSP filters process highpass, lowpass, bandpass, equalizer, atempo, loudnorm, and silencedetect")
    func audioDSPFilters() throws {
        let filters = try AudioFilter.parseChain("highpass=f=120,lowpass=f=4000,bandpass=f=1000:q=1.2,equalizer=f=500:g=3,afade=t=in:st=0:d=0.05,atempo=1.5,loudnorm=I=-16,silencedetect=n=-30dB:d=0.1")
        let dsp = AudioDSPProcessor(filters: filters, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0, count: 48_000 / 2 * 2) // 0.5s stereo
        for f in 0..<(samples.count / 2) {
            let v = sinf(2.0 * .pi * 440.0 * Float(f) / 48_000.0) * 0.25
            samples[f * 2] = v
            samples[f * 2 + 1] = v
        }
        dsp.process(&samples)
        #expect(!samples.isEmpty)
        #expect(samples.count < 48_000) // atempo=1.5 shortened buffer
    }

    @Test("FilterComplex supports overlay, hstack, vstack, concat, and amix")
    func filterComplexOperations() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hstackOut = tempDir.appending(component: "hstack.png")
        var hstackJob = TranscodeJob(inputPath: "color=c=red:s=20x10:r=5:d=0.2", outputPath: hstackOut.path(percentEncoded: false))
        hstackJob.inputs = [
            InputSpec(path: "color=c=red:s=20x10:r=5:d=0.2", format: "lavfi"),
            InputSpec(path: "color=c=blue:s=20x10:r=5:d=0.2", format: "lavfi"),
        ]
        hstackJob.filterComplex = "[0:v][1:v]hstack=inputs=2"
        hstackJob.overwriteExisting = true
        try await TranscodePipeline.run(job: hstackJob)
        let hProbe = try await MediaProbe.inspect(path: hstackOut.path(percentEncoded: false))
        #expect(hProbe.streams?.first?.width == 40)
        #expect(hProbe.streams?.first?.height == 10)

        let vstackOut = tempDir.appending(component: "vstack.png")
        var vstackJob = hstackJob
        vstackJob.outputPath = vstackOut.path(percentEncoded: false)
        vstackJob.filterComplex = "vstack=inputs=2"
        try await TranscodePipeline.run(job: vstackJob)
        let vProbe = try await MediaProbe.inspect(path: vstackOut.path(percentEncoded: false))
        #expect(vProbe.streams?.first?.width == 20)
        #expect(vProbe.streams?.first?.height == 20)

        let overlayOut = tempDir.appending(component: "overlay.gif")
        var overlayJob = hstackJob
        overlayJob.outputPath = overlayOut.path(percentEncoded: false)
        overlayJob.filterComplex = "[0:v][1:v]overlay=2:2"
        try await TranscodePipeline.run(job: overlayJob)
        #expect(try ImageFormatPipeline.decodeImageFramesBGRA(url: overlayOut).count == 1)

        let concatOut = tempDir.appending(component: "concat.gif")
        var concatJob = hstackJob
        concatJob.outputPath = concatOut.path(percentEncoded: false)
        concatJob.filterComplex = "concat=n=2:v=1:a=0"
        try await TranscodePipeline.run(job: concatJob)
        #expect(try ImageFormatPipeline.decodeImageFramesBGRA(url: concatOut).count == 2)

        let amixOut = tempDir.appending(component: "amix.wav")
        var amixJob = TranscodeJob(inputPath: "sine=f=440:r=44100:c=1:d=0.2", outputPath: amixOut.path(percentEncoded: false))
        amixJob.inputs = [
            InputSpec(path: "sine=f=440:r=44100:c=1:d=0.2", format: "lavfi"),
            InputSpec(path: "sine=f=660:r=44100:c=1:d=0.2", format: "lavfi"),
        ]
        amixJob.filterComplex = "[0:a][1:a]amix=inputs=2"
        amixJob.overwriteExisting = true
        try await TranscodePipeline.run(job: amixJob)
        let amixProbe = try await MediaProbe.inspect(path: amixOut.path(percentEncoded: false))
        #expect(amixProbe.streams?.first?.codec_type == "audio")
    }
}

@Suite("Image Formats, Subtitles, Containers, and Pipe Spooling")
struct ContainerAndSubtitleTests {
    @Test("Image2 sequences encode animated GIF and Netpbm formats probe accurately")
    func imageSequenceAndNetpbm() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        for idx in 1...3 {
            let png = tempDir.appending(component: String(format: "frame_%03d.png", idx))
            var job = TranscodeJob(inputPath: "color=c=\(idx == 2 ? "green" : "red"):s=16x16:r=10:d=0.1", outputPath: png.path(percentEncoded: false))
            job.inputFormat = "lavfi"
            job.overwriteExisting = true
            try await TranscodePipeline.run(job: job)
        }

        let gifURL = tempDir.appending(component: "seq.gif")
        var seqJob = TranscodeJob(
            inputPath: tempDir.appending(component: "frame_%03d.png").path(percentEncoded: false),
            outputPath: gifURL.path(percentEncoded: false)
        )
        seqJob.inputFormat = "image2"
        seqJob.outputFrameRate = 10
        seqJob.overwriteExisting = true
        try await TranscodePipeline.run(job: seqJob)
        #expect(try ImageFormatPipeline.decodeImageFramesBGRA(url: gifURL).count == 3)
    }

    @Test("Subtitle pipeline parses, converts, and probes SRT, WebVTT, and ASS")
    func subtitleConversionAndProbe() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srtURL = tempDir.appending(component: "captions.srt")
        let vttURL = tempDir.appending(component: "captions.vtt")
        let assURL = tempDir.appending(component: "captions.ass")
        let srtSample = """
        1
        00:00:00,500 --> 00:00:02,000
        Hello SwiftFFmpeg

        2
        00:00:02,500 --> 00:00:04,000
        Second line
        """
        try Data(srtSample.utf8).write(to: srtURL)

        var toVTT = TranscodeJob(inputPath: srtURL.path(percentEncoded: false), outputPath: vttURL.path(percentEncoded: false))
        toVTT.overwriteExisting = true
        try await TranscodePipeline.run(job: toVTT)

        var toASS = TranscodeJob(inputPath: vttURL.path(percentEncoded: false), outputPath: assURL.path(percentEncoded: false))
        toASS.overwriteExisting = true
        try await TranscodePipeline.run(job: toASS)

        let vttProbe = try await MediaProbe.inspect(path: vttURL.path(percentEncoded: false))
        #expect(vttProbe.streams?.first?.codec_name == "webvtt")
        let assProbe = try await MediaProbe.inspect(path: assURL.path(percentEncoded: false))
        #expect(assProbe.streams?.first?.codec_name == "ass")
        let parsed = try SubtitleDocument.parse(url: assURL)
        #expect(parsed.count == 2)
        #expect(parsed[0].text == "Hello SwiftFFmpeg")
    }

    @Test("MatroskaContainer muxes, parses, probes, and validates against ffprobe; MpegTS + HLS valid")
    func matroskaMpegTSAndHLS() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Pure EBML unit test
        let mkvUnitURL = tempDir.appending(component: "unit.mkv")
        let unitData = MatroskaContainer.encodeMatroska(
            docType: "matroska",
            durationMillis: 1000,
            tracks: [
                MatroskaContainer.TrackInfo(
                    trackNumber: 1, trackType: 2, codecID: "A_PCM/INT/LIT",
                    codecPrivate: Data(), width: nil, height: nil, sampleRate: 48_000, channels: 2
                ),
            ],
            packets: [
                MatroskaContainer.Packet(trackNumber: 1, ptsMillis: 0, isKeyframe: true, payload: Data([1, 2, 3, 4])),
                MatroskaContainer.Packet(trackNumber: 1, ptsMillis: 20, isKeyframe: true, payload: Data([5, 6, 7, 8])),
            ]
        )
        try unitData.write(to: mkvUnitURL)
        let parsed = try MatroskaContainer.parse(url: mkvUnitURL, includePackets: true)
        #expect(parsed.docType == "matroska")
        #expect(parsed.tracks.count == 1)
        #expect(parsed.packets.count == 2)
        let mkvUnitProbe = try MatroskaContainer.probe(url: mkvUnitURL, displayPath: mkvUnitURL.path(percentEncoded: false))
        #expect(mkvUnitProbe.format?.format_name == "matroska,webm")

        guard let ffmpeg = TestFixtures.findFFmpeg() else { return }
        let mp4URL = tempDir.appending(component: "av.mp4")
        try TestFixtures.runProcess(ffmpeg, args: [
            "-y", "-v", "error",
            "-f", "lavfi", "-i", "testsrc=size=128x96:rate=25:duration=1",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
            mp4URL.path(percentEncoded: false),
        ])

        // MP4 -> MKV -> MP4 passthrough
        let mkvURL = tempDir.appending(component: "muxed.mkv")
        var toMKV = TranscodeJob(inputPath: mp4URL.path(percentEncoded: false), outputPath: mkvURL.path(percentEncoded: false))
        toMKV.overwriteExisting = true
        try await TranscodePipeline.run(job: toMKV)
        let mkvProbe = try await MediaProbe.inspect(path: mkvURL.path(percentEncoded: false))
        #expect(mkvProbe.streams?.count == 2)
        if let ffprobe = TestFixtures.findFFprobe() {
            try TestFixtures.runProcess(ffprobe, args: ["-v", "error", "-show_streams", mkvURL.path(percentEncoded: false)])
        }

        let backMP4 = tempDir.appending(component: "back.mp4")
        var toMP4 = TranscodeJob(inputPath: mkvURL.path(percentEncoded: false), outputPath: backMP4.path(percentEncoded: false))
        toMP4.overwriteExisting = true
        try await TranscodePipeline.run(job: toMP4)
        let backProbe = try await MediaProbe.inspect(path: backMP4.path(percentEncoded: false))
        #expect(backProbe.streams?.contains(where: { $0.codec_name == "h264" }) == true)
        #expect(backProbe.streams?.contains(where: { $0.codec_name == "aac" }) == true)

        // MP4 -> MPEG-TS + HLS
        let tsURL = tempDir.appending(component: "muxed.ts")
        var toTS = TranscodeJob(inputPath: mp4URL.path(percentEncoded: false), outputPath: tsURL.path(percentEncoded: false))
        toTS.overwriteExisting = true
        try await TranscodePipeline.run(job: toTS)
        let tsProbe = try await MediaProbe.inspect(path: tsURL.path(percentEncoded: false))
        #expect(tsProbe.format?.format_name == "mpegts")
        #expect(tsProbe.streams?.count == 2)
        if let ffprobe = TestFixtures.findFFprobe() {
            try TestFixtures.runProcess(ffprobe, args: ["-v", "error", "-show_streams", tsURL.path(percentEncoded: false)])
        }

        let m3u8URL = tempDir.appending(component: "stream.m3u8")
        var hlsJob = TranscodeJob(inputPath: mp4URL.path(percentEncoded: false), outputPath: m3u8URL.path(percentEncoded: false))
        hlsJob.hlsSegmentSeconds = 0.5
        hlsJob.overwriteExisting = true
        try await TranscodePipeline.run(job: hlsJob)
        let m3u8Text = try String(contentsOf: m3u8URL, encoding: .utf8)
        #expect(m3u8Text.contains("#EXTM3U"))
        #expect(m3u8Text.contains("stream0.ts"))
        #expect(m3u8Text.contains("#EXT-X-ENDLIST"))
        #expect(FileManager.default.fileExists(atPath: tempDir.appending(component: "stream0.ts").path(percentEncoded: false)))
    }

    @Test("PipeInputSpooler detects container format from magic bytes")
    func pipeSpoolingDetection() throws {
        let pipe = try FileDescriptor.pipe()
        let wavHeader = Data([0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, 0x57, 0x41, 0x56, 0x45])
        try pipe.writeEnd.writeAll(wavHeader)
        try pipe.writeEnd.close()

        let spooled = try PipeInputSpooler.spoolStandardInput(formatHint: nil, inputFD: pipe.readEnd)
        try pipe.readEnd.close()
        defer { spooled.cleanup() }

        #expect(spooled.url.pathExtension == "wav")
        #expect(try Data(contentsOf: spooled.url) == wavHeader)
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

    static func findFFprobe() -> String? {
        for candidate in ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func runProcess(_ executable: String, args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(filePath: executable)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let outText = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw FFmpegError.mediaFailure("Reference tool failed (\(proc.terminationStatus)) running \(executable) \(args.joined(separator: " ")): stderr=\(errText) stdout=\(outText)")
        }
    }
}
