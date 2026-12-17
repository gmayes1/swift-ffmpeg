import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("Pure-Swift ITU-T G.722 Wideband ADPCM Codec & FFmpeg 9.1 Interoperability")
struct G722CodecTests {

    private static func computeSNR(reference: [Int16], test: [Int16], maxLag: Int = 64) -> Double {
        var bestSNR = -Double.infinity
        for lag in 0...maxLag {
            let count = min(reference.count - lag, test.count - lag)
            guard count > 100 else { continue }
            // Check both lag directions (QMF filterbank introduces ~22-sample group delay)
            for (refStart, testStart) in [(0, lag), (lag, 0)] {
                var sig = 0.0
                var err = 0.0
                let start = 64
                let end = min(reference.count - refStart, test.count - testStart)
                guard end > start + 64 else { continue }
                for i in start..<end {
                    let r = Double(reference[refStart + i])
                    let t = Double(test[testStart + i])
                    sig += r * r
                    let d = r - t
                    err += d * d
                }
                if sig > 1.0 {
                    let snr = 10.0 * log10(sig / max(1.0, err))
                    if snr > bestSNR { bestSNR = snr }
                }
            }
        }
        return bestSNR
    }

    @Test("Pure-Swift G.722 round-trip and bidirectional FFmpeg 9.1 interoperability achieve wideband speech SNR")
    func bidirectionalFFmpegG722() throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg(), "Reference ffmpeg not found")
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 16 kHz multi-tone wideband signal (440 Hz + 2200 Hz + 5500 Hz, exercising both lower & upper QMF sub-bands)
        let n = 4_000
        let input: [Int16] = (0..<n).map { i in
            let t = Double(i) / 16_000.0
            let v =
                sin(2.0 * .pi * 440.0 * t) * 10_000.0
                + sin(2.0 * .pi * 2_200.0 * t) * 5_000.0
                + sin(2.0 * .pi * 5_500.0 * t) * 2_500.0
            return Int16(clamping: Int(v.rounded()))
        }

        // 1. Pure-Swift encode -> decode round-trip
        let swiftG722 = G722Codec.encode(input)
        #expect(swiftG722.count == n / 2)
        let swiftDec = G722Codec.decode(swiftG722)
        #expect(swiftDec.count == n)
        let selfSNR = Self.computeSNR(reference: input, test: swiftDec)
        #expect(selfSNR > 20.0, "Pure-Swift G.722 round-trip SNR too low: \(selfSNR) dB")

        // 2. Pack raw PCM for FFmpeg
        var rawPCM = Data(capacity: n * 2)
        for s in input {
            let u = UInt16(bitPattern: s)
            rawPCM.append(UInt8(u & 0xFF))
            rawPCM.append(UInt8((u >> 8) & 0xFF))
        }
        let rawURL = dir.appending(component: "in.s16le")
        let ffG722URL = dir.appending(component: "ffmpeg.g722")
        let swG722URL = dir.appending(component: "swift.g722")
        let ffDecURL = dir.appending(component: "ff_dec.s16le")
        try rawPCM.write(to: rawURL)
        try swiftG722.write(to: swG722URL)

        // Direction A: FFmpeg encodes G.722 -> Swift decodes
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-f", "s16le", "-ar", "16000", "-ac", "1", "-i", rawURL.path(percentEncoded: false),
                "-c:a", "g722", "-f", "g722", ffG722URL.path(percentEncoded: false),
            ]
        )
        let ffEncoded = try Data(contentsOf: ffG722URL)
        let swiftFromFF = G722Codec.decode(ffEncoded)
        let ffToSwiftSNR = Self.computeSNR(reference: input, test: swiftFromFF)
        #expect(ffToSwiftSNR > 20.0, "FFmpeg->Swift G.722 SNR too low: \(ffToSwiftSNR) dB")

        // Direction B: Swift encodes G.722 -> FFmpeg decodes
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-f", "g722", "-i", swG722URL.path(percentEncoded: false),
                "-f", "s16le", ffDecURL.path(percentEncoded: false),
            ]
        )
        let ffDecBytes = try Data(contentsOf: ffDecURL)
        let ffDecSamples: [Int16] = stride(from: 0, to: ffDecBytes.count - 1, by: 2).map { i in
            Int16(bitPattern: UInt16(ffDecBytes[i]) | (UInt16(ffDecBytes[i + 1]) << 8))
        }
        let swiftToFFSNR = Self.computeSNR(reference: input, test: ffDecSamples)
        #expect(swiftToFFSNR > 20.0, "Swift->FFmpeg G.722 SNR too low: \(swiftToFFSNR) dB")

        // Verify probe
        let probe = try G722Codec.probe(url: swG722URL)
        #expect(probe.format?.format_name == "g722")
        #expect(probe.streams?.first?.codec_name == "adpcm_g722")
        #expect(probe.streams?.first?.sample_rate == "16000")
    }
}
