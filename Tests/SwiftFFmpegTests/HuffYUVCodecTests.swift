import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("Pure-Swift HuffYUV (HFYU) Lossless Video Codec & FFmpeg 9.1 Bit-Exact Parity")
struct HuffYUVCodecTests {

    @Test("Bidirectional bit-exact HuffYUV BGR24 and BGRA encode/decode parity with FFmpeg 9.1 (Left & Gradient)")
    func bidirectionalFFmpegHuffYUV() throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg(), "Reference ffmpeg not found")
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 32
        let h = 24
        let frameCount = 3

        // Generate deterministic colorful multi-frame BGRA content with varying alpha
        var framesBGRA: [[UInt8]] = []
        var rawBGR24 = Data()
        var rawBGRA = Data()
        for f in 0..<frameCount {
            var bgra = [UInt8](repeating: 0, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let b = UInt8((x * 7 + y * 3 + f * 31) & 0xFF)
                    let g = UInt8((x * 5 + y * 11 + f * 17) & 0xFF)
                    let r = UInt8((x * 13 + y * 2 + f * 43) & 0xFF)
                    let a = UInt8(128 + ((x + y + f * 10) & 0x7F))
                    let off = (y * w + x) * 4
                    bgra[off] = b
                    bgra[off + 1] = g
                    bgra[off + 2] = r
                    bgra[off + 3] = a
                    rawBGR24.append(contentsOf: [b, g, r])
                    rawBGRA.append(contentsOf: [b, g, r, a])
                }
            }
            framesBGRA.append(bgra)
        }

        // 1. BGR24 bidirectional with FFmpeg (left & gradient predictions)
        let bgrInURL = dir.appending(component: "in.bgr24")
        try rawBGR24.write(to: bgrInURL)

        for pred in ["left", "plane"] {
            let ffAVI = dir.appending(component: "ff_\(pred).avi")
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-hide_banner", "-loglevel", "error", "-y",
                    "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", "\(w)x\(h)", "-r", "10",
                    "-i", bgrInURL.path(percentEncoded: false),
                    "-c:v", "huffyuv", "-pred", pred,
                    ffAVI.path(percentEncoded: false),
                ]
            )
            let decoded = try HuffYUVCodec.decodeAVI(try Data(contentsOf: ffAVI))
            #expect(decoded.width == w && decoded.height == h)
            #expect(decoded.framesBGRA.count == frameCount)
            for f in 0..<frameCount {
                var mismatch = 0
                for px in 0..<(w * h) {
                    let off = px * 4
                    if decoded.framesBGRA[f][off + 0] != framesBGRA[f][off + 0]
                        || decoded.framesBGRA[f][off + 1] != framesBGRA[f][off + 1]
                        || decoded.framesBGRA[f][off + 2] != framesBGRA[f][off + 2]
                    {
                        mismatch += 1
                    }
                }
                #expect(mismatch == 0, "BGR24 mismatch on pred=\(pred) frame \(f)")
            }
        }

        // Direction 2 (BGR24): Swift encodes AVI -> FFmpeg decodes bit-exact
        let swAVI24 = dir.appending(component: "swift_24.avi")
        let swData24 = try HuffYUVCodec.encodeAVI(
            width: w, height: h, fps: 10, bpp: 24, framesBGRA: framesBGRA)
        try swData24.write(to: swAVI24)
        let ffDec24 = dir.appending(component: "ff_dec_24.bgr24")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-i", swAVI24.path(percentEncoded: false),
                "-f", "rawvideo", "-pix_fmt", "bgr24",
                ffDec24.path(percentEncoded: false),
            ]
        )
        #expect(try Data(contentsOf: ffDec24) == rawBGR24)

        // 2. BGRA32 (alpha-preserving) bidirectional with FFmpeg
        let bgraInURL = dir.appending(component: "in.bgra")
        try rawBGRA.write(to: bgraInURL)
        let ffAVI32 = dir.appending(component: "ff_32.avi")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(w)x\(h)", "-r", "10",
                "-i", bgraInURL.path(percentEncoded: false),
                "-c:v", "huffyuv", "-pred", "left",
                ffAVI32.path(percentEncoded: false),
            ]
        )
        let dec32 = try HuffYUVCodec.decodeAVI(try Data(contentsOf: ffAVI32))
        #expect(dec32.framesBGRA.count == frameCount)
        for f in 0..<frameCount {
            #expect(dec32.framesBGRA[f] == framesBGRA[f])
        }

        let swAVI32 = dir.appending(component: "swift_32.avi")
        let swData32 = try HuffYUVCodec.encodeAVI(
            width: w, height: h, fps: 10, bpp: 32, framesBGRA: framesBGRA)
        try swData32.write(to: swAVI32)
        let ffDec32 = dir.appending(component: "ff_dec_32.bgra")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-i", swAVI32.path(percentEncoded: false),
                "-f", "rawvideo", "-pix_fmt", "bgra",
                ffDec32.path(percentEncoded: false),
            ]
        )
        #expect(try Data(contentsOf: ffDec32) == rawBGRA)
    }
}
