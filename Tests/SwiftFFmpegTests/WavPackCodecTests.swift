import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("Pure-Swift WavPack 4 Codec & FFmpeg 9.1 Bit-Exact Parity")
struct WavPackCodecTests {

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
        "Bidirectional bit-exact WavPack encode/decode parity with FFmpeg 9.1 across bit depths, channels, and multi-block streams",
        arguments: [
            PCMTestCase(
                label: "u8 mono @ 8kHz", ffmpegFormat: "u8", sampleRate: 8_000, channels: 1,
                bitsPerSample: 8, frameCount: 4_096),
            PCMTestCase(
                label: "s16le mono @ 44.1kHz", ffmpegFormat: "s16le", sampleRate: 44_100, channels: 1,
                bitsPerSample: 16, frameCount: 4_096),
            PCMTestCase(
                label: "s16le stereo @ 44.1kHz", ffmpegFormat: "s16le", sampleRate: 44_100, channels: 2,
                bitsPerSample: 16, frameCount: 8_192),
            PCMTestCase(
                label: "s16le stereo custom 37500Hz", ffmpegFormat: "s16le", sampleRate: 37_500, channels: 2,
                bitsPerSample: 16, frameCount: 2_048),
            PCMTestCase(
                label: "s16le 6ch surround @ 48kHz", ffmpegFormat: "s16le", sampleRate: 48_000, channels: 6,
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
        let ffWVURL = dir.appending(component: "ffmpeg.wv")
        let swiftWVURL = dir.appending(component: "swift.wv")
        let ffDecodedRawURL = dir.appending(component: "ffmpeg_decoded.raw")
        try rawPCM.write(to: rawURL)

        // Direction 1: FFmpeg encodes -> Swift decodes bit-exact
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-f", tc.ffmpegFormat, "-ar", "\(tc.sampleRate)", "-ac", "\(tc.channels)",
                "-i", rawURL.path(percentEncoded: false),
                "-c:a", "wavpack",
                ffWVURL.path(percentEncoded: false),
            ]
        )
        let ffWVData = try Data(contentsOf: ffWVURL)
        let swiftDecoded = try WavPackCodec.decode(ffWVData)
        #expect(swiftDecoded.info.sampleRate == tc.sampleRate)
        #expect(swiftDecoded.info.channels == tc.channels)
        #expect(swiftDecoded.info.totalSamples == tc.frameCount)
        #expect(swiftDecoded.toRawPCMBytes() == rawPCM)

        // Direction 2: Swift encodes -> FFmpeg decodes bit-exact AND Swift decodes bit-exact
        let swiftWVData = try WavPackCodec.encode(
            samples: samples, sampleRate: tc.sampleRate, channels: tc.channels,
            bitsPerSample: tc.bitsPerSample, blockFrames: 2_048)
        try swiftWVData.write(to: swiftWVURL)

        let swiftRoundTrip = try WavPackCodec.decode(swiftWVData)
        #expect(swiftRoundTrip.toRawPCMBytes() == rawPCM)

        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-i", swiftWVURL.path(percentEncoded: false),
                "-f", tc.ffmpegFormat,
                ffDecodedRawURL.path(percentEncoded: false),
            ]
        )
        let ffDecodedPCM = try Data(contentsOf: ffDecodedRawURL)
        #expect(ffDecodedPCM == rawPCM)
    }

    @Test("Adversarial WavPack silence, impulses, extremes, and white noise match FFmpeg 9.1 bit-exact")
    func adversarialSignals() throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg(), "Reference ffmpeg not found")
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var rng: UInt64 = 0x1234_5678_9ABC_DEF0
        func nextRand() -> Int32 {
            rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: rng >> 32)))
        }

        // Mix silence runs (tests zero-run coding), extremes, and white noise
        var samples: [Int32] = []
        samples.append(contentsOf: [Int32](repeating: 0, count: 1024))
        samples.append(contentsOf: [32767, -32768, 32767, -32768, 0, 0, 1, -1])
        for _ in 0..<2040 { samples.append(nextRand()) }
        samples.append(contentsOf: [Int32](repeating: 0, count: 512))

        let rawPCM = Self.packRawPCM(samples, bitsPerSample: 16)
        let rawURL = dir.appending(component: "adv.s16le")
        let ffWV = dir.appending(component: "adv_ff.wv")
        let swWV = dir.appending(component: "adv_sw.wv")
        let ffOut = dir.appending(component: "adv_out.s16le")
        try rawPCM.write(to: rawURL)

        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-f", "s16le", "-ar", "44100", "-ac", "2", "-i", rawURL.path(percentEncoded: false),
                "-c:a", "wavpack", ffWV.path(percentEncoded: false),
            ]
        )
        let dec1 = try WavPackCodec.decode(try Data(contentsOf: ffWV))
        #expect(dec1.toRawPCMBytes() == rawPCM)

        let swData = try WavPackCodec.encode(samples: samples, sampleRate: 44_100, channels: 2, bitsPerSample: 16)
        try swData.write(to: swWV)
        #expect(try WavPackCodec.decode(swData).toRawPCMBytes() == rawPCM)

        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-i", swWV.path(percentEncoded: false),
                "-f", "s16le", ffOut.path(percentEncoded: false),
            ]
        )
        #expect(try Data(contentsOf: ffOut) == rawPCM)
    }
}
