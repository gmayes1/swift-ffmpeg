import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("Pure-Swift TTA1 (True Audio) Codec & FFmpeg 9.1 Bit-Exact Parity")
struct TTACodecTests {

    private struct PCMTestCase: Sendable, CustomTestStringConvertible {
        let label: String
        let ffmpegFormat: String
        let sampleRate: Int
        let channels: Int
        let bitsPerSample: Int
        let frameCount: Int

        var testDescription: String { label }
    }

    private static func deterministicSamples(
        frameCount: Int, channels: Int, sampleRate: Int, bitsPerSample: Int
    ) -> [Int32] {
        var samples = [Int32](repeating: 0, count: frameCount * channels)
        let peak: Double =
            switch bitsPerSample {
            case 8: 120.0
            case 16: 30_000.0
            case 24: 7_500_000.0
            default: 30_000.0
            }
        for i in 0..<frameCount {
            for c in 0..<channels {
                let freq = 220.0 + Double(c) * 137.5
                let wave =
                    sin(2.0 * .pi * freq * Double(i) / Double(sampleRate)) * 0.75
                    + cos(Double(i) * 0.19 * Double(c + 1)) * 0.25
                samples[i * channels + c] = Int32((wave * peak).rounded())
            }
        }
        return samples
    }

    private static func packRawPCM(_ samples: [Int32], bitsPerSample: Int) -> Data {
        switch bitsPerSample {
        case 8:
            var out = [UInt8](repeating: 0, count: samples.count)
            for i in 0..<samples.count {
                out[i] = UInt8(clamping: samples[i] + 128)
            }
            return Data(out)
        case 16:
            var out = [UInt8](repeating: 0, count: samples.count * 2)
            for i in 0..<samples.count {
                let u = UInt16(bitPattern: Int16(clamping: samples[i]))
                out[i * 2] = UInt8(u & 0xFF)
                out[i * 2 + 1] = UInt8((u >> 8) & 0xFF)
            }
            return Data(out)
        case 24:
            var out = [UInt8](repeating: 0, count: samples.count * 3)
            for i in 0..<samples.count {
                let u = UInt32(bitPattern: max(-8_388_608, min(8_388_607, samples[i])))
                out[i * 3] = UInt8(u & 0xFF)
                out[i * 3 + 1] = UInt8((u >> 8) & 0xFF)
                out[i * 3 + 2] = UInt8((u >> 16) & 0xFF)
            }
            return Data(out)
        default:
            return Data()
        }
    }

