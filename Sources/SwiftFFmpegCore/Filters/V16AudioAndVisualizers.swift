import Accelerate
import Foundation

/// Apple Silicon `vDSP`-accelerated Audio-to-Video visualizers and advanced audio DSP for v1.6:
/// - `A->V`: `avectorscope`, `showfreqs`, `showcqt`, `showcwt`, `ahistogram`, `abitscope`,
///   `showspatial`, `a3dscope`, `adrawgraph`, `agraphmonitor`
/// - `A->A`: `adynamicequalizer`, `afftfilt`, `afwtdn`, `aiir`, `anequalizer`
/// - `AA->A`: `anlmf`, `arls`, `aap`
/// - `A->N` / `N->A` / `|->A`: `acrossover`, `headphone`, `join`, `ainterleave`, `afireqsrc`
public enum V16AudioAndVisualizers {

    public enum VisualizerKind: Sendable {
        case avectorscope(mode: String, zoom: Double)
        case showfreqs(mode: String)
        case showcqt(baseFreq: Double, endFreq: Double)
        case showcwt
        case ahistogram
        case abitscope
        case showspatial
        case a3dscope
        case adrawgraph
        case agraphmonitor
    }

    @inline(__always)
    private static func clampU8(_ v: Double) -> UInt8 {
        UInt8(max(0, min(255, Int(v.rounded()))))
    }

