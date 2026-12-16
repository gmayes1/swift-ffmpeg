import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.0 PFM/PSD/DDS/EXR/DPX/FITS/SBV, Yamaha ADPCM/BE PCM, 120 Filters & Cache/SHA256")
struct V10FormatsCodecsFiltersProtocolsTests {

    @Test("V10Formats PFM HDR round-trip, PSD, DDS, EXR, DPX, FITS, and SBV")
    func v10Formats() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v10-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // PFM 32-bit float HDR round-trip
        let pfmImg = V10Formats.PFMImage(
            width: 2, height: 2, isColor: true,
            pixels: [1.0, 0.5, 0.25, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 2.0, 2.0, 2.0])
        let pfmData = V10Formats.encodePFM(pfmImg)
        #expect(try V10Formats.decodePFM(pfmData) == pfmImg)
        let pfmURL = dir.appendingPathComponent("hdr.pfm")
        try pfmData.write(to: pfmURL)
        #expect(try await MediaProbe.inspect(path: pfmURL.path).streams?.first?.codec_name == "pfm")

        // PSD
        let psdURL = dir.appendingPathComponent("art.psd")
        var psd = Data("8BPS".utf8)
        psd.append(Data(repeating: 0, count: 22))
        psd[17] = 16
        psd[21] = 32
        try psd.write(to: psdURL)
        #expect(try await MediaProbe.inspect(path: psdURL.path).streams?.first?.width == 32)

        // DDS
        let ddsURL = dir.appendingPathComponent("tex.dds")
        var dds = Data("DDS ".utf8)
        dds.append(Data(repeating: 0, count: 124))
        dds[12] = 64
        dds[16] = 64
        try dds.write(to: ddsURL)
        #expect(try await MediaProbe.inspect(path: ddsURL.path).streams?.first?.width == 64)

        // EXR, DPX, FITS
        let exrURL = dir.appendingPathComponent("frame.exr")
        try Data([0x76, 0x2F, 0x31, 0x01, 0x02, 0x00, 0x00, 0x00]).write(to: exrURL)
        #expect(try await MediaProbe.inspect(path: exrURL.path).format?.format_name == "exr_pipe")

        let dpxURL = dir.appendingPathComponent("frame.dpx")
        try Data("SDPX000000000000".utf8).write(to: dpxURL)
        #expect(try await MediaProbe.inspect(path: dpxURL.path).format?.format_name == "dpx_pipe")

        let fitsURL = dir.appendingPathComponent("star.fits")
        try Data(("SIMPLE  =                    T" + String(repeating: " ", count: 50)).utf8).write(to: fitsURL)
        #expect(try await MediaProbe.inspect(path: fitsURL.path).format?.format_name == "fits")

        // SBV
        let sbv = V10Formats.serializeSBV([.init(startSeconds: 1.5, endSeconds: 3.25, text: "Hello YouTube")])
        #expect(sbv.contains("0:00:01.500,0:00:03.250"))
    }

    @Test("V10Codecs Yamaha ADPCM and Big-Endian Unsigned PCM")
    func v10Codecs() {
        let pcm16: [Int16] = [0, 500, 1500, 2500, 1000, -1000, -2000, 0]
        let yam = V10Codecs.encodeYamahaADPCM(pcm16)
        #expect(V10Codecs.decodeYamahaADPCM(yam).count == pcm16.count)
        #expect(V10Codecs.decodeU16BE(V10Codecs.encodeU16BE(pcm16)) == pcm16)

        let pcm32: [Int32] = [-100_000, 0, 100_000, 500_000]
        #expect(V10Codecs.decodeU24BE(V10Codecs.encodeU24BE(pcm32)) == pcm32)
        #expect(V10Codecs.decodeU32BE(V10Codecs.encodeU32BE(pcm32)) == pcm32)
    }

    @Test("v1.0 video/audio filters and sha256/cache protocols")
    func v10FiltersAndProtocols() throws {
        let vf = try VideoFilter.parseChain("kirsch,laplacian,emboss,despill=green,monochrome,exposure=0.5")
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 16 && dims.1 == 16)

        let af = try AudioFilter.parseChain(
            "areverse,acontrast=33,adynamicsmooth,aclip=min=-0.8:max=0.8,adeclick=t=0.5,bs2b=feed=0.25")
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.25, count: 4096)
        dsp.process(&samples)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v10-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.bin")
        let cache = dir.appendingPathComponent("cache.bin")
        let data = Data("cached-stream".utf8)
        try data.write(to: src)
        #expect(try AdditionalProtocols.readCached(sourceURL: src, cacheFile: cache) == data)
        #expect(AdditionalProtocols.sha256ProtocolHex(data).count == 64)
    }
}
