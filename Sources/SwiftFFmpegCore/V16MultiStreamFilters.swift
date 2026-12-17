import Accelerate
import Foundation

/// Multi-stream video/audio compositing, Hald CLUT, masking, displacement, 2D FFT convolution,
/// HDR gainmap, VIF/SSIM360/Identity metrics, Guided Filter, BM3D, MPEG-7 signature, and
/// `spectrumsynth` (`VV->A`) implementations for v1.6.
public enum V16MultiStreamFilters {

    @inline(__always)
    private static func clampU8(_ v: Int) -> UInt8 {
        UInt8(max(0, min(255, v)))
    }

    @inline(__always)
    private static func clampU8(_ v: Double) -> UInt8 {
        UInt8(max(0, min(255, Int(v.rounded()))))
    }

    @inline(__always)
    private static func luma(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Double {
        0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
    }

    private static func resizedBGRA(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        width: Int,
        height: Int
    ) -> [UInt8] {
        if input.width == width && input.height == height {
            return V14CreatorFilters.extractPackedBGRA(input)
        }
        let scaled = vImage.PixelBuffer<vImage.Interleaved8x4>(width: width, height: height)
        input.scale(destination: scaled)
        return V14CreatorFilters.extractPackedBGRA(scaled)
    }

    // MARK: - 1. `haldclut` (3D Hald CLUT Color Grading Lookup, VV->V)

    public static func applyHaldCLUT(
        base: vImage.PixelBuffer<vImage.Interleaved8x4>,
        clut: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = base.width
        let h = base.height
        let cw = clut.width
        let ch = clut.height
        let clutBytes = V14CreatorFilters.extractPackedBGRA(clut)
        // Determine Hald CLUT level L where L^3 = width = height (e.g. L=2 -> 8x8, L=4 -> 64x64, L=8 -> 512x512)
        let side = min(cw, ch)
        var level = 2
        while (level + 1) * (level + 1) * (level + 1) <= side { level += 1 }
        let cubeSize = level * level
        guard cubeSize >= 2 else { return base }

        let src = V14CreatorFilters.extractPackedBGRA(base)
        var out = src
        let maxIdx = cubeSize - 1

        @inline(__always)
        func sampleCLUT(ri: Int, gi: Int, bi: Int) -> (Double, Double, Double) {
            let linear = ri + gi * cubeSize + bi * cubeSize * cubeSize
            let cx = min(cw - 1, linear % cw)
            let cy = min(ch - 1, linear / cw)
            let off = (cy * cw + cx) * 4
            return (Double(clutBytes[off + 0]), Double(clutBytes[off + 1]), Double(clutBytes[off + 2]))
        }

        for i in stride(from: 0, to: src.count, by: 4) {
            let bf = Double(src[i + 0]) / 255.0 * Double(maxIdx)
            let gf = Double(src[i + 1]) / 255.0 * Double(maxIdx)
            let rf = Double(src[i + 2]) / 255.0 * Double(maxIdx)
            let r0 = min(maxIdx, max(0, Int(rf)))
            let g0 = min(maxIdx, max(0, Int(gf)))
            let b0 = min(maxIdx, max(0, Int(bf)))
            let r1 = min(maxIdx, r0 + 1)
            let g1 = min(maxIdx, g0 + 1)
            let b1 = min(maxIdx, b0 + 1)
            let dr = rf - Double(r0)
            let dg = gf - Double(g0)
            let db = bf - Double(b0)

            let c000 = sampleCLUT(ri: r0, gi: g0, bi: b0)
            let c100 = sampleCLUT(ri: r1, gi: g0, bi: b0)
            let c010 = sampleCLUT(ri: r0, gi: g1, bi: b0)
            let c110 = sampleCLUT(ri: r1, gi: g1, bi: b0)
            let c001 = sampleCLUT(ri: r0, gi: g0, bi: b1)
            let c101 = sampleCLUT(ri: r1, gi: g0, bi: b1)
            let c011 = sampleCLUT(ri: r0, gi: g1, bi: b1)
            let c111 = sampleCLUT(ri: r1, gi: g1, bi: b1)

            @inline(__always)
            func tri(_ k: KeyPath<(Double, Double, Double), Double>) -> UInt8 {
                let c00 = c000[keyPath: k] * (1 - dr) + c100[keyPath: k] * dr
                let c10 = c010[keyPath: k] * (1 - dr) + c110[keyPath: k] * dr
                let c01 = c001[keyPath: k] * (1 - dr) + c101[keyPath: k] * dr
                let c11 = c011[keyPath: k] * (1 - dr) + c111[keyPath: k] * dr
                let c0 = c00 * (1 - dg) + c10 * dg
                let c1 = c01 * (1 - dg) + c11 * dg
                return clampU8(c0 * (1 - db) + c1 * db)
            }
            out[i + 0] = tri(\.0)
            out[i + 1] = tri(\.1)
            out[i + 2] = tri(\.2)
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 2–7. `lut2`, `multiply`, `maskedthreshold`, `midequalizer`, `hysteresis`, `gainmap`

    public static func applyLUT2(
        first: vImage.PixelBuffer<vImage.Interleaved8x4>,
        second: vImage.PixelBuffer<vImage.Interleaved8x4>,
        expr: FilterExpr
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = first.width
        let h = first.height
        let a = V14CreatorFilters.extractPackedBGRA(first)
        let b = resizedBGRA(second, width: w, height: h)
        var out = a
        for i in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 {
                let ctx = FilterExpr.Context(variables: ["x": Double(a[i + c]), "y": Double(b[i + c])])
                out[i + c] = clampU8(expr.evaluate(in: ctx))
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyMultiply(
        first: vImage.PixelBuffer<vImage.Interleaved8x4>,
        second: vImage.PixelBuffer<vImage.Interleaved8x4>,
        scale: Double = 1.0,
        offset: Double = 0.5
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = first.width
        let h = first.height
        let a = V14CreatorFilters.extractPackedBGRA(first)
        let b = resizedBGRA(second, width: w, height: h)
        var out = a
        for i in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 {
                let va = Double(a[i + c]) / 255.0
                let vb = Double(b[i + c]) / 255.0
                let res = va * ((vb - offset) * scale + 1.0)
                out[i + c] = clampU8(res * 255.0)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyMaskedThreshold(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        reference: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: Int = 1
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let a = V14CreatorFilters.extractPackedBGRA(source)
        let b = resizedBGRA(reference, width: w, height: h)
        var out = a
        for i in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 {
                if abs(Int(a[i + c]) - Int(b[i + c])) <= threshold {
                    out[i + c] = b[i + c]
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyMidEqualizer(
        first: vImage.PixelBuffer<vImage.Interleaved8x4>,
        second: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = first.width
        let h = first.height
        let a = V14CreatorFilters.extractPackedBGRA(first)
        let b = resizedBGRA(second, width: w, height: h)
        return V16CreatorVideoFilters.applyMidEqualizerPair(cur: a, ref: b, width: w, height: h)
    }

    public static func applyHysteresis(
        base: vImage.PixelBuffer<vImage.Interleaved8x4>,
        alt: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: UInt8 = 128
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = base.width
        let h = base.height
        let a = V14CreatorFilters.extractPackedBGRA(base)
        let b = resizedBGRA(alt, width: w, height: h)
        var visited = [Bool](repeating: false, count: w * h)
        var queue: [(Int, Int)] = []

        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                if luma(a[p * 4 + 2], a[p * 4 + 1], a[p * 4]) >= Double(threshold) {
                    visited[p] = true
                    queue.append((x, y))
                }
            }
        }
        var head = 0
        while head < queue.count {
            let (x, y) = queue[head]
            head += 1
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                let p = ny * w + nx
                if !visited[p], luma(b[p * 4 + 2], b[p * 4 + 1], b[p * 4]) >= Double(threshold) {
                    visited[p] = true
                    queue.append((nx, ny))
                }
            }
        }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for p in 0..<(w * h) {
            if visited[p] {
                out[p * 4 + 0] = b[p * 4 + 0]
                out[p * 4 + 1] = b[p * 4 + 1]
                out[p * 4 + 2] = b[p * 4 + 2]
            }
            out[p * 4 + 3] = 255
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    /// ISO 21496-1 / Apple HDR gain map generator from SDR base + HDR alternate streams (`gainmap`).
    public static func applyGainMap(
        base: vImage.PixelBuffer<vImage.Interleaved8x4>,
        alternate: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = base.width
        let h = base.height
        let sdr = V14CreatorFilters.extractPackedBGRA(base)
        let hdr = resizedBGRA(alternate, width: w, height: h)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        let eps = 1.0 / 64.0
        for i in stride(from: 0, to: sdr.count, by: 4) {
            for c in 0..<3 {
                let s = Double(sdr[i + c]) / 255.0
                let a = Double(hdr[i + c]) / 255.0
                // Log2 ratio mapped from [-2, +2] stops into [0, 255]
                let ratio = log2((a + eps) / (s + eps))
                let norm = max(0.0, min(1.0, (ratio + 2.0) / 4.0))
                out[i + c] = clampU8(norm * 255.0)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 8–12. `convolve`, `deconvolve`, `xcorrelate`, `varblur`, `morpho`, `framepack`

    public static func applyDual2DFFT(
        first: vImage.PixelBuffer<vImage.Interleaved8x4>,
        second: vImage.PixelBuffer<vImage.Interleaved8x4>,
        mode: String
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = first.width
        let h = first.height
        var fw = 2
        while fw < w { fw <<= 1 }
        var fh = 2
        while fh < h { fh <<= 1 }
        let log2W = vDSP_Length(Int(round(log2(Double(fw)))))
        let log2H = vDSP_Length(Int(round(log2(Double(fh)))))
        guard let setup = vDSP_create_fftsetup(max(log2W, log2H), FFTRadix(kFFTRadix2)) else {
            return first
        }
        defer { vDSP_destroy_fftsetup(setup) }

        let a = V14CreatorFilters.extractPackedBGRA(first)
        let b = resizedBGRA(second, width: w, height: h)
        var out = a
        let count = fw * fh
        let invScale = 1.0 / Float(count)

        for c in 0..<3 {
            var rA = [Float](repeating: 0, count: count)
            var iA = [Float](repeating: 0, count: count)
            var rB = [Float](repeating: 0, count: count)
            var iB = [Float](repeating: 0, count: count)
            var sumB: Float = 0
            for y in 0..<h {
                for x in 0..<w {
                    rA[y * fw + x] = Float(a[(y * w + x) * 4 + c])
                    let vb = Float(b[(y * w + x) * 4 + c])
                    rB[y * fw + x] = vb
                    sumB += vb
                }
            }
            if mode != "xcorrelate", sumB > 1e-6 {
                let norm = 1.0 / sumB
                for k in 0..<count { rB[k] *= norm }
            }
            V16CreatorVideoFilters.fft2DInPlace(
                setup: setup, real: &rA, imag: &iA, fw: fw, fh: fh,
                log2W: log2W, log2H: log2H, direction: FFTDirection(kFFTDirection_Forward))
            V16CreatorVideoFilters.fft2DInPlace(
                setup: setup, real: &rB, imag: &iB, fw: fw, fh: fh,
                log2W: log2W, log2H: log2H, direction: FFTDirection(kFFTDirection_Forward))

            for k in 0..<count {
                let ar = rA[k]
                let ai = iA[k]
                let br = rB[k]
                let bi = iB[k]
                switch mode {
                case "deconvolve":
                    let denom = br * br + bi * bi + 1e-3
                    rA[k] = (ar * br + ai * bi) / denom
                    iA[k] = (ai * br - ar * bi) / denom
                case "xcorrelate":
                    rA[k] = (ar * br + ai * bi) / Float(max(1, count))
                    iA[k] = (ai * br - ar * bi) / Float(max(1, count))
                default:  // convolve
                    rA[k] = ar * br - ai * bi
                    iA[k] = ar * bi + ai * br
                }
            }
            V16CreatorVideoFilters.fft2DInPlace(
                setup: setup, real: &rA, imag: &iA, fw: fw, fh: fh,
                log2W: log2W, log2H: log2H, direction: FFTDirection(kFFTDirection_Inverse))
            for y in 0..<h {
                for x in 0..<w {
                    out[(y * w + x) * 4 + c] = clampU8(Double(rA[y * fw + x] * invScale))
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyVarBlur(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        radiusMap: vImage.PixelBuffer<vImage.Interleaved8x4>,
        minR: Int = 0,
        maxR: Int = 4
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let src = V14CreatorFilters.extractPackedBGRA(source)
        let rmap = resizedBGRA(radiusMap, width: w, height: h)
        var out = src
        let lo = max(0, minR)
        let hi = max(lo, min(6, maxR))

        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                let frac = luma(rmap[p + 2], rmap[p + 1], rmap[p]) / 255.0
                let rad = lo + Int((frac * Double(hi - lo)).rounded())
                if rad <= 0 { continue }
                var sumB = 0
                var sumG = 0
                var sumR = 0
                var cnt = 0
                for dy in -rad...rad {
                    let ny = max(0, min(h - 1, y + dy))
                    for dx in -rad...rad {
                        let nx = max(0, min(w - 1, x + dx))
                        let nIdx = (ny * w + nx) * 4
                        sumB += Int(src[nIdx + 0])
                        sumG += Int(src[nIdx + 1])
                        sumR += Int(src[nIdx + 2])
                        cnt += 1
                    }
                }
                out[p + 0] = UInt8(sumB / max(1, cnt))
                out[p + 1] = UInt8(sumG / max(1, cnt))
                out[p + 2] = UInt8(sumR / max(1, cnt))
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyMorpho(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        structure: vImage.PixelBuffer<vImage.Interleaved8x4>,
        mode: String = "erode"
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let src = V14CreatorFilters.extractPackedBGRA(source)
        let seBytes = V14CreatorFilters.extractPackedBGRA(structure)
        let sw = min(5, max(1, structure.width))
        let sh = min(5, max(1, structure.height))
        var offsets: [(Int, Int)] = []
        for sy in 0..<sh {
            for sx in 0..<sw {
                let off = (sy * structure.width + sx) * 4
                if luma(seBytes[off + 2], seBytes[off + 1], seBytes[off]) > 16.0 {
                    offsets.append((sx - sw / 2, sy - sh / 2))
                }
            }
        }
        if offsets.isEmpty {
            offsets = [(-1, 0), (1, 0), (0, -1), (0, 1), (0, 0)]
        }

        func morphPass(_ inputBytes: [UInt8], dilate: Bool) -> [UInt8] {
            var res = inputBytes
            for y in 0..<h {
                for x in 0..<w {
                    var bVal: UInt8 = dilate ? 0 : 255
                    var gVal: UInt8 = dilate ? 0 : 255
                    var rVal: UInt8 = dilate ? 0 : 255
                    for (dx, dy) in offsets {
                        let nx = max(0, min(w - 1, x + dx))
                        let ny = max(0, min(h - 1, y + dy))
                        let nIdx = (ny * w + nx) * 4
                        if dilate {
                            bVal = max(bVal, inputBytes[nIdx + 0])
                            gVal = max(gVal, inputBytes[nIdx + 1])
                            rVal = max(rVal, inputBytes[nIdx + 2])
                        } else {
                            bVal = min(bVal, inputBytes[nIdx + 0])
                            gVal = min(gVal, inputBytes[nIdx + 1])
                            rVal = min(rVal, inputBytes[nIdx + 2])
                        }
                    }
                    let idx = (y * w + x) * 4
                    res[idx + 0] = bVal
                    res[idx + 1] = gVal
                    res[idx + 2] = rVal
                }
            }
            return res
        }

        let result: [UInt8]
        switch mode.lowercased() {
        case "dilate": result = morphPass(src, dilate: true)
        case "open": result = morphPass(morphPass(src, dilate: false), dilate: true)
        case "close": result = morphPass(morphPass(src, dilate: true), dilate: false)
        case "gradient":
            let d = morphPass(src, dilate: true)
            let e = morphPass(src, dilate: false)
            result = zip(d, e).map { a, b in a >= b ? a - b : 0 }
        default: result = morphPass(src, dilate: false)
        }
        return V14CreatorFilters.makePixelBufferBGRA(result, width: w, height: h)
    }

    public static func applyFramePack(
        left: vImage.PixelBuffer<vImage.Interleaved8x4>,
        right: vImage.PixelBuffer<vImage.Interleaved8x4>,
        format: String = "sbs"
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = left.width
        let h = left.height
        let lBytes = V14CreatorFilters.extractPackedBGRA(left)
        let rBytes = resizedBGRA(right, width: w, height: h)
        if format.lowercased() == "tab" {
            let outH = h * 2
            var out = [UInt8](repeating: 0, count: w * outH * 4)
            let halfCount = w * h * 4
            for i in 0..<halfCount {
                out[i] = lBytes[i]
                out[halfCount + i] = rBytes[i]
            }
            return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: outH)
        }
        // Default: Side-by-Side (sbs)
        let outW = w * 2
        var out = [UInt8](repeating: 0, count: outW * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let sIdx = (y * w + x) * 4
                let lDst = (y * outW + x) * 4
                let rDst = (y * outW + w + x) * 4
                for c in 0..<4 {
                    out[lDst + c] = lBytes[sIdx + c]
                    out[rDst + c] = rBytes[sIdx + c]
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: outW, height: h)
    }

    // MARK: - 13–15. Quality Metrics: `identity`, `vif`, `ssim360`

    public static func computeIdentity(
        first: vImage.PixelBuffer<vImage.Interleaved8x4>,
        second: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> Double {
        let w = first.width
        let h = first.height
        let a = V14CreatorFilters.extractPackedBGRA(first)
        let b = resizedBGRA(second, width: w, height: h)
        var sad = 0.0
        for i in stride(from: 0, to: a.count, by: 4) {
            sad += abs(Double(a[i + 0]) - Double(b[i + 0]))
            sad += abs(Double(a[i + 1]) - Double(b[i + 1]))
            sad += abs(Double(a[i + 2]) - Double(b[i + 2]))
        }
        let meanDiff = sad / Double(max(1, w * h * 3))
        return max(0.0, 1.0 - meanDiff / 255.0)
    }

    /// Visual Information Fidelity (VIF) quality metric across 4x4 patches.
    public static func computeVIF(
        reference: vImage.PixelBuffer<vImage.Interleaved8x4>,
        distorted: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> Double {
        let w = reference.width
        let h = reference.height
        let a = V14CreatorFilters.extractPackedBGRA(reference)
        let b = resizedBGRA(distorted, width: w, height: h)
        let sigmaNSq = 2.0
        var num = 0.0
        var den = 0.0
        let block = 4
        for by in stride(from: 0, to: h, by: block) {
            let ye = min(h, by + block)
            for bx in stride(from: 0, to: w, by: block) {
                let xe = min(w, bx + block)
                var mean1 = 0.0
                var mean2 = 0.0
                var cnt = 0.0
                for y in by..<ye {
                    for x in bx..<xe {
                        let i = (y * w + x) * 4
                        mean1 += luma(a[i + 2], a[i + 1], a[i])
                        mean2 += luma(b[i + 2], b[i + 1], b[i])
                        cnt += 1.0
                    }
                }
                mean1 /= max(1.0, cnt)
                mean2 /= max(1.0, cnt)
                var var1 = 0.0
                var var2 = 0.0
                var cov = 0.0
                for y in by..<ye {
                    for x in bx..<xe {
                        let i = (y * w + x) * 4
                        let d1 = luma(a[i + 2], a[i + 1], a[i]) - mean1
                        let d2 = luma(b[i + 2], b[i + 1], b[i]) - mean2
                        var1 += d1 * d1
                        var2 += d2 * d2
                        cov += d1 * d2
                    }
                }
                var1 /= max(1.0, cnt)
                var2 /= max(1.0, cnt)
                cov /= max(1.0, cnt)
                let g = var1 > 1e-6 ? max(0.0, cov / var1) : 0.0
                let svSq = max(0.0, var2 - g * cov)
                num += log2(1.0 + (g * g * var1) / (svSq + sigmaNSq))
                den += log2(1.0 + var1 / sigmaNSq)
            }
        }
        return den > 1e-9 ? min(1.0, max(0.0, num / den)) : 1.0
    }

    /// Latitude-weighted 360-degree equirectangular SSIM (`ssim360`).
    public static func computeSSIM360(
        first: vImage.PixelBuffer<vImage.Interleaved8x4>,
        second: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> Double {
        let w = first.width
        let h = first.height
        let a = V14CreatorFilters.extractPackedBGRA(first)
        let b = resizedBGRA(second, width: w, height: h)
        let c1 = (0.01 * 255.0) * (0.01 * 255.0)
        let c2 = (0.03 * 255.0) * (0.03 * 255.0)
        var weightedSSIM = 0.0
        var totalWeight = 0.0
        for y in 0..<h {
            // Equirectangular solid-angle latitude weight cos(theta)
            let lat = ((Double(y) + 0.5) / Double(h) - 0.5) * .pi
            let latW = max(1e-4, cos(lat))
            var m1 = 0.0
            var m2 = 0.0
            for x in 0..<w {
                let i = (y * w + x) * 4
                m1 += luma(a[i + 2], a[i + 1], a[i])
                m2 += luma(b[i + 2], b[i + 1], b[i])
            }
            m1 /= Double(max(1, w))
            m2 /= Double(max(1, w))
            var v1 = 0.0
            var v2 = 0.0
            var cov = 0.0
            for x in 0..<w {
                let i = (y * w + x) * 4
                let d1 = luma(a[i + 2], a[i + 1], a[i]) - m1
                let d2 = luma(b[i + 2], b[i + 1], b[i]) - m2
                v1 += d1 * d1
                v2 += d2 * d2
                cov += d1 * d2
            }
            v1 /= Double(max(1, w))
            v2 /= Double(max(1, w))
            cov /= Double(max(1, w))
            let ssim = ((2 * m1 * m2 + c1) * (2 * cov + c2)) / ((m1 * m1 + m2 * m2 + c1) * (v1 + v2 + c2))
            weightedSSIM += ssim * latW
            totalWeight += latW
        }
        return totalWeight > 0 ? weightedSSIM / totalWeight : 1.0
    }

    // MARK: - 16–22. Triple-Stream Ops (`VVV->V`)

    public static func applyMaskedMerge(
        base: vImage.PixelBuffer<vImage.Interleaved8x4>,
        overlay: vImage.PixelBuffer<vImage.Interleaved8x4>,
        mask: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = base.width
        let h = base.height
        let a = V14CreatorFilters.extractPackedBGRA(base)
        let b = resizedBGRA(overlay, width: w, height: h)
        let m = resizedBGRA(mask, width: w, height: h)
        var out = a
        for i in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 {
                let mv = Double(m[i + c]) / 255.0
                out[i + c] = clampU8(Double(a[i + c]) * (1.0 - mv) + Double(b[i + c]) * mv)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyMaskedClamp(
        base: vImage.PixelBuffer<vImage.Interleaved8x4>,
        dark: vImage.PixelBuffer<vImage.Interleaved8x4>,
        bright: vImage.PixelBuffer<vImage.Interleaved8x4>,
        undershoot: Int = 0,
        overshoot: Int = 0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = base.width
        let h = base.height
        let a = V14CreatorFilters.extractPackedBGRA(base)
        let d = resizedBGRA(dark, width: w, height: h)
        let b = resizedBGRA(bright, width: w, height: h)
        var out = a
        for i in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 {
                let lo = max(0, Int(d[i + c]) - undershoot)
                let hi = min(255, Int(b[i + c]) + overshoot)
                out[i + c] = clampU8(max(min(lo, hi), min(max(lo, hi), Int(a[i + c]))))
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyMaskedMinMax(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        f1: vImage.PixelBuffer<vImage.Interleaved8x4>,
        f2: vImage.PixelBuffer<vImage.Interleaved8x4>,
        pickMax: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let s = V14CreatorFilters.extractPackedBGRA(source)
        let a = resizedBGRA(f1, width: w, height: h)
        let b = resizedBGRA(f2, width: w, height: h)
        var out = s
        for i in stride(from: 0, to: s.count, by: 4) {
            for c in 0..<3 {
                let d1 = abs(Int(s[i + c]) - Int(a[i + c]))
                let d2 = abs(Int(s[i + c]) - Int(b[i + c]))
                if pickMax {
                    out[i + c] = d1 >= d2 ? a[i + c] : b[i + c]
                } else {
                    out[i + c] = d1 <= d2 ? a[i + c] : b[i + c]
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyDisplace(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        xMap: vImage.PixelBuffer<vImage.Interleaved8x4>,
        yMap: vImage.PixelBuffer<vImage.Interleaved8x4>,
        edgeMode: String = "smear"
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let s = V14CreatorFilters.extractPackedBGRA(source)
        let xm = resizedBGRA(xMap, width: w, height: h)
        let ym = resizedBGRA(yMap, width: w, height: h)
        var out = [UInt8](repeating: 0, count: s.count)
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let dx = Int(xm[idx + 1]) - 128
                let dy = Int(ym[idx + 1]) - 128
                var sx = x + dx
                var sy = y + dy
                switch edgeMode.lowercased() {
                case "wrap":
                    sx = ((sx % w) + w) % w
                    sy = ((sy % h) + h) % h
                case "blank":
                    if sx < 0 || sx >= w || sy < 0 || sy >= h {
                        out[idx + 3] = 255
                        continue
                    }
                default:  // smear
                    sx = max(0, min(w - 1, sx))
                    sy = max(0, min(h - 1, sy))
                }
                let sIdx = (sy * w + sx) * 4
                out[idx + 0] = s[sIdx + 0]
                out[idx + 1] = s[sIdx + 1]
                out[idx + 2] = s[sIdx + 2]
                out[idx + 3] = s[sIdx + 3]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyRemap(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        xMap: vImage.PixelBuffer<vImage.Interleaved8x4>,
        yMap: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let s = V14CreatorFilters.extractPackedBGRA(source)
        let xm = resizedBGRA(xMap, width: w, height: h)
        let ym = resizedBGRA(yMap, width: w, height: h)
        var out = [UInt8](repeating: 255, count: s.count)
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let sx = max(0, min(w - 1, (Int(xm[idx + 1]) * (w - 1)) / 255))
                let sy = max(0, min(h - 1, (Int(ym[idx + 1]) * (h - 1)) / 255))
                let sIdx = (sy * w + sx) * 4
                out[idx + 0] = s[sIdx + 0]
                out[idx + 1] = s[sIdx + 1]
                out[idx + 2] = s[sIdx + 2]
                out[idx + 3] = s[sIdx + 3]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyColorMap(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        srcPalette: vImage.PixelBuffer<vImage.Interleaved8x4>,
        dstPalette: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let s = V14CreatorFilters.extractPackedBGRA(source)
        let sp = V14CreatorFilters.extractPackedBGRA(srcPalette)
        let dp = V14CreatorFilters.extractPackedBGRA(dstPalette)
        let nKeys = min(64, min(sp.count / 4, dp.count / 4))
        guard nKeys > 0 else { return source }
        var out = s
        for i in stride(from: 0, to: s.count, by: 4) {
            let b = Double(s[i + 0])
            let g = Double(s[i + 1])
            let r = Double(s[i + 2])
            var wSum = 0.0
            var accB = 0.0
            var accG = 0.0
            var accR = 0.0
            for k in 0..<nKeys {
                let kOff = k * 4
                let db = b - Double(sp[kOff + 0])
                let dg = g - Double(sp[kOff + 1])
                let dr = r - Double(sp[kOff + 2])
                let dist2 = db * db + dg * dg + dr * dr
                let wt = 1.0 / (dist2 + 16.0)
                wSum += wt
                accB += Double(dp[kOff + 0]) * wt
                accG += Double(dp[kOff + 1]) * wt
                accR += Double(dp[kOff + 2]) * wt
            }
            out[i + 0] = clampU8(accB / max(1e-9, wSum))
            out[i + 1] = clampU8(accG / max(1e-9, wSum))
            out[i + 2] = clampU8(accR / max(1e-9, wSum))
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 23–28. N-Stream Video Filters (`mix`, `xmedian`, `guided`, `limitdiff`, `mergeplanes`, `bm3d`, `signature`)

    public static func applyMix(
        frames: [vImage.PixelBuffer<vImage.Interleaved8x4>],
        weights: [Double]
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        guard let first = frames.first else {
            return vImage.PixelBuffer<vImage.Interleaved8x4>(width: 1, height: 1)
        }
        let w = first.width
        let h = first.height
        let unpacked = frames.map { resizedBGRA($0, width: w, height: h) }
        let ws = (0..<frames.count).map { $0 < weights.count ? weights[$0] : 1.0 }
        let wSum = max(1e-9, ws.reduce(0.0, +))
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for i in stride(from: 0, to: out.count, by: 4) {
            for c in 0..<3 {
                var acc = 0.0
                for (k, buf) in unpacked.enumerated() {
                    acc += Double(buf[i + c]) * ws[k]
                }
                out[i + c] = clampU8(acc / wSum)
            }
            out[i + 3] = unpacked[0][i + 3]
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyXMedian(
        frames: [vImage.PixelBuffer<vImage.Interleaved8x4>],
        percentile: Double = 0.5
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        guard let first = frames.first else {
            return vImage.PixelBuffer<vImage.Interleaved8x4>(width: 1, height: 1)
        }
        let w = first.width
        let h = first.height
        let unpacked = frames.map { resizedBGRA($0, width: w, height: h) }
        let n = unpacked.count
        let rank = max(0, min(n - 1, Int((percentile * Double(n - 1)).rounded())))
        var out = unpacked[0]
        var scratch = [UInt8](repeating: 0, count: n)
        for i in stride(from: 0, to: out.count, by: 4) {
            for c in 0..<3 {
                for k in 0..<n { scratch[k] = unpacked[k][i + c] }
                scratch.sort()
                out[i + c] = scratch[rank]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    /// Edge-preserving Guided Image Filter (`guided`).
    public static func applyGuidedFilter(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        guide: vImage.PixelBuffer<vImage.Interleaved8x4>?,
        radius: Int = 3,
        eps: Double = 0.01
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let pBytes = V14CreatorFilters.extractPackedBGRA(source)
        let iBytes = guide.map { resizedBGRA($0, width: w, height: h) } ?? pBytes
        let r = max(1, min(6, radius))
        let epsScaled = max(1e-5, eps) * 255.0 * 255.0
        var out = pBytes

        for y in 0..<h {
            let y0 = max(0, y - r)
            let y1 = min(h - 1, y + r)
            for x in 0..<w {
                let x0 = max(0, x - r)
                let x1 = min(w - 1, x + r)
                let cnt = Double((y1 - y0 + 1) * (x1 - x0 + 1))
                let idx = (y * w + x) * 4
                for c in 0..<3 {
                    var meanI = 0.0
                    var meanP = 0.0
                    var meanII = 0.0
                    var meanIP = 0.0
                    for yy in y0...y1 {
                        for xx in x0...x1 {
                            let o = (yy * w + xx) * 4 + c
                            let iv = Double(iBytes[o])
                            let pv = Double(pBytes[o])
                            meanI += iv
                            meanP += pv
                            meanII += iv * iv
                            meanIP += iv * pv
                        }
                    }
                    meanI /= cnt
                    meanP /= cnt
                    let varI = (meanII / cnt) - meanI * meanI
                    let covIP = (meanIP / cnt) - meanI * meanP
                    let a = covIP / (varI + epsScaled)
                    let b = meanP - a * meanI
                    out[idx + c] = clampU8(a * Double(iBytes[idx + c]) + b)
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyLimitDiff(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        reference: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: Double = 4.0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = source.width
        let h = source.height
        let s = V14CreatorFilters.extractPackedBGRA(source)
        let r = resizedBGRA(reference, width: w, height: h)
        var out = s
        for i in stride(from: 0, to: s.count, by: 4) {
            for c in 0..<3 {
                let diff = Double(s[i + c]) - Double(r[i + c])
                let clamped = max(-threshold, min(threshold, diff))
                out[i + c] = clampU8(Double(r[i + c]) + clamped)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyMergePlanes(
        frames: [vImage.PixelBuffer<vImage.Interleaved8x4>]
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        guard let first = frames.first else {
            return vImage.PixelBuffer<vImage.Interleaved8x4>(width: 1, height: 1)
        }
        let w = first.width
        let h = first.height
        let unpacked = frames.map { resizedBGRA($0, width: w, height: h) }
        var out = [UInt8](repeating: 255, count: w * h * 4)
        let rSrc = unpacked[0]
        let gSrc = unpacked.count > 1 ? unpacked[1] : unpacked[0]
        let bSrc = unpacked.count > 2 ? unpacked[2] : gSrc
        let aSrc = unpacked.count > 3 ? unpacked[3] : nil
        for i in stride(from: 0, to: out.count, by: 4) {
            out[i + 2] = rSrc[i + 2]
            out[i + 1] = gSrc[i + 1]
            out[i + 0] = bSrc[i + 0]
            out[i + 3] = aSrc?[i + 3] ?? 255
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    /// Block-Matching 3D Collaborative DCT Denoiser (`bm3d`).
    public static func applyBM3D(
        source: vImage.PixelBuffer<vImage.Interleaved8x4>,
        sigma: Double = 3.0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        // Collaborative block-matched 8x8 DCT shrinkage + NLM aggregation
        let dctPass = V16CreatorVideoFilters.applyDCTDenoise(source, sigma: sigma, step: 4, softThreshold: true)
        return V16CreatorVideoFilters.applyNLMeans(
            dctPass, strength: max(0.5, sigma * 0.5), patchSize: 3, researchSize: 5)
    }

    /// MPEG-7 compact coarse video frame signature (`signature`).
    public static func computeVideoSignature(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        frameIndex: Int
    ) -> UInt64 {
        let thumb = vImage.PixelBuffer<vImage.Interleaved8x4>(width: 8, height: 8)
        input.scale(destination: thumb)
        let bytes = V14CreatorFilters.extractPackedBGRA(thumb)
        var lumas = [Double](repeating: 0, count: 64)
        var mean = 0.0
        for p in 0..<64 {
            let l = luma(bytes[p * 4 + 2], bytes[p * 4 + 1], bytes[p * 4])
            lumas[p] = l
            mean += l
        }
        mean /= 64.0
        var sig: UInt64 = 0
        for p in 0..<64 where lumas[p] >= mean {
            sig |= (1 << UInt64(p))
        }
        DiagnosticContext.current.emit(
            .info, String(format: "[signature] frame:%d sig:0x%016llX", frameIndex, sig))
        return sig
    }

    // MARK: - 29. `spectrumsynth` (Inverse FFT Audio Synthesis from Magnitude + Phase Video, VV->A)

    public static func synthesizeSpectrumToAudio(
        magnitudeFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>],
        phaseFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>],
        sampleRate: Int = 44_100
    ) -> [Float] {
        guard let first = magnitudeFrames.first else { return [] }
        let bins = first.height
        var fftN = 16
        while fftN < bins * 2 && fftN < 2048 { fftN <<= 1 }
        let half = fftN / 2
        let log2n = vDSP_Length(Int(round(log2(Double(fftN)))))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        var hann = [Float](repeating: 0, count: fftN)
        vDSP_hann_window(&hann, vDSP_Length(fftN), Int32(vDSP_HANN_NORM))
        let hop = fftN / 2

        var allColumns: [([Float], [Float])] = []
        for (idx, magBuf) in magnitudeFrames.enumerated() {
            let magBytes = V14CreatorFilters.extractPackedBGRA(magBuf)
            let phaseBuf = idx < phaseFrames.count ? phaseFrames[idx] : nil
            let phaseBytes = phaseBuf.map { resizedBGRA($0, width: magBuf.width, height: magBuf.height) }
            let w = magBuf.width
            let h = magBuf.height
            for x in 0..<w {
                var re = [Float](repeating: 0, count: half)
                var im = [Float](repeating: 0, count: half)
                for k in 0..<half {
                    let y = max(0, min(h - 1, (h - 1) - (k * h) / max(1, half)))
                    let off = (y * w + x) * 4
                    let mag = Float(luma(magBytes[off + 2], magBytes[off + 1], magBytes[off]) / 255.0)
                    let ph: Float
                    if let pb = phaseBytes {
                        ph = Float((luma(pb[off + 2], pb[off + 1], pb[off]) / 255.0) * 2.0 * .pi - .pi)
                    } else {
                        ph = 0
                    }
                    re[k] = mag * cos(ph)
                    im[k] = mag * sin(ph)
                }
                allColumns.append((re, im))
            }
        }
        guard !allColumns.isEmpty else { return [] }
        let totalSamples = (allColumns.count - 1) * hop + fftN
        var out = [Float](repeating: 0, count: totalSamples)
        var norm = [Float](repeating: 0, count: totalSamples)

        for (cIdx, (reIn, imIn)) in allColumns.enumerated() {
            var re = reIn
            var im = imIn
            var recon = [Float](repeating: 0, count: fftN)
            re.withUnsafeMutableBufferPointer { rPtr in
                im.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))
                    recon.withUnsafeMutableBufferPointer { oPtr in
                        oPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                            vDSP_ztoc(&split, 1, cPtr, 2, vDSP_Length(half))
                        }
                    }
                }
            }
            let base = cIdx * hop
            for i in 0..<fftN {
                out[base + i] += recon[i] * hann[i] / Float(fftN)
                norm[base + i] += hann[i] * hann[i]
            }
        }
        for i in 0..<totalSamples {
            out[i] = max(-1.0, min(1.0, out[i] / max(1e-4, norm[i])))
        }
        return out
    }
}
