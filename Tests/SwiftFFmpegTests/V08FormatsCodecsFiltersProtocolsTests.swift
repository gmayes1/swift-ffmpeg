import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v0.8 QOI/TGA/VOC/TTML, PackBits/RoQ DPCM, Morphological Filters & Crypto Protocol")
struct V08FormatsCodecsFiltersProtocolsTests {

    @Test("V08Formats QOI lossless round-trip, TGA, VOC, and TTML")
    func v08FormatsRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v08-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // QOI lossless encode -> decode -> probe
        var pixels = [UInt8](repeating: 0, count: 4 * 4 * 4)
        for i in 0..<16 {
            pixels[i * 4 + 0] = UInt8(i * 15)
            pixels[i * 4 + 1] = UInt8(255 - i * 15)
            pixels[i * 4 + 2] = 128
            pixels[i * 4 + 3] = 255
        }
        let img = V08Formats.QOIImage(width: 4, height: 4, channels: 4, pixels: pixels)
        let qoiData = V08Formats.encodeQOI(img)
        let decoded = try V08Formats.decodeQOI(qoiData)
        #expect(decoded == img)

        let qoiURL = dir.appendingPathComponent("test.qoi")
        try qoiData.write(to: qoiURL)
        let qoiProbe = try await MediaProbe.inspect(path: qoiURL.path)
        #expect(qoiProbe.streams?.first?.codec_name == "qoi")
        #expect(qoiProbe.streams?.first?.width == 4)

        // TGA
        let tgaURL = dir.appendingPathComponent("test.tga")
        try V08Formats.encodeTGA(width: 4, height: 4, rgba: pixels).write(to: tgaURL)
        let tgaProbe = try await MediaProbe.inspect(path: tgaURL.path)
        #expect(tgaProbe.streams?.first?.codec_name == "targa")

        // VOC
        let vocURL = dir.appendingPathComponent("test.voc")
        try Data("Creative Voice File\u{1A}\u{1A}\0\u{0A}\u{01}\u{29}\u{11}".utf8).write(to: vocURL)
        let vocProbe = try await MediaProbe.inspect(path: vocURL.path)
        #expect(vocProbe.format?.format_name == "voc")

        // TTML
        let ttml = V08Formats.serializeTTML(cues: [(0.5, 2.0, "Hello TTML")])
        #expect(ttml.contains("Hello TTML"))
    }

    @Test("V08Codecs PackBits RLE and id RoQ DPCM round-trip")
    func v08Codecs() {
        let raw = Data([1, 1, 1, 1, 1, 2, 3, 4, 5, 5, 5, 5])
        let packed = V08Codecs.encodePackBits(raw)
        #expect(V08Codecs.decodePackBits(packed) == raw)

        let pcm: [Int16] = [0, 100, 400, 900, 1600, 900, 400, 0]
        let dpcm = V08Codecs.encodeRoQDPCMMono(pcm)
        let decoded = V08Codecs.decodeRoQDPCMMono(dpcm)
        #expect(decoded.count == pcm.count)
    }

    @Test("v0.8 video & audio filters and AES-GCM crypto protocol")
    func v08FiltersAndCrypto() throws {
        let vf = try VideoFilter.parseChain("erosion,dilation,sobel,noise=alls=10")
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 16 && dims.1 == 16)

        let af = try AudioFilter.parseChain("aphaser=speed=0.5:decay=0.4,vibrato=f=5:d=0.5,apulsator=hz=2,haas=delay=2")
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.25, count: 4096)
        dsp.process(&samples)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)

        let key = Data(repeating: 0x42, count: 16)
        let plain = Data("swift-ffmpeg crypto protocol".utf8)
        let sealed = try AdditionalProtocols.encryptAESGCM(plain, key: key)
        let opened = try AdditionalProtocols.decryptAESGCM(sealed, key: key)
        #expect(opened == plain)
    }
}
