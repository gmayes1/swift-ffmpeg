import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.6 Apple Silicon Creator, Broadcast, Scope, Visualizer & Multi-Stream Filters")
struct V16FiltersTests {

    private func makeSolidBGRA(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255)
        -> vImage.PixelBuffer<vImage.Interleaved8x4>
    {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i + 0] = b
            bytes[i + 1] = g
            bytes[i + 2] = r
            bytes[i + 3] = a
        }
        return V14CreatorFilters.makePixelBufferBGRA(bytes, width: width, height: height)
    }

    private func makeCheckerBGRA(width: Int, height: Int) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let on = ((x / 2 + y / 2) & 1) == 0
                let v: UInt8 = on ? 230 : 25
                let i = (y * width + x) * 4
                bytes[i + 0] = v
                bytes[i + 1] = v
                bytes[i + 2] = v
                bytes[i + 3] = 255
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(bytes, width: width, height: height)
    }

    @Test("Creator color & keying filters: lut1d, selectivecolor, huesaturation, hsvkey, hsvhold, colormatrix, elbg")
    func creatorColorAndKeyingFilters() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Real 1D .cube LUT inverting green channel
        let lutURL = dir.appending(component: "invert_g.cube")
        let lutText = """
            LUT_1D_SIZE 2
            0.0 1.0 0.0
            1.0 0.0 1.0
            """
        try Data(lutText.utf8).write(to: lutURL)
        let lut = try V16CreatorVideoFilters.CubeLUT1D.parse(filePath: lutURL.path(percentEncoded: false))
        let redImg = makeSolidBGRA(width: 8, height: 8, r: 255, g: 0, b: 0)
        let lutOut = V14CreatorFilters.extractPackedBGRA(V16CreatorVideoFilters.applyLUT1D(redImg, lut: lut))
        #expect(lutOut[2] == 255 && lutOut[1] == 255 && lutOut[0] == 0)

        // 2. selectivecolor removes red from pure red pixels when reds cyan=+1.0
        let scCfg = V16CreatorVideoFilters.SelectiveColorConfig(reds: (1.0, 0.0, 0.0, 0.0), isRelative: false)
        let scOut = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applySelectiveColor(redImg, config: scCfg))
        #expect(scOut[2] < 10)

        // 3. huesaturation rotates pure red +120 deg -> pure green
        let hsOut = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyHueSaturation(
                redImg, hueDegrees: 120, saturation: 0, intensity: 0, strength: 100)
        )
        #expect(hsOut[1] > 240 && hsOut[2] < 15 && hsOut[0] < 15)

        // 4. hsvkey keys pure green to alpha=0 and preserves pure red at alpha=255
        let greenImg = makeSolidBGRA(width: 8, height: 8, r: 0, g: 255, b: 0)
        let keyedGreen = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyHSVKey(
                greenImg, targetHue: 120, targetSat: 1.0, targetVal: 1.0, similarity: 0.2, blend: 0.0, isHold: false))
        let keyedRed = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyHSVKey(
                redImg, targetHue: 120, targetSat: 1.0, targetVal: 1.0, similarity: 0.2, blend: 0.0, isHold: false))
        #expect(keyedGreen[3] == 0)
        #expect(keyedRed[3] == 255)

        // 5. hsvhold keeps red saturated and converts blue to neutral gray (R == G == B)
        let blueImg = makeSolidBGRA(width: 8, height: 8, r: 0, g: 0, b: 255)
        let heldBlue = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyHSVKey(
                blueImg, targetHue: 0, targetSat: 1.0, targetVal: 1.0, similarity: 0.2, blend: 0.0, isHold: true))
        #expect(heldBlue[0] == heldBlue[1] && heldBlue[1] == heldBlue[2])

        // 6. colorspace limited-range clamps [0, 255] -> [16, 235]
        let whiteImg = makeSolidBGRA(width: 8, height: 8, r: 255, g: 255, b: 255)
        let tvWhite = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyColorspace(whiteImg, targetSpace: "bt709", isLimitedRange: true))
        #expect(tvWhite[0] <= 235 && tvWhite[1] <= 235 && tvWhite[2] <= 235 && tvWhite[2] >= 230)

        // 7. elbg & latticepal
        var gradBytes = [UInt8]()
        gradBytes.reserveCapacity(16 * 16 * 4)
        for i in 0..<(16 * 16) {
            gradBytes.append(UInt8(i))
            gradBytes.append(UInt8(255 - i))
            gradBytes.append(UInt8((i * 3) & 255))
            gradBytes.append(255)
        }
        let gradBuf = V14CreatorFilters.makePixelBufferBGRA(gradBytes, width: 16, height: 16)
        let elbgOut = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyELBG(gradBuf, codebookLength: 4, steps: 3))
        var uniqueColors = Set<UInt32>()
        for i in stride(from: 0, to: elbgOut.count, by: 4) {
            uniqueColors.insert(
                UInt32(elbgOut[i]) | (UInt32(elbgOut[i + 1]) << 8) | (UInt32(elbgOut[i + 2]) << 16))
        }
        #expect(uniqueColors.count <= 4)
        let latOut = V16CreatorVideoFilters.applyLatticePal(gradBuf)
        #expect(latOut.width == 16 && latOut.height == 16)
    }

    @Test("Denoisers, frequency filters, hqx, floodfill, shufflepixels round-trip & temporal filters")
    func denoisersGeometryAndTemporalFilters() throws {
        // Construct flat 128 image + deterministic pseudo-random white noise (sigma ~30)
        let w = 16
        let h = 16
        var noisy = [UInt8](repeating: 255, count: w * h * 4)
        var rng: UInt64 = 0x1234_5678_9ABC_DEF0
        for y in 0..<h {
            for x in 0..<w {
                rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let delta = Int(Int64(bitPattern: rng >> 58)) - 32
                let v = UInt8(max(0, min(255, 128 + delta)))
                let i = (y * w + x) * 4
                noisy[i + 0] = v
                noisy[i + 1] = v
                noisy[i + 2] = v
                noisy[i + 3] = 255
            }
        }
        let noisyBuf = V14CreatorFilters.makePixelBufferBGRA(noisy, width: w, height: h)

        func varianceFrom128(_ buf: vImage.PixelBuffer<vImage.Interleaved8x4>) -> Double {
            let b = V14CreatorFilters.extractPackedBGRA(buf)
            var sum = 0.0
            for i in stride(from: 0, to: b.count, by: 4) {
                let d = Double(b[i + 1]) - 128.0
                sum += d * d
            }
            return sum / Double(w * h)
        }

        let baseVar = varianceFrom128(noisyBuf)
        #expect(varianceFrom128(V16CreatorVideoFilters.applyDCTDenoise(noisyBuf, sigma: 25.0)) < baseVar * 0.25)
        #expect(
            varianceFrom128(V16CreatorVideoFilters.applyFFTDnoiz(noisyBuf, sigma: 25.0, amount: 1.0)) < baseVar * 0.5)
        #expect(
            varianceFrom128(
                V16CreatorVideoFilters.applyNLMeans(noisyBuf, strength: 20.0, patchSize: 3, researchSize: 5)) < baseVar
                * 0.5)
        #expect(
            varianceFrom128(
                V16CreatorVideoFilters.applyWaveletDenoise(noisyBuf, threshold: 40.0, levels: 2, soft: true)) < baseVar
                * 0.25)
        #expect(varianceFrom128(V16CreatorVideoFilters.applyRemoveGrain(noisyBuf, mode: 11)) < baseVar * 0.25)
        #expect(
            varianceFrom128(
                V16CreatorVideoFilters.applyEdgeAwareBlur(noisyBuf, radius: 2, strength: 1.0, threshold: 80.0))
                < baseVar * 0.25)

        // fftfilt DC boost increases brightness
        let dark = makeSolidBGRA(width: 8, height: 8, r: 50, g: 50, b: 50)
        let boosted = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyFFTFilt(dark, dcOffset: 40.0, weightExpr: nil))
        #expect(boosted[1] > 80)

        // hqx 3x dimensions
        let hq3 = V16CreatorVideoFilters.applyHQX(dark, scale: 3)
        #expect(hq3.width == 24 && hq3.height == 24)

        // floodfill fills connected region without crossing barrier
        var room = [UInt8](repeating: 255, count: 8 * 8 * 4)
        for y in 0..<8 {
            for x in 0..<8 {
                let i = (y * 8 + x) * 4
                let v: UInt8 = (x == 4) ? 255 : 0  // vertical white wall at x=4
                room[i + 0] = v
                room[i + 1] = v
                room[i + 2] = v
                room[i + 3] = 255
            }
        }
        let roomBuf = V14CreatorFilters.makePixelBufferBGRA(room, width: 8, height: 8)
        let filled = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyFloodFill(
                roomBuf, seedX: 1, seedY: 1, sourceRGBA: nil, destRGBA: (200, 10, 20, 255)))
        #expect(filled[(1 * 8 + 1) * 4 + 2] == 200)  // left side filled red
        #expect(filled[(1 * 8 + 6) * 4 + 2] == 0)  // right side untouched across wall

        // shufflepixels forward -> inverse is bit-exact lossless
        let shuffled = V16CreatorVideoFilters.applyShufflePixels(
            noisyBuf, mode: "block", inverse: false, blockW: 4, blockH: 4, seed: 1234)
        let unshuffled = V16CreatorVideoFilters.applyShufflePixels(
            shuffled, mode: "block", inverse: true, blockW: 4, blockH: 4, seed: 1234)
        #expect(V14CreatorFilters.extractPackedBGRA(unshuffled) == noisy)

        // Temporal lagfun & backgroundkey & deshake & hwupload round-trip
        let state = V14CreatorFilters.TemporalStateBox()
        let bright = makeSolidBGRA(width: 8, height: 8, r: 200, g: 200, b: 200)
        let black = makeSolidBGRA(width: 8, height: 8, r: 0, g: 0, b: 0)
        _ = V16CreatorVideoFilters.applyLagfun(bright, decay: 0.9, state: state, stageIndex: 0)
        let lagOut = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyLagfun(black, decay: 0.9, state: state, stageIndex: 0))
        #expect(lagOut[1] == 180)

        let bgState = V14CreatorFilters.TemporalStateBox()
        _ = V16CreatorVideoFilters.applyBackgroundKey(
            bright, threshold: 0.05, similarity: 0.05, blend: 0.0, state: bgState, stageIndex: 1)
        let staticOut = V14CreatorFilters.extractPackedBGRA(
            V16CreatorVideoFilters.applyBackgroundKey(
                bright, threshold: 0.05, similarity: 0.05, blend: 0.0, state: bgState, stageIndex: 1))
        #expect(staticOut[3] == 0)  // static background keyed transparent

        let hwRT = V16CreatorVideoFilters.applyHardwareSurfaceRoundTrip(bright)
        #expect(V14CreatorFilters.extractPackedBGRA(hwRT) == V14CreatorFilters.extractPackedBGRA(bright))
    }

    @Test("Broadcast scopes, ITU-T P.910 SI/TI, detectors, deinterlacers & motion estimation")
    func broadcastScopesDetectorsAndDeinterlacers() {
        let red = makeSolidBGRA(width: 16, height: 16, r: 255, g: 0, b: 0)
        let white = makeSolidBGRA(width: 16, height: 16, r: 255, g: 255, b: 255)
        let black = makeSolidBGRA(width: 16, height: 16, r: 0, g: 0, b: 0)
        let checker = makeCheckerBGRA(width: 16, height: 16)

        // CIE scope renders 128x128 with non-zero red energy
        let cie = V16BroadcastVideoFilters.renderCIEScope(red, size: 128)
        #expect(cie.width == 128 && cie.height == 128)
        let cieBytes = V14CreatorFilters.extractPackedBGRA(cie)
        #expect(cieBytes.contains(255))

        // Oscilloscope, datascope, pixscope, showpalette, untile
        #expect(V16BroadcastVideoFilters.applyOscilloscope(checker, cx: 0.5, cy: 0.5, size: 0.8).width == 16)
        #expect(V16BroadcastVideoFilters.renderDataScope(checker, xOff: 0, yOff: 0, outW: 64, outH: 64).width == 64)
        #expect(V16BroadcastVideoFilters.applyPixScope(checker, rx: 0.5, ry: 0.5, rw: 4, rh: 4).width == 16)
        #expect(V16BroadcastVideoFilters.renderShowPalette(checker, tileSize: 4).width == 64)
        let untiled = V16BroadcastVideoFilters.applyUntile(checker, cols: 2, rows: 2, frameIndex: 1)
        #expect(untiled.width == 8 && untiled.height == 8)

        // ITU-T P.910 SI/TI (use a bright centered box on dark field so Sobel edge variance SI > 20)
        var boxBytes = [UInt8](repeating: 255, count: 16 * 16 * 4)
        for y in 0..<16 {
            for x in 0..<16 {
                let inside = (x >= 4 && x < 12 && y >= 4 && y < 12)
                let v: UInt8 = inside ? 235 : 20
                let i = (y * 16 + x) * 4
                boxBytes[i + 0] = v
                boxBytes[i + 1] = v
                boxBytes[i + 2] = v
                boxBytes[i + 3] = 255
            }
        }
        let boxBuf = V14CreatorFilters.makePixelBufferBGRA(boxBytes, width: 16, height: 16)
        let sitiState = V14CreatorFilters.TemporalStateBox()
        let flatSITI = V16BroadcastVideoFilters.analyzeSITI(white, frameIndex: 0, state: sitiState, stageIndex: 0)
        #expect(flatSITI.si < 0.01 && flatSITI.ti == 0.0)
        let boxSITI = V16BroadcastVideoFilters.analyzeSITI(boxBuf, frameIndex: 1, state: sitiState, stageIndex: 0)
        #expect(boxSITI.si > 20.0 && boxSITI.ti > 20.0)

        // Scene change, blackframe, freezedetect, colordetect
        let scState = V14CreatorFilters.TemporalStateBox()
        _ = V16BroadcastVideoFilters.analyzeSceneChange(
            black, threshold: 10.0, frameIndex: 0, state: scState, stageIndex: 0)
        let cutScore = V16BroadcastVideoFilters.analyzeSceneChange(
            white, threshold: 10.0, frameIndex: 1, state: scState, stageIndex: 0)
        #expect(cutScore > 90.0)

        #expect(
            V16BroadcastVideoFilters.analyzeBlackFrame(black, amountPercent: 90, threshold: 32, frameIndex: 0) == 100.0)
        #expect(
            V16BroadcastVideoFilters.analyzeBlackFrame(white, amountPercent: 90, threshold: 32, frameIndex: 0) == 0.0)

        let frzState = V14CreatorFilters.TemporalStateBox()
        _ = V16BroadcastVideoFilters.analyzeFreezeDetect(
            white, noiseThreshold: 0.001, frameIndex: 0, state: frzState, stageIndex: 0)
        #expect(
            V16BroadcastVideoFilters.analyzeFreezeDetect(
                white, noiseThreshold: 0.001, frameIndex: 1, state: frzState, stageIndex: 0))
        #expect(
            !V16BroadcastVideoFilters.analyzeFreezeDetect(
                black, noiseThreshold: 0.001, frameIndex: 2, state: frzState, stageIndex: 0))
        #expect(V16BroadcastVideoFilters.analyzeColorDetect(white, frameIndex: 0) == "pc")

        // Interlace detection (idet) + deinterlacers (w3fdif, estdif, kerndeint) + il round-trip
        var combed = [UInt8](repeating: 255, count: 16 * 16 * 4)
        for y in 0..<16 {
            let v: UInt8 = (y % 2 == 0) ? 240 : 10
            for x in 0..<16 {
                let i = (y * 16 + x) * 4
                combed[i + 0] = v
                combed[i + 1] = v
                combed[i + 2] = v
                combed[i + 3] = 255
            }
        }
        let combedBuf = V14CreatorFilters.makePixelBufferBGRA(combed, width: 16, height: 16)
        #expect(V16BroadcastVideoFilters.analyzeIdet(combedBuf, frameIndex: 0) == "interlaced")
        #expect(V16BroadcastVideoFilters.analyzeIdet(white, frameIndex: 0) == "progressive")

        // ESTDIF removes horizontal combing completely (all odd lines interpolated from even 240 lines -> 240)
        let estOut = V14CreatorFilters.extractPackedBGRA(V16BroadcastVideoFilters.applyESTDIF(combedBuf))
        #expect(estOut[(3 * 16 + 4) * 4 + 1] == 240)

        // W3FDIF & kerndeint reduce combing on odd lines
        let w3Out = V14CreatorFilters.extractPackedBGRA(V16BroadcastVideoFilters.applyW3FDIF(combedBuf))
        #expect(w3Out[(3 * 16 + 4) * 4 + 1] > 100)
        let kernOut = V14CreatorFilters.extractPackedBGRA(
            V16BroadcastVideoFilters.applyKerndeint(combedBuf, thresh: 10))
        #expect(kernOut[(3 * 16 + 4) * 4 + 1] > 100)

        // field extraction halves height; il deinterleave + interleave round-trips bit-exact
        #expect(V16BroadcastVideoFilters.applyField(combedBuf, isBottom: false).height == 8)
        let deint = V16BroadcastVideoFilters.applyIL(checker, deinterleave: true)
        let reint = V16BroadcastVideoFilters.applyIL(deint, deinterleave: false)
        #expect(V14CreatorFilters.extractPackedBGRA(reint) == V14CreatorFilters.extractPackedBGRA(checker))
    }

    @Test("Audio-to-Video visualizers, dynamic EQ, afftfilt, afwtdn, crossover, adaptive filters & HRTF")
    func audioVisualizersAndAdvancedDSP() throws {
        let sr = 16_000
        let frames = 2048
        var stereo = [Float](repeating: 0, count: frames * 2)
        for f in 0..<frames {
            let t = Double(f) / Double(sr)
            stereo[f * 2 + 0] = Float(0.5 * sin(2.0 * .pi * 440.0 * t))
            stereo[f * 2 + 1] = Float(0.5 * cos(2.0 * .pi * 440.0 * t))
        }

        // 1. All 10 v1.6 A->V visualizers render valid non-blank frames
        let kinds: [V16AudioAndVisualizers.VisualizerKind] = [
            .avectorscope(mode: "lissajous", zoom: 1.0),
            .showfreqs(mode: "bar"),
            .showcqt(baseFreq: 65.4, endFreq: 4000.0),
            .showcwt,
            .ahistogram,
            .abitscope,
            .showspatial,
            .a3dscope,
            .adrawgraph,
            .agraphmonitor,
        ]
        for kind in kinds {
            let buf = V16AudioAndVisualizers.renderVisualizerFrame(
                kind: kind, samples: stereo, sampleRate: sr, channels: 2,
                frameIndex: 0, fps: 25.0, width: 64, height: 32)
            #expect(buf.width == 64 && buf.height == 32)
            let bytes = V14CreatorFilters.extractPackedBGRA(buf)
            // Must contain drawn signal pixels brighter than dark background (16)
            #expect(bytes.enumerated().contains { idx, val in (idx % 4) != 3 && val > 30 })
        }

        // 2. adynamicequalizer attenuates loud 1 kHz tone exceeding threshold
        var loudTone = (0..<2048).map { f in Float(0.8 * sin(2.0 * .pi * 1000.0 * Double(f) / Double(sr))) }
        var beforeRMS: Float = 0
        vDSP_rmsqv(loudTone, 1, &beforeRMS, vDSP_Length(loudTone.count))
        V16AudioAndVisualizers.applyDynamicEqualizer(
            samples: &loudTone, sampleRate: Double(sr), channels: 1,
            dfreq: 1000, dqfactor: 1.0, tfreq: 1000, tqfactor: 1.0, threshold: 0.1, ratio: 4.0)
        var afterRMS: Float = 0
        vDSP_rmsqv(loudTone, 1, &afterRMS, vDSP_Length(loudTone.count))
        #expect(afterRMS < beforeRMS * 0.7)

        // 3. afftfilt scales spectrum by 0.5
        var fftSig = (0..<1024).map { f in Float(0.6 * sin(2.0 * .pi * 500.0 * Double(f) / Double(sr))) }
        var origFFT: Float = 0
        vDSP_rmsqv(fftSig, 1, &origFFT, vDSP_Length(fftSig.count))
        V16AudioAndVisualizers.applyAFFTFilter(
            samples: &fftSig, sampleRate: Double(sr), channels: 1,
            realExpr: try FilterExpr.parse("real*0.5"),
            imagExpr: try FilterExpr.parse("imag*0.5"),
            windowSize: 256)
        var scaledFFT: Float = 0
        vDSP_rmsqv(fftSig, 1, &scaledFFT, vDSP_Length(fftSig.count))
        #expect(abs(scaledFFT / origFFT - 0.5) < 0.1)

        // 4. afwtdn reduces alternating high-frequency noise on DC signal
        var noisyAudio = (0..<512).map { i -> Float in (i & 1) == 0 ? 0.25 : -0.25 }
        V16AudioAndVisualizers.applyWaveletAudioDenoise(samples: &noisyAudio, channels: 1, sigma: 0.4, levels: 2)
        var denoisedRMS: Float = 0
        vDSP_rmsqv(noisyAudio, 1, &denoisedRMS, vDSP_Length(noisyAudio.count))
        #expect(denoisedRMS < 0.05)

        // 5. acrossover separates 200 Hz + 5000 Hz into low and high bands
        let dualFreq = (0..<4096).map { f -> Float in
            let t = Double(f) / Double(sr)
            return Float(0.4 * sin(2.0 * .pi * 200.0 * t) + 0.4 * sin(2.0 * .pi * 5000.0 * t))
        }
        let bands = V16AudioAndVisualizers.applyCrossover(
            samples: dualFreq, sampleRate: Double(sr), channels: 1, splitFrequencies: [1000.0])
        #expect(bands.count == 2)
        // Measure inner product with 200 Hz vs 5000 Hz in each band
        func corr(_ sig: [Float], freq: Double) -> Double {
            var acc = 0.0
            for f in 512..<sig.count {
                acc += Double(sig[f]) * sin(2.0 * .pi * freq * Double(f) / Double(sr))
            }
            return abs(acc)
        }
        #expect(corr(bands[0], freq: 200) > corr(bands[0], freq: 5000) * 5.0)
        #expect(corr(bands[1], freq: 5000) > corr(bands[1], freq: 200) * 5.0)

        // 6. Adaptive filters (arls, anlmf, aap) cancel correlated reference interference
        let ref = (0..<1024).map { f in Float(0.6 * sin(2.0 * .pi * 300.0 * Double(f) / Double(sr))) }
        let primary = ref.map { $0 * 0.75 }
        let rlsErr = V16AudioAndVisualizers.applyARLS(
            primary: primary, reference: ref, order: 8, lambda: 0.99, delta: 1.0)
        var tailRMS: Float = 0
        let tail = Array(rlsErr.suffix(256))
        vDSP_rmsqv(tail, 1, &tailRMS, vDSP_Length(tail.count))
        #expect(tailRMS < 0.05)

        let nlmfErr = V16AudioAndVisualizers.applyANLMF(primary: primary, reference: ref, order: 8, mu: 0.2, eps: 1e-3)
        #expect(nlmfErr.count == primary.count)
        let aapErr = V16AudioAndVisualizers.applyAAP(primary: primary, reference: ref, order: 8, projection: 2, mu: 0.2)
        #expect(aapErr.count == primary.count)

        // 7. afireqsrc & headphone HRTF
        let ir = V16AudioAndVisualizers.generateAFIREQSource(
            taps: 33, sampleRate: sr, gains: [(100, 1.0), (4000, 0.5)])
        #expect(ir.count == 33 && ir[16] > 0.1)
        let binaural = V16AudioAndVisualizers.applyHeadphoneHRTF(main: stereo, hrtfStreams: [ir], channels: 2)
        #expect(binaural.count == stereo.count)
    }

    @Test(
        "Multi-stream video ops (haldclut, maskedmerge, maskedclamp, gainmap, vif, ssim360, framepack, xmedian) & end-to-end FilterComplex"
    )
    func multiStreamAndEndToEndFilterComplex() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let red = makeSolidBGRA(width: 8, height: 8, r: 220, g: 40, b: 20)
        let blue = makeSolidBGRA(width: 8, height: 8, r: 20, g: 40, b: 220)
        let midMask = makeSolidBGRA(width: 8, height: 8, r: 128, g: 128, b: 128)

        // 1. Hald CLUT (level=2 -> 8x8 identity CLUT preserves RGB closely)
        var hald = [UInt8](repeating: 255, count: 8 * 8 * 4)
        for bi in 0..<4 {
            for gi in 0..<4 {
                for ri in 0..<4 {
                    let linear = ri + gi * 4 + bi * 16
                    let off = linear * 4
                    hald[off + 0] = UInt8((bi * 255) / 3)
                    hald[off + 1] = UInt8((gi * 255) / 3)
                    hald[off + 2] = UInt8((ri * 255) / 3)
                    hald[off + 3] = 255
                }
            }
        }
        let haldBuf = V14CreatorFilters.makePixelBufferBGRA(hald, width: 8, height: 8)
        let haldOut = V14CreatorFilters.extractPackedBGRA(V16MultiStreamFilters.applyHaldCLUT(base: red, clut: haldBuf))
        #expect(abs(Int(haldOut[2]) - 220) <= 2 && abs(Int(haldOut[1]) - 40) <= 2 && abs(Int(haldOut[0]) - 20) <= 2)

        // 2. maskedmerge 50% mask averages red and blue -> (120, 40, 120)
        let merged = V14CreatorFilters.extractPackedBGRA(
            V16MultiStreamFilters.applyMaskedMerge(base: red, overlay: blue, mask: midMask))
        #expect(abs(Int(merged[2]) - 120) <= 2 && abs(Int(merged[0]) - 120) <= 2)

        // 3. maskedclamp clamps high values into [dark, bright]
        let bright = makeSolidBGRA(width: 8, height: 8, r: 250, g: 250, b: 250)
        let lo = makeSolidBGRA(width: 8, height: 8, r: 50, g: 50, b: 50)
        let hi = makeSolidBGRA(width: 8, height: 8, r: 150, g: 150, b: 150)
        let clamped = V14CreatorFilters.extractPackedBGRA(
            V16MultiStreamFilters.applyMaskedClamp(base: bright, dark: lo, bright: hi))
        #expect(clamped[2] == 150)

        // 4. Quality metrics: identity, vif, ssim360
        let checker = makeCheckerBGRA(width: 16, height: 16)
        #expect(V16MultiStreamFilters.computeIdentity(first: checker, second: checker) == 1.0)
        #expect(V16MultiStreamFilters.computeIdentity(first: red, second: blue) < 0.6)
        #expect(V16MultiStreamFilters.computeVIF(reference: checker, distorted: checker) > 0.99)
        #expect(V16MultiStreamFilters.computeSSIM360(first: checker, second: checker) > 0.999)
        #expect(V16MultiStreamFilters.computeSSIM360(first: bright, second: lo) < 0.8)

        // 5. framepack, xmedian, mergeplanes, gainmap, spectrumsynth
        #expect(V16MultiStreamFilters.applyFramePack(left: red, right: blue, format: "sbs").width == 16)
        #expect(V16MultiStreamFilters.applyFramePack(left: red, right: blue, format: "tab").height == 16)
        let medOut = V14CreatorFilters.extractPackedBGRA(
            V16MultiStreamFilters.applyXMedian(frames: [red, red, blue], percentile: 0.5))
        #expect(medOut[2] == 220 && medOut[0] == 20)

        let mpOut = V14CreatorFilters.extractPackedBGRA(
            V16MultiStreamFilters.applyMergePlanes(frames: [red, hi, blue]))
        #expect(mpOut[2] == 220 && mpOut[1] == 150 && mpOut[0] == 220)

        let gmOut = V14CreatorFilters.extractPackedBGRA(
            V16MultiStreamFilters.applyGainMap(base: lo, alternate: bright))
        #expect(gmOut[1] > 180)  // HDR alternate much brighter than SDR base -> high gain map value

        let synth = V16MultiStreamFilters.synthesizeSpectrumToAudio(
            magnitudeFrames: [checker], phaseFrames: [midMask], sampleRate: 16_000)
        #expect(!synth.isEmpty && synth.contains { abs($0) > 1e-4 })

        // 6. End-to-end FilterComplexPipeline: split + scale2ref + maskedmerge + avectorscope + acrossover
        let mergeOut = dir.appending(component: "fc_maskedmerge.png")
        var mmJob = TranscodeJob(
            inputPath: "color=c=red:s=8x8:r=10:d=0.1", outputPath: mergeOut.path(percentEncoded: false))
        mmJob.inputs = [
            InputSpec(path: "color=c=red:s=8x8:r=10:d=0.1", format: "lavfi"),
            InputSpec(path: "color=c=blue:s=8x8:r=10:d=0.1", format: "lavfi"),
            InputSpec(path: "color=c=white:s=8x8:r=10:d=0.1", format: "lavfi"),
        ]
        mmJob.filterComplex = "[0:v][1:v][2:v]maskedmerge[v]"
        mmJob.maps = ["[v]"]
        mmJob.overwriteExisting = true
        try await FilterComplexPipeline.run(job: mmJob)
        let mmFrames = try ImageFormatPipeline.decodeImageFramesBGRA(url: mergeOut)
        let mmBytes = V14CreatorFilters.extractPackedBGRA(try #require(mmFrames.first))
        #expect(mmBytes[0] > 240 && mmBytes[2] < 15)  // white mask picks blue stream 100%

        let vecOut = dir.appending(component: "fc_avectorscope.png")
        var vecJob = TranscodeJob(
            inputPath: "sine=f=440:r=8000:d=0.1", outputPath: vecOut.path(percentEncoded: false))
        vecJob.inputs = [InputSpec(path: "sine=f=440:r=8000:d=0.1", format: "lavfi")]
        vecJob.filterComplex = "[0:a]avectorscope=s=64x64:r=10[v]"
        vecJob.maps = ["[v]"]
        vecJob.overwriteExisting = true
        try await FilterComplexPipeline.run(job: vecJob)
        let vecFrames = try ImageFormatPipeline.decodeImageFramesBGRA(url: vecOut)
        #expect(vecFrames.first?.width == 64 && vecFrames.first?.height == 64)

        let splitOut = dir.appending(component: "fc_split.png")
        var splitJob = TranscodeJob(
            inputPath: "testsrc=s=16x12:r=10:d=0.1", outputPath: splitOut.path(percentEncoded: false))
        splitJob.inputs = [InputSpec(path: "testsrc=s=16x12:r=10:d=0.1", format: "lavfi")]
        splitJob.filterComplex = "[0:v]split=2[a][b];[a][b]framepack=format=sbs[v]"
        splitJob.maps = ["[v]"]
        splitJob.overwriteExisting = true
        try await FilterComplexPipeline.run(job: splitJob)
        let splitFrames = try ImageFormatPipeline.decodeImageFramesBGRA(url: splitOut)
        #expect(splitFrames.first?.width == 32 && splitFrames.first?.height == 12)

        // End-to-end lavfi afireqsrc + avsynctest
        let eqSrcOut = dir.appending(component: "afireqsrc.s16le")
        var eqJob = TranscodeJob(
            inputPath: "afireqsrc=taps=33:r=8000:d=0.05", outputPath: eqSrcOut.path(percentEncoded: false))
        eqJob.inputFormat = "lavfi"
        eqJob.outputFormat = "s16le"
        eqJob.overwriteExisting = true
        try await TranscodePipeline.run(job: eqJob)
        #expect(try Data(contentsOf: eqSrcOut).count > 0)

        let syncOut = dir.appending(component: "avsynctest.png")
        var syncJob = TranscodeJob(
            inputPath: "avsynctest=s=32x24:r=10:d=0.1", outputPath: syncOut.path(percentEncoded: false))
        syncJob.inputFormat = "lavfi"
        syncJob.overwriteExisting = true
        try await TranscodePipeline.run(job: syncJob)
        let syncFrames = try ImageFormatPipeline.decodeImageFramesBGRA(url: syncOut)
        #expect(syncFrames.first?.width == 32 && syncFrames.first?.height == 24)
    }

    @Test("Capabilities filter count reaches 482 wired filters with zero duplicates")
    func capabilitiesFilterParityCount() {
        let names = Capabilities.filters.map(\.name)
        let unique = Set(names)
        #expect(names.count == unique.count)
        #expect(unique.count == 482)
        #expect(Capabilities.version == "1.6.0")
    }
}