    private static func computeFFTWindowMagnitudes(_ window: [Float]) -> [Float] {
        let n = window.count
        let log2n = vDSP_Length(Int(round(log2(Double(n)))))
        guard n >= 4, (n & (n - 1)) == 0,
            let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        var hann = [Float](repeating: 0, count: n)
        vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(window, 1, hann, 1, &windowed, 1, vDSP_Length(n))

        let half = n / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        windowed.withUnsafeBufferPointer { wPtr in
            real.withUnsafeMutableBufferPointer { rPtr in
                imag.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    wPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                        vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(half))
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                }
            }
        }
        var mags = [Float](repeating: 0, count: half)
        for k in 0..<half {
            mags[k] = sqrt(real[k] * real[k] + imag[k] * imag[k]) / Float(n)
        }
        return mags
    }

    // MARK: - Audio-to-Video Visualizer Frame Renderer

    public static func renderVisualizerFrame(
        kind: VisualizerKind,
        samples: [Float],
        sampleRate: Int,
        channels: Int,
        frameIndex: Int,
        fps: Double,
        width: Int,
        height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = max(16, width)
        let h = max(16, height)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: out.count, by: 4) {
            out[i + 0] = 12
            out[i + 1] = 12
            out[i + 2] = 16
            out[i + 3] = 255
        }

        let ch = max(1, channels)
        let totalFrames = samples.count / ch
        let stepFrames = max(1, Int((Double(sampleRate) / max(1.0, fps)).rounded()))
        let startFrame = min(max(0, totalFrames - 1), frameIndex * stepFrames)
        let windowFrames = min(1024, max(1, totalFrames - startFrame))

        func sampleAt(_ f: Int, channel c: Int) -> Float {
            let idx = (min(totalFrames - 1, max(0, f)) * ch) + (c % ch)
            return idx < samples.count ? samples[idx] : 0
        }

        func putPixel(_ x: Int, _ y: Int, r: UInt8, g: UInt8, b: UInt8) {
            guard x >= 0, x < w, y >= 0, y < h else { return }
            let idx = (y * w + x) * 4
            out[idx + 0] = max(out[idx + 0], b)
            out[idx + 1] = max(out[idx + 1], g)
            out[idx + 2] = max(out[idx + 2], r)
        }

        switch kind {
        case .avectorscope(let mode, let zoom):
            let z = max(0.25, zoom)
            let cx = Double(w) * 0.5
            let cy = Double(h) * 0.5
            let scaleX = Double(w) * 0.45 * z
            let scaleY = Double(h) * 0.45 * z
            // Crosshair axes
            for x in 0..<w { putPixel(x, h / 2, r: 40, g: 40, b: 40) }
            for y in 0..<h { putPixel(w / 2, y, r: 40, g: 40, b: 40) }
            for f in 0..<windowFrames {
                let l = Double(sampleAt(startFrame + f, channel: 0))
                let r = Double(sampleAt(startFrame + f, channel: ch > 1 ? 1 : 0))
                let px: Int
                let py: Int
                if mode == "lissajous_xy" {
                    px = Int((cx + l * scaleX).rounded())
                    py = Int((cy - r * scaleY).rounded())
                } else {
                    // Rotated 45-degree Lissajous / Polar (Mid vertical, Side horizontal)
                    let mid = (l + r) * 0.70710678
                    let side = (l - r) * 0.70710678
                    px = Int((cx + side * scaleX).rounded())
                    py = Int((cy - mid * scaleY).rounded())
                }
                putPixel(px, py, r: 60, g: 245, b: 140)
            }

        case .showfreqs(let mode):
            let fftN = 512
            var mono = [Float](repeating: 0, count: fftN)
            for f in 0..<min(fftN, windowFrames) {
                var sum: Float = 0
                for c in 0..<ch { sum += sampleAt(startFrame + f, channel: c) }
                mono[f] = sum / Float(ch)
            }
            let mags = computeFFTWindowMagnitudes(mono)
            guard !mags.isEmpty else { break }
            for x in 0..<w {
                let bin = min(mags.count - 1, (x * mags.count) / max(1, w))
                let db = max(0.0, min(1.0, (20.0 * log10(Double(mags[bin]) + 1e-5) + 80.0) / 80.0))
                let barH = Int((db * Double(h - 1)).rounded())
                if mode == "dot" {
                    putPixel(x, (h - 1) - barH, r: 255, g: 200, b: 60)
                } else {
                    for y in ((h - 1) - barH)..<h {
                        let frac = Double(h - 1 - y) / Double(max(1, h - 1))
                        putPixel(
                            x, y,
                            r: clampU8(255.0 * frac),
                            g: clampU8(220.0 * (1.0 - abs(frac - 0.5))),
                            b: clampU8(255.0 * (1.0 - frac)))
                    }
                }
            }

        case .showcqt(let baseFreq, let endFreq):
            let fftN = 1024
            var mono = [Float](repeating: 0, count: fftN)
            for f in 0..<min(fftN, windowFrames) {
                mono[f] = sampleAt(startFrame + f, channel: 0)
            }
            let mags = computeFFTWindowMagnitudes(mono)
            guard !mags.isEmpty else { break }
            let f0 = max(20.0, baseFreq)
            let f1 = max(f0 * 2.0, min(Double(sampleRate) * 0.49, endFreq))
            let ratio = log2(f1 / f0)
            for x in 0..<w {
                let freq = f0 * pow(2.0, ratio * Double(x) / Double(max(1, w - 1)))
                let bin = min(mags.count - 1, max(0, Int((freq * Double(fftN) / Double(sampleRate)).rounded())))
                let mag = min(1.0, sqrt(Double(mags[bin])) * 4.0)
                let barH = Int((mag * Double(h - 1)).rounded())
                for y in ((h - 1) - barH)..<h {
                    putPixel(
                        x, y,
                        r: clampU8(mag * 255.0),
                        g: clampU8(mag * 180.0 + 40.0),
                        b: clampU8((1.0 - mag) * 200.0 + 55.0))
                }
            }

        case .showcwt:
            // Morlet wavelet scalogram across log-spaced scales
            let nTime = min(128, windowFrames)
            var mono = [Float](repeating: 0, count: nTime)
            for f in 0..<nTime { mono[f] = sampleAt(startFrame + f, channel: 0) }
            for y in 0..<h {
                let scale = 2.0 * pow(Double(max(4, nTime / 2)) / 2.0, Double(y) / Double(max(1, h - 1)))
                let omega0 = 6.0
                for x in 0..<w {
                    let center = Double(x) * Double(max(1, nTime - 1)) / Double(max(1, w - 1))
                    var re = 0.0
                    var im = 0.0
                    let rWin = max(2, min(nTime / 2, Int((scale * 2.0).rounded())))
                    let i0 = max(0, Int(center) - rWin)
                    let i1 = min(nTime - 1, Int(center) + rWin)
                    for t in i0...i1 {
                        let u = (Double(t) - center) / scale
                        let env = exp(-0.5 * u * u)
                        let s = Double(mono[t]) * env
                        re += s * cos(omega0 * u)
                        im += s * sin(omega0 * u)
                    }
                    let mag = min(1.0, sqrt(re * re + im * im) / max(1.0, sqrt(scale) * 2.0))
                    putPixel(
                        x, y,
                        r: clampU8(mag * 255.0),
                        g: clampU8(pow(mag, 0.7) * 200.0),
                        b: clampU8(mag * 120.0 + 40.0))
                }
            }

        case .ahistogram:
            var bins = [Int](repeating: 0, count: w)
            for f in 0..<windowFrames {
                let v = Double(sampleAt(startFrame + f, channel: 0))
                let b = max(0, min(w - 1, Int(((v + 1.0) * 0.5 * Double(w - 1)).rounded())))
                bins[b] += 1
            }
            let peak = max(1, bins.max() ?? 1)
            for x in 0..<w {
                let barH = (bins[x] * (h - 1)) / peak
                for y in ((h - 1) - barH)..<h {
                    putPixel(x, y, r: 80, g: 200, b: 255)
                }
            }

        case .abitscope:
            var bitHits = [Int](repeating: 0, count: 16)
            for f in 0..<windowFrames {
                let s16 = Int32(max(-32768.0, min(32767.0, Double(sampleAt(startFrame + f, channel: 0)) * 32767.0)))
                let u16 = UInt16(bitPattern: Int16(s16))
                for b in 0..<16 where (u16 & (1 << b)) != 0 {
                    bitHits[b] += 1
                }
            }
            let colW = max(1, w / 16)
            for b in 0..<16 {
                let frac = Double(bitHits[b]) / Double(max(1, windowFrames))
                let barH = Int((frac * Double(h - 1)).rounded())
                for dx in 0..<colW {
                    let x = b * colW + dx
                    for y in ((h - 1) - barH)..<h {
                        putPixel(x, y, r: 100, g: 240, b: 120)
                    }
                }
            }

        case .showspatial:
            let cx = Double(w) * 0.5
            let cy = Double(h) * 0.5
            for f in 0..<windowFrames {
                let l = Double(sampleAt(startFrame + f, channel: 0))
                let r = Double(sampleAt(startFrame + f, channel: ch > 1 ? 1 : 0))
                let denom = abs(l) + abs(r) + 1e-6
                let pan = (r - l) / denom  // -1 left .. +1 right
                let corr = (l * r >= 0) ? 1.0 : -1.0
                let energy = min(1.0, sqrt(l * l + r * r))
                let px = Int((cx + pan * cx * 0.9).rounded())
                let py = Int((cy - corr * energy * cy * 0.9).rounded())
                putPixel(px, py, r: 255, g: 140, b: 60)
            }

        case .a3dscope:
            let ribbons = 8
            for rIdx in 0..<ribbons {
                let depth = Double(rIdx) / Double(max(1, ribbons - 1))
                let yCenter = Double(h) * (0.2 + 0.65 * depth)
                let amp = Double(h) * 0.18 * (0.4 + 0.6 * depth)
                let sliceStart = max(0, startFrame - rIdx * (stepFrames / 2))
                for x in 0..<w {
                    let f = sliceStart + (x * min(256, windowFrames)) / max(1, w)
                    let s = Double(sampleAt(f, channel: 0))
                    let y = Int((yCenter - s * amp).rounded())
                    putPixel(
                        x, y,
                        r: clampU8(80.0 + 175.0 * depth),
                        g: clampU8(220.0 * depth + 35.0),
                        b: clampU8(255.0 - 120.0 * depth))
                }
            }

        case .adrawgraph, .agraphmonitor:
            for x in 0..<w {
                let f0 = (x * max(1, totalFrames)) / max(1, w)
                let f1 = min(totalFrames, f0 + max(1, totalFrames / max(1, w)))
                var peak: Float = 0
                for f in f0..<f1 {
                    peak = max(peak, abs(sampleAt(f, channel: 0)))
                }
                let y = max(0, min(h - 1, (h - 1) - Int((Double(min(1.0, peak)) * Double(h - 1)).rounded())))
                putPixel(x, y, r: 90, g: 245, b: 190)
                if y + 1 < h { putPixel(x, y + 1, r: 40, g: 160, b: 120) }
            }
        }

        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - `A->A` Advanced Audio DSP

    /// Dynamic Equalizer: measures band energy with a bandpass biquad and dynamically modulates gain.
    public static func applyDynamicEqualizer(
        samples: inout [Float],
        sampleRate: Double,
        channels: Int,
        dfreq: Double,
        dqfactor: Double,
        tfreq: Double,
        tqfactor: Double,
        threshold: Double,
        ratio: Double
    ) {
        let ch = max(1, channels)
        let frames = samples.count / ch
        guard frames > 0 else { return }

        // Design sidechain bandpass detector coefficients
        let wD = 2.0 * .pi * min(dfreq, sampleRate * 0.45) / sampleRate
        let alphaD = sin(wD) / (2.0 * max(0.1, dqfactor))
        let a0D = 1.0 + alphaD
        let bpCoeffs = [alphaD / a0D, 0.0, -alphaD / a0D, (-2.0 * cos(wD)) / a0D, (1.0 - alphaD) / a0D]
        var detected = samples
        if var bq = vDSP.Biquad(
            coefficients: bpCoeffs, channelCount: vDSP_Length(ch), sectionCount: 1, ofType: Float.self)
        {
            detected = bq.apply(input: samples)
        }

        // Measure smoothed band RMS envelope and compute target dynamic EQ gain
        var bandRMS: Float = 0
        vDSP_rmsqv(detected, 1, &bandRMS, vDSP_Length(detected.count))
        let thr = max(1e-4, threshold)
        let over = Double(bandRMS) / thr
        let gainDB: Double
        if over > 1.0 {
            let excessDB = 20.0 * log10(over)
            gainDB = -excessDB * (1.0 - 1.0 / max(1.0, ratio))
        } else {
            gainDB = 0.0
        }
        guard abs(gainDB) > 0.05 else { return }

        // Apply peaking EQ at target frequency
        let wT = 2.0 * .pi * min(tfreq, sampleRate * 0.45) / sampleRate
        let alphaT = sin(wT) / (2.0 * max(0.1, tqfactor))
        let amp = pow(10.0, gainDB / 40.0)
        let a0 = 1.0 + alphaT / amp
        let eqCoeffs = [
            (1.0 + alphaT * amp) / a0,
            (-2.0 * cos(wT)) / a0,
            (1.0 - alphaT * amp) / a0,
            (-2.0 * cos(wT)) / a0,
            (1.0 - alphaT / amp) / a0,
        ]
        if var eq = vDSP.Biquad(
            coefficients: eqCoeffs, channelCount: vDSP_Length(ch), sectionCount: 1, ofType: Float.self)
        {
            samples = eq.apply(input: samples)
        }
    }

    /// Frequency-domain STFT expression filter (`afftfilt`) using vDSP radix-2 FFT overlap-add.
    public static func applyAFFTFilter(
        samples: inout [Float],
        sampleRate: Double,
        channels: Int,
        realExpr: FilterExpr,
        imagExpr: FilterExpr?,
        windowSize: Int = 512
    ) {
        let ch = max(1, channels)
        let frames = samples.count / ch
        guard frames >= 16 else { return }

        var fftN = 64
        while fftN < min(windowSize, frames) && fftN < 4096 { fftN <<= 1 }
        let hop = fftN / 2
        let half = fftN / 2
        let log2n = vDSP_Length(Int(round(log2(Double(fftN)))))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return }
        defer { vDSP_destroy_fftsetup(setup) }

        var hann = [Float](repeating: 0, count: fftN)
        vDSP_hann_window(&hann, vDSP_Length(fftN), Int32(vDSP_HANN_NORM))

        var output = [Float](repeating: 0, count: samples.count)
        var norm = [Float](repeating: 0, count: frames)

        for c in 0..<ch {
            var pos = 0
            while pos < frames {
                var frameBuf = [Float](repeating: 0, count: fftN)
                for i in 0..<fftN where pos + i < frames {
                    frameBuf[i] = samples[(pos + i) * ch + c] * hann[i]
                }
                var real = [Float](repeating: 0, count: half)
                var imag = [Float](repeating: 0, count: half)
                frameBuf.withUnsafeBufferPointer { fPtr in
                    real.withUnsafeMutableBufferPointer { rPtr in
                        imag.withUnsafeMutableBufferPointer { iPtr in
                            var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                            fPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                                vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(half))
                            }
                            vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                        }
                    }
                }
                for k in 0..<half {
                    let ctx = FilterExpr.Context(variables: [
                        "sr": sampleRate,
                        "b": Double(k),
                        "nb": Double(half),
                        "ch": Double(c),
                        "chs": Double(ch),
                        "real": Double(real[k]),
                        "imag": Double(imag[k]),
                    ])
                    let newRe = Float(realExpr.evaluate(in: ctx))
                    let newIm = imagExpr.map { Float($0.evaluate(in: ctx)) } ?? imag[k]
                    real[k] = newRe
                    imag[k] = newIm
                }
                var recon = [Float](repeating: 0, count: fftN)
                real.withUnsafeMutableBufferPointer { rPtr in
                    imag.withUnsafeMutableBufferPointer { iPtr in
                        var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))
                        recon.withUnsafeMutableBufferPointer { outPtr in
                            outPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                                vDSP_ztoc(&split, 1, cPtr, 2, vDSP_Length(half))
                            }
                        }
                    }
                }
                let scale = 1.0 / Float(2 * fftN)
                for i in 0..<fftN where pos + i < frames {
                    let w = hann[i]
                    output[(pos + i) * ch + c] += recon[i] * scale * w
                    if c == 0 { norm[pos + i] += w * w }
                }
                pos += hop
            }
        }
        for f in 0..<frames {
            let denom = max(norm[f], 1e-4)
            for c in 0..<ch {
                samples[f * ch + c] = output[f * ch + c] / denom
            }
        }
    }

    /// Wavelet audio denoiser (`afwtdn`) using multi-level 1D Haar DWT soft thresholding.
    public static func applyWaveletAudioDenoise(
        samples: inout [Float],
        channels: Int,
        sigma: Float,
        levels: Int = 3
    ) {
        let ch = max(1, channels)
        let frames = samples.count / ch
        guard frames >= 4 else { return }
        let thr = max(0.0, sigma)
        let maxLevels = max(1, min(6, levels))

        for c in 0..<ch {
            var buf = [Float](repeating: 0, count: frames)
            for f in 0..<frames { buf[f] = samples[f * ch + c] }
            var lengths: [Int] = []
            var curLen = frames
            for _ in 0..<maxLevels {
                if curLen < 2 { break }
                let half = curLen / 2
                lengths.append(curLen)
                var tmp = buf
                for i in 0..<half {
                    let a = buf[i * 2]
                    let b = buf[i * 2 + 1]
                    tmp[i] = (a + b) * 0.70710678
                    let d = (a - b) * 0.70710678
                    let ad = abs(d)
                    tmp[half + i] = ad <= thr ? 0 : (d > 0 ? d - thr : d + thr)
                }
                buf = tmp
                curLen = half
            }
            for len in lengths.reversed() {
                let half = len / 2
                var tmp = buf
                for i in 0..<half {
                    let a = buf[i]
                    let d = buf[half + i]
                    tmp[i * 2] = (a + d) * 0.70710678
                    tmp[i * 2 + 1] = (a - d) * 0.70710678
                }
                buf = tmp
            }
            for f in 0..<frames { samples[f * ch + c] = buf[f] }
        }
    }

    /// Arbitrary Direct-Form I IIR filter (`aiir`).
    public static func applyAIIR(
        samples: inout [Float],
        channels: Int,
        bCoeffs: [Double],
        aCoeffs: [Double]
    ) {
        let ch = max(1, channels)
        let frames = samples.count / ch
        guard frames > 0, !bCoeffs.isEmpty else { return }
        let a0 = (aCoeffs.first ?? 1.0)
        let normA0 = abs(a0) > 1e-12 ? a0 : 1.0
        let nb = bCoeffs.map { $0 / normA0 }
        let na = aCoeffs.map { $0 / normA0 }

        var out = [Float](repeating: 0, count: samples.count)
        for c in 0..<ch {
            var xHist = [Double](repeating: 0, count: nb.count)
            var yHist = [Double](repeating: 0, count: max(1, na.count))
            for f in 0..<frames {
                let x0 = Double(samples[f * ch + c])
                for k in stride(from: nb.count - 1, through: 1, by: -1) { xHist[k] = xHist[k - 1] }
                xHist[0] = x0
                var y = 0.0
                for k in 0..<nb.count { y += nb[k] * xHist[k] }
                for k in 1..<na.count { y -= na[k] * yHist[k - 1] }
                for k in stride(from: yHist.count - 1, through: 1, by: -1) { yHist[k] = yHist[k - 1] }
                yHist[0] = y
                out[f * ch + c] = Float(max(-10.0, min(10.0, y)))
            }
        }
        samples = out
    }

    /// Multi-band parametric equalizer (`anequalizer`) backed by `vDSP.Biquad`.
    public static func applyANEqualizer(
        samples: inout [Float],
        sampleRate: Double,
        channels: Int,
        bands: [(freqHz: Double, widthHz: Double, gainDB: Double)]
    ) {
        let ch = max(1, channels)
        guard !samples.isEmpty else { return }
        for band in bands where abs(band.gainDB) > 1e-3 {
            let f = max(10.0, min(sampleRate * 0.45, band.freqHz))
            let q = max(0.1, f / max(1.0, band.widthHz))
            let w0 = 2.0 * .pi * f / sampleRate
            let alpha = sin(w0) / (2.0 * q)
            let amp = pow(10.0, band.gainDB / 40.0)
            let a0 = 1.0 + alpha / amp
            let coeffs = [
                (1.0 + alpha * amp) / a0,
                (-2.0 * cos(w0)) / a0,
                (1.0 - alpha * amp) / a0,
                (-2.0 * cos(w0)) / a0,
                (1.0 - alpha / amp) / a0,
            ]
            if var bq = vDSP.Biquad(
                coefficients: coeffs, channelCount: vDSP_Length(ch), sectionCount: 1, ofType: Float.self)
            {
                samples = bq.apply(input: samples)
            }
        }
    }

    // MARK: - `A->N`, `AA->A`, `N->A`, `|->A` Multi-Stream Audio DSP

    /// Linkwitz-Riley 4th-order multi-band crossover splitter (`acrossover`).
    public static func applyCrossover(
        samples: [Float],
        sampleRate: Double,
        channels: Int,
        splitFrequencies: [Double]
    ) -> [[Float]] {
        let ch = max(1, channels)
        let sortedSplits = splitFrequencies.filter { $0 > 20.0 && $0 < sampleRate * 0.48 }.sorted()
        guard !sortedSplits.isEmpty else { return [samples] }

        func butterworth2(input: [Float], freq: Double, highpass: Bool) -> [Float] {
            let w0 = 2.0 * .pi * freq / sampleRate
            let cosW = cos(w0)
            let alpha = sin(w0) / (2.0 * 0.70710678)
            let a0 = 1.0 + alpha
            let coeffs: [Double]
            if highpass {
                coeffs = [
                    (1.0 + cosW) / (2.0 * a0), -(1.0 + cosW) / a0, (1.0 + cosW) / (2.0 * a0),
                    (-2.0 * cosW) / a0, (1.0 - alpha) / a0,
                ]
            } else {
                coeffs = [
                    (1.0 - cosW) / (2.0 * a0), (1.0 - cosW) / a0, (1.0 - cosW) / (2.0 * a0),
                    (-2.0 * cosW) / a0, (1.0 - alpha) / a0,
                ]
            }
            // Cascade twice for Linkwitz-Riley 4th-order (24 dB/oct)
            var out = input
            for _ in 0..<2 {
                if var bq = vDSP.Biquad(
                    coefficients: coeffs, channelCount: vDSP_Length(ch), sectionCount: 1, ofType: Float.self)
                {
                    out = bq.apply(input: out)
                }
            }
            return out
        }

        var bands: [[Float]] = []
        var remainder = samples
        for split in sortedSplits {
            let low = butterworth2(input: remainder, freq: split, highpass: false)
            let high = butterworth2(input: remainder, freq: split, highpass: true)
            bands.append(low)
            remainder = high
        }
        bands.append(remainder)
        return bands
    }

    /// Normalized Least-Mean-Fourth (`anlmf`) adaptive filter (`AA->A`).
    public static func applyANLMF(
        primary: [Float],
        reference: [Float],
        order: Int = 32,
        mu: Float = 0.05,
        eps: Float = 1e-4
    ) -> [Float] {
        let n = min(primary.count, reference.count)
        guard n > 0 else { return primary }
        let m = max(1, min(128, order))
        var weights = [Float](repeating: 0, count: m)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var y: Float = 0
            var norm: Float = eps
            for k in 0..<m {
                let x = (i >= k) ? reference[i - k] : 0
                y += weights[k] * x
                norm += x * x
            }
            let e = primary[i] - y
            out[i] = e
            let e3 = max(-1.0, min(1.0, e * e * e))
            let step = mu * e3 / (norm * norm)
            for k in 0..<m {
                let x = (i >= k) ? reference[i - k] : 0
                weights[k] += step * x
            }
        }
        return out
    }

    /// Recursive Least Squares (`arls`) adaptive filter (`AA->A`).
    public static func applyARLS(
        primary: [Float],
        reference: [Float],
        order: Int = 16,
        lambda: Double = 0.995,
        delta: Double = 1.0
    ) -> [Float] {
        let n = min(primary.count, reference.count)
        guard n > 0 else { return primary }
        let m = max(1, min(32, order))
        var w = [Double](repeating: 0, count: m)
        var pMat = [Double](repeating: 0, count: m * m)
        for i in 0..<m { pMat[i * m + i] = delta }
        let invLam = 1.0 / max(0.8, min(1.0, lambda))
        var out = [Float](repeating: 0, count: n)

        for i in 0..<n {
            var x = [Double](repeating: 0, count: m)
            for k in 0..<m where i >= k { x[k] = Double(reference[i - k]) }

            // y = w^T x
            var y = 0.0
            for k in 0..<m { y += w[k] * x[k] }
            let e = Double(primary[i]) - y
            out[i] = Float(max(-10.0, min(10.0, e)))

            // Px = P * x
            var px = [Double](repeating: 0, count: m)
            var xPx = 0.0
            for r in 0..<m {
                var sum = 0.0
                for c in 0..<m { sum += pMat[r * m + c] * x[c] }
                px[r] = sum
                xPx += x[r] * sum
            }
            let denom = lambda + xPx
            guard abs(denom) > 1e-12 else { continue }
            var gain = [Double](repeating: 0, count: m)
            for r in 0..<m {
                gain[r] = px[r] / denom
                w[r] += gain[r] * e
            }
            // P = (P - gain * x^T * P) / lambda
            for r in 0..<m {
                for c in 0..<m {
                    pMat[r * m + c] = (pMat[r * m + c] - gain[r] * px[c]) * invLam
                }
            }
        }
        return out
    }

    /// Affine Projection (`aap`) adaptive filter (`AA->A`).
    public static func applyAAP(
        primary: [Float],
        reference: [Float],
        order: Int = 16,
        projection: Int = 2,
        mu: Float = 0.1,
        eps: Float = 1e-4
    ) -> [Float] {
        let n = min(primary.count, reference.count)
        guard n > 0 else { return primary }
        let m = max(1, min(64, order))
        let proj = max(1, min(4, projection))
        var w = [Float](repeating: 0, count: m)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var y0: Float = 0
            for k in 0..<m where i >= k { y0 += w[k] * reference[i - k] }
            out[i] = primary[i] - y0
            for p in 0..<proj where i >= p {
                let idx = i - p
                var yp: Float = 0
                var norm: Float = eps
                for k in 0..<m where idx >= k {
                    let xv = reference[idx - k]
                    yp += w[k] * xv
                    norm += xv * xv
                }
                let ep = primary[idx] - yp
                let step = (mu / Float(proj)) * ep / norm
                for k in 0..<m where idx >= k {
                    w[k] += step * reference[idx - k]
                }
            }
        }
        return out
    }

    /// Binaural headphone HRTF convolution (`headphone`) via `vDSP_conv`.
    public static func applyHeadphoneHRTF(
        main: [Float],
        hrtfStreams: [[Float]],
        channels: Int
    ) -> [Float] {
        let ch = max(1, channels)
        let frames = main.count / ch
        guard frames > 0 else { return main }
        let ir = hrtfStreams.first ?? [1.0, 0.35, -0.15, 0.08]
        let irLen = min(256, max(1, ir.count))
        var kernelL = [Float](repeating: 0, count: irLen)
        var kernelR = [Float](repeating: 0, count: irLen)
        for i in 0..<irLen {
            kernelL[i] = ir[i]
            kernelR[i] = (i + 1 < ir.count ? ir[i + 1] : ir[i]) * 0.95
        }

        var leftIn = [Float](repeating: 0, count: frames)
        var rightIn = [Float](repeating: 0, count: frames)
        for f in 0..<frames {
            leftIn[f] = main[f * ch]
            rightIn[f] = ch > 1 ? main[f * ch + 1] : leftIn[f]
        }

        func convolveSame(_ sig: [Float], _ k: [Float]) -> [Float] {
            let pad = k.count - 1
            let padded = [Float](repeating: 0, count: pad) + sig
            var revK = Array(k.reversed())
            var res = [Float](repeating: 0, count: sig.count)
            padded.withUnsafeBufferPointer { pPtr in
                revK.withUnsafeMutableBufferPointer { kPtr in
                    res.withUnsafeMutableBufferPointer { rPtr in
                        vDSP_conv(
                            pPtr.baseAddress!, 1,
                            kPtr.baseAddress!, 1,
                            rPtr.baseAddress!, 1,
                            vDSP_Length(sig.count),
                            vDSP_Length(k.count))
                    }
                }
            }
            return res
        }

        let outL = convolveSame(leftIn, kernelL)
        let outR = convolveSame(rightIn, kernelR)
        var out = [Float](repeating: 0, count: frames * 2)
        for f in 0..<frames {
            out[f * 2 + 0] = outL[f]
            out[f * 2 + 1] = outR[f]
        }
        return out
    }

    /// Generate FIR equalizer impulse response (`afireqsrc`) using windowed frequency sampling.
    public static func generateAFIREQSource(
        taps: Int,
        sampleRate: Int,
        gains: [(freqHz: Double, gainLinear: Double)]
    ) -> [Float] {
        let n = max(3, taps | 1)
        let half = n / 2
        let nyquist = Double(sampleRate) * 0.5
        let bins = 64
        var h = [Float](repeating: 0, count: n)
        for t in 0..<n {
            let m = Double(t - half)
            var acc = 0.0
            for b in 0..<bins {
                let freq = (Double(b) + 0.5) * nyquist / Double(bins)
                let gain = interpolateGain(freq: freq, table: gains)
                acc += gain * cos(.pi * (Double(b) + 0.5) * m / Double(bins))
            }
            let win = 0.54 - 0.46 * cos(2.0 * .pi * Double(t) / Double(max(1, n - 1)))
            h[t] = Float((acc / Double(bins)) * win)
        }
        return h
    }

    private static func interpolateGain(freq: Double, table: [(freqHz: Double, gainLinear: Double)]) -> Double {
        guard !table.isEmpty else { return 1.0 }
        let sorted = table.sorted { $0.freqHz < $1.freqHz }
        if freq <= sorted.first!.freqHz { return sorted.first!.gainLinear }
        if freq >= sorted.last!.freqHz { return sorted.last!.gainLinear }
        for i in 0..<(sorted.count - 1) {
            let a = sorted[i]
            let b = sorted[i + 1]
            if freq >= a.freqHz && freq <= b.freqHz {
                let t = (freq - a.freqHz) / max(1e-6, b.freqHz - a.freqHz)
                return a.gainLinear * (1.0 - t) + b.gainLinear * t
            }
        }
        return 1.0
    }
}