    @Test(
        "Bidirectional bit-exact TTA1 encode/decode parity with FFmpeg 9.1 across bit depths, channels, and multi-frame streams",
        arguments: [
            PCMTestCase(
                label: "u8 mono multi-frame @ 8kHz", ffmpegFormat: "u8", sampleRate: 8_000, channels: 1,
                bitsPerSample: 8, frameCount: 9_000),
            PCMTestCase(
                label: "u8 stereo @ 22.05kHz", ffmpegFormat: "u8", sampleRate: 22_050, channels: 2,
                bitsPerSample: 8, frameCount: 4_096),
            PCMTestCase(
                label: "s16le mono @ 44.1kHz", ffmpegFormat: "s16le", sampleRate: 44_100, channels: 1,
                bitsPerSample: 16, frameCount: 4_096),
            PCMTestCase(
                label: "s16le stereo 3-frame @ 8kHz", ffmpegFormat: "s16le", sampleRate: 8_000, channels: 2,
                bitsPerSample: 16, frameCount: 17_000),
            PCMTestCase(
                label: "s16le exact frame boundary @ 8kHz", ffmpegFormat: "s16le", sampleRate: 8_000,
                channels: 2, bitsPerSample: 16, frameCount: 8_359),
            PCMTestCase(
                label: "s16le 6ch surround @ 44.1kHz", ffmpegFormat: "s16le", sampleRate: 44_100, channels: 6,
                bitsPerSample: 16, frameCount: 2_048),
            PCMTestCase(
                label: "s24le mono @ 48kHz", ffmpegFormat: "s24le", sampleRate: 48_000, channels: 1,
                bitsPerSample: 24, frameCount: 3_000),
            PCMTestCase(
                label: "s24le stereo @ 48kHz", ffmpegFormat: "s24le", sampleRate: 48_000, channels: 2,
                bitsPerSample: 24, frameCount: 3_000),
        ]
    )
    private func bidirectionalBitExactWithFFmpeg(_ tc: PCMTestCase) throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg(), "Reference ffmpeg not found")
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let samples = Self.deterministicSamples(
            frameCount: tc.frameCount, channels: tc.channels, sampleRate: tc.sampleRate,
            bitsPerSample: tc.bitsPerSample)
        let rawPCM = Self.packRawPCM(samples, bitsPerSample: tc.bitsPerSample)

        let rawURL = dir.appending(component: "input.raw")
        let ffTTAURL = dir.appending(component: "ffmpeg.tta")
        let swiftTTAURL = dir.appending(component: "swift.tta")
        let ffDecodedRawURL = dir.appending(component: "ffmpeg_decoded.raw")
        try rawPCM.write(to: rawURL)

        // Direction 1: FFmpeg encodes -> Swift decodes bit-exact
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-f", tc.ffmpegFormat, "-ar", "\(tc.sampleRate)", "-ac", "\(tc.channels)",
                "-i", rawURL.path(percentEncoded: false),
                "-c:a", "tta", ffTTAURL.path(percentEncoded: false),
            ])
        let ffTTABytes = try Data(contentsOf: ffTTAURL)
        let decodedFromFFmpeg = try TTACodec.decode(ffTTABytes)
        #expect(decodedFromFFmpeg.header.sampleRate == tc.sampleRate)
        #expect(decodedFromFFmpeg.header.channels == tc.channels)
        #expect(decodedFromFFmpeg.header.bitsPerSample == tc.bitsPerSample)
        #expect(decodedFromFFmpeg.header.dataLength == tc.frameCount)
        #expect(decodedFromFFmpeg.samples == samples)
        #expect(decodedFromFFmpeg.toRawPCMBytes() == rawPCM)

        // Direction 2: Swift encodes -> FFmpeg decodes bit-exact
        let swiftTTABytes = try TTACodec.encode(
            samples: samples, sampleRate: tc.sampleRate, channels: tc.channels,
            bitsPerSample: tc.bitsPerSample)
        // Verify genuine lossless compression (not uncompressed passthrough)
        #expect(swiftTTABytes.count < rawPCM.count)
        try swiftTTABytes.write(to: swiftTTAURL)

        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-i", swiftTTAURL.path(percentEncoded: false),
                "-f", tc.ffmpegFormat, ffDecodedRawURL.path(percentEncoded: false),
            ])
        let decodedByFFmpeg = try Data(contentsOf: ffDecodedRawURL)
        #expect(decodedByFFmpeg == rawPCM)
    }

    @Test(
        "Adversarial 24-bit white noise, 16-bit extremes, silence, and 1-sample files match FFmpeg 9.1 bit-exact"
    )
    func adversarialAndBoundarySignals() throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg(), "Reference ffmpeg not found")
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Deterministic PRNG for full-scale 24-bit white noise (tests 32-bit wrapping SIMD8 filter sum)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func nextInt32(min lo: Int32, max hi: Int32) -> Int32 {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let r = state &* 0x2545_F491_4F6C_DD1D
            let span = UInt64(Int64(hi) - Int64(lo) + 1)
            return Int32(Int64(lo) + Int64(r % span))
        }

        let noise24: [Int32] = (0..<4_000).map { _ in nextInt32(min: -8_388_608, max: 8_388_607) }
        let noise24Raw = Self.packRawPCM(noise24, bitsPerSample: 24)
        let n24In = dir.appending(component: "noise24.raw")
        let n24FF = dir.appending(component: "noise24_ff.tta")
        let n24Sw = dir.appending(component: "noise24_sw.tta")
        let n24Out = dir.appending(component: "noise24_out.raw")
        try noise24Raw.write(to: n24In)

        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-f", "s24le", "-ar", "48000", "-ac", "2",
                "-i", n24In.path(percentEncoded: false),
                "-c:a", "tta", n24FF.path(percentEncoded: false),
            ])
        let decNoise24 = try TTACodec.decode(try Data(contentsOf: n24FF))
        #expect(decNoise24.samples == noise24)

        let encNoise24 = try TTACodec.encode(
            samples: noise24, sampleRate: 48_000, channels: 2, bitsPerSample: 24)
        try encNoise24.write(to: n24Sw)
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-i", n24Sw.path(percentEncoded: false),
                "-f", "s24le", n24Out.path(percentEncoded: false),
            ])
        #expect(try Data(contentsOf: n24Out) == noise24Raw)

        // 16-bit full-scale extremes + silence + single-sample file
        let extremes16: [Int32] = [
            -32_768, 32_767, -32_768, 32_767, 0, 0, -1, 1, -32_768, -32_768, 32_767, 32_767,
        ]
        let encExt = try TTACodec.encode(
            samples: extremes16, sampleRate: 44_100, channels: 2, bitsPerSample: 16)
        let extURL = dir.appending(component: "ext.tta")
        let extOut = dir.appending(component: "ext.raw")
        try encExt.write(to: extURL)
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-i", extURL.path(percentEncoded: false),
                "-f", "s16le", extOut.path(percentEncoded: false),
            ])
        #expect(try Data(contentsOf: extOut) == Self.packRawPCM(extremes16, bitsPerSample: 16))

        // Pure silence and 1-sample mono
        let silence = [Int32](repeating: 0, count: 1024)
        let silEnc = try TTACodec.encode(samples: silence, sampleRate: 44_100, channels: 1, bitsPerSample: 16)
        #expect(try TTACodec.decode(silEnc).samples == silence)

        let oneSample: [Int32] = [-12_345]
        let oneEnc = try TTACodec.encode(samples: oneSample, sampleRate: 44_100, channels: 1, bitsPerSample: 16)
        #expect(try TTACodec.decode(oneEnc).samples == oneSample)
    }

    @Test("TTA1 skips leading ID3v2 tags and rejects header, seek-table, and frame CRC-32 corruption")
    func id3v2AndCRCCorruptionChecks() throws {
        let samples: [Int32] = (0..<512).map { Int32(sin(Double($0) * 0.1) * 20_000.0) }
        let tta = try TTACodec.encode(samples: samples, sampleRate: 44_100, channels: 1, bitsPerSample: 16)

        // Prepend a synthetic 20-byte ID3v2.3 tag (10-byte header + 10-byte payload)
        var withID3 = Data("ID3".utf8)
        withID3.append(contentsOf: [0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0A])  // syncsafe size = 10
        withID3.append(Data(repeating: 0x00, count: 10))
        withID3.append(tta)
        let decodedID3 = try TTACodec.decode(withID3)
        #expect(decodedID3.samples == samples)

        // Corrupt header byte
        var badHeader = tta
        badHeader[6] ^= 0x01
        #expect(throws: FFmpegError.self) {
            _ = try TTACodec.decode(badHeader)
        }

        // Corrupt seek table byte
        var badSeek = tta
        badSeek[22] ^= 0x01
        #expect(throws: FFmpegError.self) {
            _ = try TTACodec.decode(badSeek)
        }

        // Corrupt frame payload byte (after 22-byte header + 8-byte seek table)
        var badFrame = tta
        badFrame[30] ^= 0x80
        #expect(throws: FFmpegError.self) {
            _ = try TTACodec.decode(badFrame)
        }
    }

    @Test("End-to-end TranscodePipeline, MediaProbe, ffprobe, and swift-ffmpeg CLI handle TTA1 bit-exact")
    func endToEndPipelineProbeAndCLI() async throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg(), "Reference ffmpeg not found")
        let ffprobe = try #require(TestFixtures.findFFprobe(), "Reference ffprobe not found")
        let cli = try TestFixtures.findSwiftFFmpeg()
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Create a 24-bit stereo WAV, transcode WAV -> TTA -> WAV via TranscodePipeline, verify bit-exact!
        let samples24 = Self.deterministicSamples(
            frameCount: 2_400, channels: 2, sampleRate: 48_000, bitsPerSample: 24)
        let seedTTA = try TTACodec.encode(
            samples: samples24, sampleRate: 48_000, channels: 2, bitsPerSample: 24)
        let srcWAV = dir.appending(component: "source24.wav")
        try (try TTACodec.decode(seedTTA)).toWAVData().write(to: srcWAV)

        let outTTA = dir.appending(component: "pipeline.tta")
        var encJob = TranscodeJob(
            inputPath: srcWAV.path(percentEncoded: false),
            outputPath: outTTA.path(percentEncoded: false))
        encJob.overwriteExisting = true
        try await TranscodePipeline.run(job: encJob)

        // Validate swift-ffmpeg output with reference ffprobe
        let (_, probeOut, _) = try TestFixtures.runProcessCapture(
            ffprobe,
            args: [
                "-v", "error", "-show_format", "-show_streams", "-of", "json",
                outTTA.path(percentEncoded: false),
            ])
        let probeJSON = String(decoding: probeOut, as: UTF8.self)
        #expect(probeJSON.contains("\"format_name\": \"tta\""))
        #expect(probeJSON.contains("\"codec_name\": \"tta\""))
        #expect(probeJSON.contains("\"sample_rate\": \"48000\""))
        #expect(probeJSON.contains("\"channels\": 2"))
        #expect(probeJSON.contains("\"sample_fmt\": \"s32\""))
        #expect(probeJSON.contains("\"bits_per_raw_sample\": \"24\""))

        // Validate our MediaProbe on both .tta and extensionless sniffed TTA file
        let probed = try await MediaProbe.inspect(path: outTTA.path(percentEncoded: false))
        #expect(probed.format?.format_name == "tta")
        #expect(probed.streams?.first?.codec_name == "tta")
        #expect(probed.streams?.first?.sample_rate == "48000")
        #expect(probed.streams?.first?.channels == 2)
        #expect(probed.streams?.first?.bits_per_sample == 24)
        #expect(probed.streams?.first?.sample_fmt == "s32")

        let noExtURL = dir.appending(component: "tta_without_ext")
        try FileManager.default.copyItem(at: outTTA, to: noExtURL)
        let probedNoExt = try await MediaProbe.inspect(path: noExtURL.path(percentEncoded: false))
        #expect(probedNoExt.format?.format_name == "tta")
        #expect(probedNoExt.streams?.first?.codec_name == "tta")

        // Decode TTA -> raw s24le via TranscodePipeline and compare byte-for-byte with reference ffmpeg
        let swiftS24 = dir.appending(component: "swift.s24le")
        var decJob = TranscodeJob(
            inputPath: outTTA.path(percentEncoded: false),
            outputPath: swiftS24.path(percentEncoded: false))
        decJob.outputFormat = "s24le"
        decJob.overwriteExisting = true
        try await TranscodePipeline.run(job: decJob)

        let ffS24 = dir.appending(component: "ff.s24le")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-i", outTTA.path(percentEncoded: false),
                "-f", "s24le", ffS24.path(percentEncoded: false),
            ])
        #expect(try Data(contentsOf: swiftS24) == (try Data(contentsOf: ffS24)))

        // Round-trip TTA -> WAV via TranscodePipeline matches original 24-bit WAV byte-for-byte
        let roundTripWAV = dir.appending(component: "roundtrip24.wav")
        var wavJob = TranscodeJob(
            inputPath: outTTA.path(percentEncoded: false),
            outputPath: roundTripWAV.path(percentEncoded: false))
        wavJob.overwriteExisting = true
        try await TranscodePipeline.run(job: wavJob)
        #expect(try Data(contentsOf: roundTripWAV) == (try Data(contentsOf: srcWAV)))

        // lavfi -> TTA -> filtered WAV through TranscodePipeline
        let lavfiTTA = dir.appending(component: "lavfi.tta")
        var lavfiJob = TranscodeJob(
            inputPath: "sine=f=440:r=44100:d=0.1",
            outputPath: lavfiTTA.path(percentEncoded: false))
        lavfiJob.inputFormat = "lavfi"
        lavfiJob.overwriteExisting = true
        try await TranscodePipeline.run(job: lavfiJob)
        let lavfiDecoded = try TTACodec.decode(try Data(contentsOf: lavfiTTA))
        #expect(lavfiDecoded.header.sampleRate == 44_100)
        #expect(lavfiDecoded.header.dataLength == 4_410)

        let filteredWAV = dir.appending(component: "filtered.wav")
        var filtJob = TranscodeJob(
            inputPath: lavfiTTA.path(percentEncoded: false),
            outputPath: filteredWAV.path(percentEncoded: false))
        filtJob.audioFilterGraph = "volume=0.5"
        filtJob.overwriteExisting = true
        try await TranscodePipeline.run(job: filtJob)
        #expect(FileManager.default.fileExists(atPath: filteredWAV.path(percentEncoded: false)))

        // Subprocess CLI checks: -formats, -codecs, and pipe:0 TTA -> s16le pipe:1 bit-exact with FFmpeg
        let (_, formatsOut, _) = try TestFixtures.runProcessCapture(cli, args: ["-formats"])
        #expect(String(decoding: formatsOut, as: UTF8.self).contains("DE tta "))

        let (_, codecsOut, _) = try TestFixtures.runProcessCapture(cli, args: ["-codecs"])
        #expect(String(decoding: codecsOut, as: UTF8.self).contains("DEAI.S tta "))

        let lavfiTTABytes = try Data(contentsOf: lavfiTTA)
        let (_, swiftPipePCM, _) = try TestFixtures.runProcessCapture(
            cli, args: ["-i", "pipe:0", "-f", "s16le", "pipe:1"], stdin: lavfiTTABytes)
        let (_, ffPipePCM, _) = try TestFixtures.runProcessCapture(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error",
                "-i", lavfiTTA.path(percentEncoded: false),
                "-f", "s16le", "pipe:1",
            ]
        )
        #expect(swiftPipePCM == ffPipePCM)
    }
}
