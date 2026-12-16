import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.3 CoreImage, HDR Tonemapping, EPX, Visualizers, Audio DSP & Codecs/Formats")
struct V13ExpansionTests {

    @Test("V13VideoFilters CoreImage, tonemap, EPX 2x, metrics, compositing, visualizers & palette")
    func v13VideoSuite() throws {
        // CoreImage filter & source + v1.3 video chain
        let vf = try VideoFilter.parseChain(
            "coreimage=CISepiaTone,tonemap=hable,pixelize=w=4:h=4,lumakey=threshold=0.0:tolerance=0.05,rgbashift=rh=1:gh=-1:bh=0,normalize,grayworld,delogo=x=2:y=2:w=4:h=4,epx"
        )
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        // EPX 2x doubles 16x16 -> 32x32!
        #expect(dims.0 == 32 && dims.1 == 32)

        let ciSrc = V13VideoFilters.renderCoreImageSource(name: "CICheckerboardGenerator", width: 16, height: 16)
        #expect(ciSrc.width == 16 && ciSrc.height == 16)

        // Tonemapping modes
        for mode in ["reinhard", "hable", "aces", "gamma"] {
            let v = V13VideoFilters.tonemapSample(0.8, mode: mode, peak: 2.0)
            #expect(v >= 0 && v <= 1)
        }

        // Metrics, compositing, visualizers, palette
        let frameA = [UInt8](repeating: 120, count: 16 * 16 * 4)
        let frameB = [UInt8](repeating: 200, count: 16 * 16 * 4)
        let bb = V13VideoFilters.computeBoundingBox(rgba: frameA, width: 16, height: 16)
        #expect(bb.w == 16 && bb.h == 16)
        #expect(V13VideoFilters.computeShannonEntropy([0, 1, 2, 3]) == 2.0)
        #expect(V13VideoFilters.computeMSAD(frameA, frameB) == 80.0)
        #expect(V13VideoFilters.computePearsonCorrelation(frameA, frameA) == 1.0)
        #expect(V13VideoFilters.blendFrames(frameA: frameA, frameB: frameB, mode: "multiply").count == frameA.count)
        #expect(
            V13VideoFilters.xfadeFrames(
                frameA: frameA, frameB: frameB, width: 16, height: 16, progress: 0.5, transition: "wipeleft"
            ).count == frameA.count)
        #expect(V13VideoFilters.mergeAlpha(rgb: frameA, alphaGray: frameB)[3] == 200)
        #expect(V13VideoFilters.renderAnaglyphStereo3D(leftRGBA: frameA, rightRGBA: frameB)[0] == 120)
        #expect(V13VideoFilters.renderHistogramRGBA(sourceRGBA: frameA, height: 64).count == 256 * 64 * 4)
        #expect(
            V13VideoFilters.renderAudioWaveformRGBA(samples: [0.5, -0.5, 0.25, -0.25], width: 64, height: 32).count
                == 64 * 32 * 4)

        let pal = V13VideoFilters.generatePalette256()
        #expect(pal.count == 256)
        #expect(V13VideoFilters.applyPalette(rgba: frameA, palette: pal).count == frameA.count)
    }

    @Test("V13AudioDSP biquad, tiltshelf, deesser, metrics, FIR, surround, multiply, crossfade & HDCD")
    func v13AudioSuite() throws {
        let af = try AudioFilter.parseChain(
            "biquad=b0=1:b1=0:b2=0:a0=1:a1=0:a2=0,tiltshelf=f=1000:g=3,deesser=i=0.5,compensationdelay=mm=100")
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.2, count: 4096)
        dsp.process(&samples)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)

        let sigA: [Float] = [0.2, 0.5, -0.3, 0.8, -0.6, 0.1, 0.4, -0.2]
        let sigB: [Float] = [0.21, 0.49, -0.29, 0.79, -0.61, 0.11, 0.39, -0.19]
        #expect(V13AudioDSP.computeDynamicRangeDB(sigA) > 0)
        #expect(V13AudioDSP.computeReplayGainDB(sigA).isFinite)
        #expect(V13AudioDSP.computeAudioPSNR(sigA, sigB) > 30.0)
        #expect(V13AudioDSP.computeAudioSDR(sigA, sigB) > 25.0)
        #expect(V13AudioDSP.computeAudioSISDR(sigA, sigB) > 25.0)
        #expect(V13AudioDSP.computeCrossCorrelation(sigA, sigA) > 0.999)
        #expect(V13AudioDSP.convolveFIR(signal: sigA, impulse: [0.5, 0.5]).count == sigA.count - 1)
        #expect(V13AudioDSP.upmixStereoTo51(sigA).count == (sigA.count / 2) * 6)
        #expect(V13AudioDSP.multiplyAudio(sigA, sigB).count == sigA.count)
        #expect(V13AudioDSP.crossfadeAudio(sigA, sigB, overlapSamples: 4).count == sigA.count + sigB.count - 4)
        #expect(V13AudioDSP.decodeHDCDPeakExtend([100, -100]) == [1600, -1600])
    }

    @Test("V13CodecsAndFormats FLAC fixed predictor, DAUD/F24 PCM, V408/AYUV/R10K, G.726/CBD2 & 22 signatures")
    func v13CodecsAndFormats() async throws {
        // FLAC order-1 lossless round-trip
        let flacSamples: [Int32] = [100, 120, 115, 130, 90, 85]
        let (wu, res) = V13CodecsAndFormats.encodeFLACFixedOrder1(flacSamples)
        #expect(V13CodecsAndFormats.decodeFLACFixedOrder1(warmUp: wu, residuals: res) == flacSamples)

        // PCM S24DAUD & Float24LE
        #expect(
            V13CodecsAndFormats.decodeS24DAUD(V13CodecsAndFormats.encodeS24DAUD([-500, 0, 500])) == [-500, 0, 500])
        let f24 = V13CodecsAndFormats.decodeFloat24LE(V13CodecsAndFormats.encodeFloat24LE([0.5, -0.25, 1.0]))
        #expect(abs(f24[0] - 0.5) < 1e-4)

        // V408, AYUV, R10K, CBD2, G.726
        let yuva: [UInt8] = [100, 128, 140, 255, 200, 110, 130, 128]
        #expect(V13CodecsAndFormats.unpackV408(V13CodecsAndFormats.packV408(yuva: yuva)) == yuva)
        #expect(V13CodecsAndFormats.unpackAYUV(V13CodecsAndFormats.packAYUV(yuva: yuva)) == yuva)
        #expect(V13CodecsAndFormats.unpackR10K(V13CodecsAndFormats.packR10K(r: 900, g: 500, b: 100)) == (900, 500, 100))
        #expect(V13CodecsAndFormats.decodeCBD2DPCM(Data([1, 2, 0xFF])).count == 3)
        #expect(V13CodecsAndFormats.decodeADPCMG726FourBit(Data([0x12, 0x9A])).count == 4)

        // 22 extended v1.3 signatures
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v13-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for sig in V13CodecsAndFormats.v13Signatures {
            let url = dir.appendingPathComponent("sample.\(sig.ext)")
            try Data(sig.magic + [0, 0, 0, 0]).write(to: url)
            let probe = try await MediaProbe.inspect(path: url.path)
            #expect(probe.format?.format_name == sig.formatName)
        }
    }
}
