import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v0.9 Farbfeld/PBM/SGI/PCX/IFF/MicroDVD, PCM24/32/SolDPCM, Edge/Audio Filters & Tee/MD5")
struct V09FormatsCodecsFiltersProtocolsTests {

    @Test("V09Formats Farbfeld, PBM, SGI, PCX, IFF, and MicroDVD")
    func v09Formats() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v09-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Farbfeld 16-bit RGBA lossless round-trip
        let ffImg = V09Formats.FarbfeldImage(
            width: 2, height: 2,
            rgba16: [
                65535, 0, 0, 65535, 0, 65535, 0, 65535,
                0, 0, 65535, 65535, 32768, 32768, 32768, 65535,
            ])
        let ffData = V09Formats.encodeFarbfeld(ffImg)
        #expect(try V09Formats.decodeFarbfeld(ffData) == ffImg)
        let ffURL = dir.appendingPathComponent("test.farbfeld")
        try ffData.write(to: ffURL)
        let ffProbe = try await MediaProbe.inspect(path: ffURL.path)
        #expect(ffProbe.streams?.first?.codec_name == "farbfeld")

        // PBM
        let pbmURL = dir.appendingPathComponent("test.pbm")
        try V09Formats.encodePBM(width: 4, height: 2, bits: [true, false, true, false, false, true, false, true])
            .write(to: pbmURL)
        let pbmProbe = try await MediaProbe.inspect(path: pbmURL.path)
        #expect(pbmProbe.streams?.first?.codec_name == "pbm")

        // SGI, PCX, IFF
        let sgiURL = dir.appendingPathComponent("test.sgi")
        try Data([0x01, 0xDA, 0, 1, 0, 3, 0, 8, 0, 8, 0, 3]).write(to: sgiURL)
        #expect(try await MediaProbe.inspect(path: sgiURL.path).streams?.first?.width == 8)

        let pcxURL = dir.appendingPathComponent("test.pcx")
        var pcx = Data(repeating: 0, count: 128)
        pcx[0] = 0x0A
        pcx[8] = 7
        pcx[10] = 7
        try pcx.write(to: pcxURL)
        #expect(try await MediaProbe.inspect(path: pcxURL.path).streams?.first?.width == 8)

        let iffURL = dir.appendingPathComponent("test.iff")
        try Data("FORM\0\0\0\u{04}8SVX".utf8).write(to: iffURL)
        #expect(try await MediaProbe.inspect(path: iffURL.path).format?.format_name == "iff")

        // MicroDVD
        let cues = V09Formats.parseMicroDVD("{25}{75}Hello\n{100}{150}World\n")
        #expect(cues.count == 2)
        #expect(V09Formats.serializeMicroDVD(cues).contains("{25}{75}Hello"))
    }

    @Test("V09Codecs PCM U24LE/U32LE, Planar S16LE, and Sol DPCM")
    func v09Codecs() {
        let s24: [Int32] = [-100_000, 0, 100_000, 500_000]
        #expect(V09Codecs.decodeU24LE(V09Codecs.encodeU24LE(s24)) == s24)
        #expect(V09Codecs.decodeU32LE(V09Codecs.encodeU32LE(s24)) == s24)

        let planes = V09Codecs.deinterleaveS16([1, 2, 3, 4, 5, 6], channels: 2)
        #expect(planes == [[1, 3, 5], [2, 4, 6]])

        let sol = V09Codecs.decodeSolDPCM(Data([0x12, 0x9A]))
        #expect(sol.count == 4)
    }

    @Test("v0.9 video/audio filters and tee/md5 protocols")
    func v09FiltersAndProtocols() throws {
        let vf = try VideoFilter.parseChain("prewitt,roberts,threshold=128,posterize=4,solarize=128")
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 16 && dims.1 == 16)

        let af = try AudioFilter.parseChain("earwax,aexciter=amount=1,stereowiden,crystalizer=i=2,asoftclip=param=1.5")
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.25, count: 4096)
        dsp.process(&samples)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v09-tee-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p1 = dir.appendingPathComponent("a.bin").path
        let p2 = dir.appendingPathComponent("b.bin").path
        let payload = Data("tee-test".utf8)
        try AdditionalProtocols.writeTee(payload, paths: [p1, p2])
        #expect(try Data(contentsOf: URL(fileURLWithPath: p1)) == payload)
        #expect(try Data(contentsOf: URL(fileURLWithPath: p2)) == payload)
        #expect(AdditionalProtocols.md5ProtocolHex(payload).count == 32)
    }
}
