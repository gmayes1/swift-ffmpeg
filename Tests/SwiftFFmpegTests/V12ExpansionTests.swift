import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.2 3D LUT, PSNR/SSIM, EBUR128, v210/QTRLE/IMA-QT, Extended Filters & Containers")
struct V12ExpansionTests {

    @Test("V12Filters 3D .cube LUT, PSNR/SSIM, EBUR128 LUFS, stereo phase & silence removal")
    func v12MetricsAndLUT3D() throws {
        let cubeText = """
            LUT_3D_SIZE 2
            0.0 0.0 0.0
            1.0 0.0 0.0
            0.0 1.0 0.0
            1.0 1.0 0.0
            0.0 0.0 1.0
            1.0 0.0 1.0
            0.0 1.0 1.0
            1.0 1.0 1.0
            """
        let lut = try V12Filters.parseCubeLUT(cubeText)
        let mid = V12Filters.lookupCubeLUT(lut, r: 0.5, g: 0.25, b: 0.75)
        #expect(abs(mid.0 - 0.5) < 1e-4)
        #expect(abs(mid.1 - 0.25) < 1e-4)
        #expect(abs(mid.2 - 0.75) < 1e-4)

        let a: [UInt8] = [100, 120, 140, 160]
        let b: [UInt8] = [102, 120, 138, 160]
        #expect(V12Filters.computePSNR(frameA: a, frameB: a) == .infinity)
        #expect(V12Filters.computePSNR(frameA: a, frameB: b) > 40.0)
        #expect(V12Filters.computeSSIM(frameA: a, frameB: a) > 0.999)

        let stereo: [Float] = [0.5, 0.5, -0.5, -0.5, 0.25, 0.25]
        #expect(V12Filters.measureIntegratedLUFS(stereo) > -20.0)
        #expect(V12Filters.measureStereoPhaseCorrelation(stereo) > 0.99)
        #expect(V12Filters.removeSilence([0.0, 0.5, 0.0, -0.5], thresholdLinear: 0.01).count == 2)
    }

    @Test("v1.2 video and audio filter chains execute cleanly")
    func v12FilterChains() throws {
        let vf = try VideoFilter.parseChain(
            "premultiply,unpremultiply,alphaextract,pseudocolor,chromahold=color=green:similarity=0.2,dblur,colorcorrect=rl=0.1:bh=-0.1,lut=val,geq=val"
        )
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 16 && dims.1 == 16)

        let af = try AudioFilter.parseChain(
            "chorus=depths=0.25:speeds=0.5,compand,virtualbass=strength=1.5,dialoguenhance=enhance=1.0,silenceremove=start_threshold=0.001"
        )
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.2, count: 4096)
        dsp.process(&samples)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)
    }

    @Test("V12CodecsAndFormats v210, QTRLE, AliasPIX, WBMP, XBM, IMA-QT, DPCM & 17 extended signatures")
    func v12CodecsAndFormats() async throws {
        // v210 10-bit 4:2:2 round-trip
        let packed = V12CodecsAndFormats.packV210Block(
            cb0: 512, y0: 100, cr0: 512, y1: 200,
            cb2: 500, y2: 300, cr2: 520, y3: 400,
            cb4: 510, y4: 500, cr4: 530, y5: 600)
        #expect(
            V12CodecsAndFormats.unpackV210Block(packed) == [512, 100, 512, 200, 500, 300, 520, 400, 510, 500, 530, 600])

        // QuickTime Animation RLE round-trip
        let scanline: [UInt8] = [10, 20, 30, 10, 20, 30, 10, 20, 30, 1, 2, 3, 4, 5, 6]
        let rle = V12CodecsAndFormats.encodeQTRLE24Scanline(scanline)
        #expect(V12CodecsAndFormats.decodeQTRLE24Scanline(rle) == scanline)

        // Alias PIX, WBMP, XBM
        #expect(V12CodecsAndFormats.encodeAliasPIX(width: 2, height: 1, rgb24: [255, 0, 0, 255, 0, 0]).count > 10)
        #expect(V12CodecsAndFormats.encodeWBMP(width: 4, height: 1, bits: [true, false, true, false]).count == 5)
        #expect(
            V12CodecsAndFormats.encodeXBM(width: 4, height: 1, bits: [true, false, true, false]).contains(
                "#define image_width 4"))

        // DPCM & IMA-QT
        #expect(V12CodecsAndFormats.decodeDerfDPCM(Data([1, 2, 3])).count == 3)
        #expect(V12CodecsAndFormats.decodeGremlinDPCM(Data([1, 2, 3])).count == 3)
        #expect(V12CodecsAndFormats.decodeIMAQTBlock(Data(repeating: 0x12, count: 34)).count == 64)

        // All 17 extended format signatures
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v12-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for sig in V12CodecsAndFormats.extendedSignatures {
            let url = dir.appendingPathComponent("sample.\(sig.ext)")
            try Data(sig.magic + [0, 0, 0, 0]).write(to: url)
            let probe = try await MediaProbe.inspect(path: url.path)
            #expect(probe.format?.format_name == sig.formatName)
        }
    }
}
