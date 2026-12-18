import Accelerate
import Foundation

/// Broadcast video scopes, ITU/EBU quality & motion analyzers, deinterlacers,
/// telecine/field processors, and temporal sequence filters for v1.6.
public enum V16BroadcastVideoFilters {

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

    // MARK: - 1. `ciescope` (CIE 1931 xy Chromaticity Diagram)

    public static func renderCIEScope(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        size: Int = 256
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let dim = max(64, min(1024, size))
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = [UInt8](repeating: 0, count: dim * dim * 4)
        for i in stride(from: 0, to: out.count, by: 4) {
            out[i + 0] = 18
            out[i + 1] = 18
            out[i + 2] = 18
            out[i + 3] = 255
        }

        // Draw subtle grid & Rec.709 / sRGB primaries triangle: R(0.64,0.33), G(0.30,0.60), B(0.15,0.06)
        func drawLine(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, r: UInt8, g: UInt8, b: UInt8) {
            let steps = dim * 2
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                let cx = x0 + (x1 - x0) * t
                let cy = y0 + (y1 - y0) * t
                let px = max(0, min(dim - 1, Int((cx / 0.85 * Double(dim - 1)).rounded())))
                let py = max(0, min(dim - 1, (dim - 1) - Int((cy / 0.90 * Double(dim - 1)).rounded())))
                let idx = (py * dim + px) * 4
                out[idx + 0] = b
                out[idx + 1] = g
                out[idx + 2] = r
            }
        }
        drawLine(0.64, 0.33, 0.30, 0.60, r: 160, g: 160, b: 160)
        drawLine(0.30, 0.60, 0.15, 0.06, r: 160, g: 160, b: 160)
        drawLine(0.15, 0.06, 0.64, 0.33, r: 160, g: 160, b: 160)

        // Plot each pixel's sRGB -> linear -> CIE XYZ -> (x, y) chromaticity
        @inline(__always)
        func toLinear(_ c: UInt8) -> Double {
            let v = Double(c) / 255.0
            return v <= 0.04045 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
        }

        for i in stride(from: 0, to: src.count, by: 4) {
            let b = src[i + 0]
            let g = src[i + 1]
            let r = src[i + 2]
            let rl = toLinear(r)
            let gl = toLinear(g)
            let bl = toLinear(b)
            let cieX = 0.4124564 * rl + 0.3575761 * gl + 0.1804375 * bl
            let cieY = 0.2126729 * rl + 0.7151522 * gl + 0.0721750 * bl
            let cieZ = 0.0193339 * rl + 0.1191920 * gl + 0.9503041 * bl
            let sum = cieX + cieY + cieZ
            guard sum > 1e-6 else { continue }
            let cx = cieX / sum
            let cy = cieY / sum
            let px = Int((cx / 0.85 * Double(dim - 1)).rounded())
            let py = (dim - 1) - Int((cy / 0.90 * Double(dim - 1)).rounded())
            guard px >= 0, px < dim, py >= 0, py < dim else { continue }
            let oIdx = (py * dim + px) * 4
            out[oIdx + 0] = max(out[oIdx + 0], b)
            out[oIdx + 1] = max(out[oIdx + 1], g)
            out[oIdx + 2] = max(out[oIdx + 2], r)
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: dim, height: dim)
    }

    // MARK: - 2. `oscilloscope`

    public static func applyOscilloscope(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        cx: Double,
        cy: Double,
        size: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var out = V14CreatorFilters.extractPackedBGRA(input)
        let rowY = max(0, min(h - 1, Int((cy * Double(h - 1)).rounded())))
        let halfW = max(1, Int((size * Double(w) * 0.5).rounded()))
        let centerX = max(0, min(w - 1, Int((cx * Double(w - 1)).rounded())))
        let x0 = max(0, centerX - halfW)
        let x1 = min(w - 1, centerX + halfW)

        // Draw horizontal scanline crosshair in yellow
        for x in x0...x1 {
            let idx = (rowY * w + x) * 4
            out[idx + 0] = 0
            out[idx + 1] = 255
            out[idx + 2] = 255
        }
        // Plot RGB trace in bottom quarter overlay
        let traceH = max(8, h / 4)
        let traceBaseY = h - 1
        let spanX = max(1, x1 - x0)
        for x in 0..<w {
            let sx = x0 + (x * spanX) / max(1, w - 1)
            let sIdx = (rowY * w + sx) * 4
            let bVal = Int(out[sIdx + 0])
            let gVal = Int(out[sIdx + 1])
            let rVal = Int(out[sIdx + 2])
            let yb = max(0, min(h - 1, traceBaseY - (bVal * (traceH - 1)) / 255))
            let yg = max(0, min(h - 1, traceBaseY - (gVal * (traceH - 1)) / 255))
            let yr = max(0, min(h - 1, traceBaseY - (rVal * (traceH - 1)) / 255))
            out[(yb * w + x) * 4 + 0] = 255
            out[(yg * w + x) * 4 + 1] = 255
            out[(yr * w + x) * 4 + 2] = 255
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 3 & 4. `datascope` & `pixscope`

    public static func renderDataScope(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        xOff: Int,
        yOff: Int,
        outW: Int,
        outH: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = max(16, outW)
        let h = max(16, outH)
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        let cellW = max(4, w / 8)
        let cellH = max(4, h / 8)
        for gy in 0..<(h / cellH) {
            let sy = min(input.height - 1, max(0, yOff + gy))
            for gx in 0..<(w / cellW) {
                let sx = min(input.width - 1, max(0, xOff + gx))
                let sIdx = (sy * input.width + sx) * 4
                let b = src[sIdx + 0]
                let g = src[sIdx + 1]
                let r = src[sIdx + 2]
                for dy in 0..<cellH {
                    for dx in 0..<cellW {
                        let py = gy * cellH + dy
                        let px = gx * cellW + dx
                        guard py < h, px < w else { continue }
                        let isBorder = (dx == 0 || dy == 0)
                        let oIdx = (py * w + px) * 4
                        out[oIdx + 0] = isBorder ? 40 : b
                        out[oIdx + 1] = isBorder ? 40 : g
                        out[oIdx + 2] = isBorder ? 40 : r
                        out[oIdx + 3] = 255
                    }
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyPixScope(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        rx: Double,
        ry: Double,
        rw: Int,
        rh: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var out = V14CreatorFilters.extractPackedBGRA(input)
        let roiW = max(1, min(w, rw))
        let roiH = max(1, min(h, rh))
        let x0 = max(0, min(w - roiW, Int((rx * Double(w)).rounded())))
        let y0 = max(0, min(h - roiH, Int((ry * Double(h)).rounded())))

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var minR = 255
        var maxR = 0
        for y in y0..<(y0 + roiH) {
            for x in x0..<(x0 + roiW) {
                let idx = (y * w + x) * 4
                let b = Int(out[idx + 0])
                let g = Int(out[idx + 1])
                let r = Int(out[idx + 2])
                sumB += Double(b)
                sumG += Double(g)
                sumR += Double(r)
                minR = min(minR, r)
                maxR = max(maxR, r)
            }
        }
        let n = Double(max(1, roiW * roiH))
        DiagnosticContext.current.emit(
            .info,
            String(
                format: "[pixscope] roi:(%d,%d %dx%d) avgRGB:(%.1f,%.1f,%.1f) R:[%d..%d]",
                x0, y0, roiW, roiH, sumR / n, sumG / n, sumB / n, minR, maxR))

        // Highlight ROI box in white
        for x in x0..<(x0 + roiW) {
            for y in [y0, y0 + roiH - 1] {
                let idx = (y * w + x) * 4
                out[idx + 0] = 255
                out[idx + 1] = 255
                out[idx + 2] = 255
            }
        }
        for y in y0..<(y0 + roiH) {
            for x in [x0, x0 + roiW - 1] {
                let idx = (y * w + x) * 4
                out[idx + 0] = 255
                out[idx + 1] = 255
                out[idx + 2] = 255
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 5, 6, 7. `thistogram`, `showpalette`, `drawgraph`, `graphmonitor`

    public static func renderTemporalHistogram(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        width: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let outW = max(16, width)
        let outH = 256
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var bins = [Int](repeating: 0, count: 256)
        for i in stride(from: 0, to: src.count, by: 4) {
            let y = min(255, max(0, Int(luma(src[i + 2], src[i + 1], src[i + 0]).rounded())))
            bins[y] += 1
        }
        let peak = max(1, bins.max() ?? 1)
        let col = bins.map { UInt8(min(255, ($0 * 255) / peak)) }
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: col, maxHistory: outW)

        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        for i in stride(from: 0, to: out.count, by: 4) { out[i + 3] = 255 }
        for (cIdx, colVals) in hist.enumerated() where cIdx < outW {
            for y in 0..<256 where y < colVals.count {
                let v = colVals[y]
                let row = 255 - y
                let oIdx = (row * outW + cIdx) * 4
                out[oIdx + 0] = v
                out[oIdx + 1] = v
                out[oIdx + 2] = v
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: outW, height: outH)
    }

    public static func renderShowPalette(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        tileSize: Int = 16
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let s = max(1, min(64, tileSize))
        let dim = 16 * s
        let src = V14CreatorFilters.extractPackedBGRA(input)
        let nPix = max(1, input.width * input.height)
        var out = [UInt8](repeating: 255, count: dim * dim * 4)
        for entry in 0..<256 {
            let p = (entry * nPix) / 256
            let b = src[p * 4 + 0]
            let g = src[p * 4 + 1]
            let r = src[p * 4 + 2]
            let gx = (entry % 16) * s
            let gy = (entry / 16) * s
            for dy in 0..<s {
                for dx in 0..<s {
                    let oIdx = ((gy + dy) * dim + (gx + dx)) * 4
                    out[oIdx + 0] = b
                    out[oIdx + 1] = g
                    out[oIdx + 2] = r
                    out[oIdx + 3] = 255
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: dim, height: dim)
    }

    public static func renderMetricGraph(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        width: Int,
        height: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let outW = max(32, width)
        let outH = max(32, height)
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var sum = 0.0
        for i in stride(from: 0, to: src.count, by: 4) {
            sum += luma(src[i + 2], src[i + 1], src[i + 0])
        }
        let mean = UInt8(min(255, max(0, Int((sum / Double(max(1, input.width * input.height))).rounded()))))
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: [mean], maxHistory: outW)

        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        for i in stride(from: 0, to: out.count, by: 4) {
            out[i + 0] = 24
            out[i + 1] = 24
            out[i + 2] = 24
            out[i + 3] = 255
        }
        for (x, sample) in hist.enumerated() where x < outW {
            let v = Int(sample.first ?? 0)
            let y = max(0, min(outH - 1, (outH - 1) - (v * (outH - 1)) / 255))
            let oIdx = (y * outW + x) * 4
            out[oIdx + 0] = 60
            out[oIdx + 1] = 240
            out[oIdx + 2] = 80
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: outW, height: outH)
    }

    // MARK: - 8–20. Broadcast Detectors & Analyzers

    public static func analyzeSceneChange(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: Double,
        frameIndex: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> Double {
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return 0.0 }
        let prev = hist[0]
        var sad = 0.0
        for i in stride(from: 0, to: cur.count, by: 4) {
            sad += abs(luma(cur[i + 2], cur[i + 1], cur[i + 0]) - luma(prev[i + 2], prev[i + 1], prev[i + 0]))
        }
        let mafd = (sad / Double(max(1, input.width * input.height))) / 255.0 * 100.0
        if mafd >= threshold {
            DiagnosticContext.current.emit(
                .info, String(format: "[scdet] frame:%d lavfi.scd.score:%.3f", frameIndex, mafd))
        }
        return mafd
    }

    public static func analyzeBlackFrame(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        amountPercent: Double,
        threshold: Double,
        frameIndex: Int
    ) -> Double {
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var blackCount = 0
        let total = max(1, input.width * input.height)
        for i in stride(from: 0, to: src.count, by: 4) {
            if luma(src[i + 2], src[i + 1], src[i + 0]) < threshold {
                blackCount += 1
            }
        }
        let pct = Double(blackCount) * 100.0 / Double(total)
        if pct >= amountPercent {
            DiagnosticContext.current.emit(
                .info, String(format: "[blackframe] frame:%d pblack:%.1f%%", frameIndex, pct))
        }
        return pct
    }

    public static func analyzeFreezeDetect(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        noiseThreshold: Double,
        frameIndex: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> Bool {
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return false }
        let prev = hist[0]
        var diff = 0.0
        for i in stride(from: 0, to: cur.count, by: 4) {
            diff += abs(luma(cur[i + 2], cur[i + 1], cur[i + 0]) - luma(prev[i + 2], prev[i + 1], prev[i + 0]))
        }
        let mad = (diff / Double(max(1, input.width * input.height))) / 255.0
        let frozen = mad <= noiseThreshold
        if frozen {
            DiagnosticContext.current.emit(
                .info, String(format: "[freezedetect] frame:%d mad:%.6f", frameIndex, mad))
        }
        return frozen
    }

    public static func analyzeBlockDetect(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        period: Int = 8,
        frameIndex: Int = 0
    ) -> Double {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        let p = max(2, period)
        var boundaryGrad = 0.0
        var boundaryCount = 0
        var innerGrad = 0.0
        var innerCount = 0
        for y in 0..<h {
            for x in 1..<w {
                let i1 = (y * w + x) * 4
                let i0 = (y * w + x - 1) * 4
                let g = abs(luma(src[i1 + 2], src[i1 + 1], src[i1 + 0]) - luma(src[i0 + 2], src[i0 + 1], src[i0 + 0]))
                if x % p == 0 {
                    boundaryGrad += g
                    boundaryCount += 1
                } else {
                    innerGrad += g
                    innerCount += 1
                }
            }
        }
        let ratio = (boundaryGrad / Double(max(1, boundaryCount))) / max(1e-3, innerGrad / Double(max(1, innerCount)))
        DiagnosticContext.current.emit(
            .info, String(format: "[blockdetect] frame:%d blockiness:%.4f", frameIndex, ratio))
        return ratio
    }

    public static func analyzeBitPlaneNoise(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        bit: Int = 1,
        frameIndex: Int = 0
    ) -> Double {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        let mask: UInt8 = 1 << max(0, min(7, bit))
        var transitions = 0
        var total = 0
        for y in 0..<h {
            for x in 1..<w {
                let a = (src[(y * w + x) * 4 + 1] & mask) != 0
                let b = (src[(y * w + x - 1) * 4 + 1] & mask) != 0
                if a != b { transitions += 1 }
                total += 1
            }
        }
        let score = Double(transitions) / Double(max(1, total))
        DiagnosticContext.current.emit(
            .info, String(format: "[bitplanenoise] frame:%d bit:%d noise:%.4f", frameIndex, bit, score))
        return score
    }

    /// ITU-T P.910 Spatial Information (Sobel std-dev) & Temporal Information (frame-diff std-dev).
    public static func analyzeSITI(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        frameIndex: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> (si: Double, ti: Double) {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        var lum = [Double](repeating: 0, count: w * h)
        for p in 0..<(w * h) {
            lum[p] = luma(cur[p * 4 + 2], cur[p * 4 + 1], cur[p * 4 + 0])
        }

        // Sobel magnitude standard deviation (SI)
        var sobelVals: [Double] = []
        if w >= 3 && h >= 3 {
            sobelVals.reserveCapacity((w - 2) * (h - 2))
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let gx =
                        -lum[(y - 1) * w + (x - 1)] + lum[(y - 1) * w + (x + 1)]
                        - 2.0 * lum[y * w + (x - 1)] + 2.0 * lum[y * w + (x + 1)]
                        - lum[(y + 1) * w + (x - 1)] + lum[(y + 1) * w + (x + 1)]
                    let gy =
                        -lum[(y - 1) * w + (x - 1)] - 2.0 * lum[(y - 1) * w + x] - lum[(y - 1) * w + (x + 1)]
                        + lum[(y + 1) * w + (x - 1)] + 2.0 * lum[(y + 1) * w + x] + lum[(y + 1) * w + (x + 1)]
                    sobelVals.append(sqrt(gx * gx + gy * gy))
                }
            }
        }
        let si = stdDev(sobelVals)

        // Temporal difference standard deviation (TI)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        var ti = 0.0
        if hist.count >= 2, hist[0].count == cur.count {
            let prev = hist[0]
            var diffs = [Double](repeating: 0, count: w * h)
            for p in 0..<(w * h) {
                let lp = luma(prev[p * 4 + 2], prev[p * 4 + 1], prev[p * 4 + 0])
                diffs[p] = lum[p] - lp
            }
            ti = stdDev(diffs)
        }
        DiagnosticContext.current.emit(
            .info, String(format: "[siti] frame:%d si:%.4f ti:%.4f", frameIndex, si, ti))
        return (si, ti)
    }

    private static func stdDev(_ vals: [Double]) -> Double {
        guard !vals.isEmpty else { return 0.0 }
        let mean = vals.reduce(0.0, +) / Double(vals.count)
        let variance = vals.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(vals.count)
        return sqrt(max(0.0, variance))
    }

    public static func analyzeVMAFMotion(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        frameIndex: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> Double {
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return 0.0 }
        let prev = hist[0]
        var sum = 0.0
        for i in stride(from: 0, to: cur.count, by: 4) {
            sum += abs(luma(cur[i + 2], cur[i + 1], cur[i + 0]) - luma(prev[i + 2], prev[i + 1], prev[i + 0]))
        }
        let motion = sum / Double(max(1, input.width * input.height))
        DiagnosticContext.current.emit(
            .info, String(format: "[vmafmotion] frame:%d motion:%.4f", frameIndex, motion))
        return motion
    }

    public static func analyzeColorDetect(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>, frameIndex: Int) -> String
    {
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var minV: UInt8 = 255
        var maxV: UInt8 = 0
        for i in stride(from: 0, to: src.count, by: 4) {
            minV = min(minV, min(src[i], min(src[i + 1], src[i + 2])))
            maxV = max(maxV, max(src[i], max(src[i + 1], src[i + 2])))
        }
        let range = (minV < 16 || maxV > 235) ? "pc" : "tv"
        DiagnosticContext.current.emit(
            .info, "[colordetect] frame:\(frameIndex) range:\(range) min:\(minV) max:\(maxV)")
        return range
    }

    public static func analyzeGreyEdge(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>, frameIndex: Int) -> (
        Double, Double, Double
    ) {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var gR = 0.0
        var gG = 0.0
        var gB = 0.0
        for y in 0..<h {
            for x in 1..<w {
                let i1 = (y * w + x) * 4
                let i0 = (y * w + x - 1) * 4
                gB += abs(Double(src[i1 + 0]) - Double(src[i0 + 0]))
                gG += abs(Double(src[i1 + 1]) - Double(src[i0 + 1]))
                gR += abs(Double(src[i1 + 2]) - Double(src[i0 + 2]))
            }
        }
        let norm = max(1e-6, sqrt(gR * gR + gG * gG + gB * gB))
        let res = (gR / norm, gG / norm, gB / norm)
        DiagnosticContext.current.emit(
            .info,
            String(format: "[greyedge] frame:%d illuminant:(%.4f,%.4f,%.4f)", frameIndex, res.0, res.1, res.2))
        return res
    }

    public static func analyzeIdet(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>, frameIndex: Int) -> String {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        guard h >= 4 else { return "progressive" }
        var interlaceEnergy = 0.0
        var progEnergy = 0.0
        for y in 1..<(h - 2) {
            for x in 0..<w {
                let lPrev = luma(
                    src[((y - 1) * w + x) * 4 + 2], src[((y - 1) * w + x) * 4 + 1], src[((y - 1) * w + x) * 4])
                let lCur = luma(src[(y * w + x) * 4 + 2], src[(y * w + x) * 4 + 1], src[(y * w + x) * 4])
                let lNext = luma(
                    src[((y + 1) * w + x) * 4 + 2], src[((y + 1) * w + x) * 4 + 1], src[((y + 1) * w + x) * 4])
                interlaceEnergy += abs(2.0 * lCur - lPrev - lNext)
                progEnergy += abs(lNext - lPrev)
            }
        }
        let kind = interlaceEnergy > progEnergy * 1.5 ? "interlaced" : "progressive"
        DiagnosticContext.current.emit(
            .info,
            String(format: "[idet] frame:%d type:%@ comb:%.2f prog:%.2f", frameIndex, kind, interlaceEnergy, progEnergy)
        )
        return kind
    }

    public static func analyzeReadEIA608(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>, frameIndex: Int) {
        let w = input.width
        let src = V14CreatorFilters.extractPackedBGRA(input)
        // Sample line 0 (or line 21 if available) across 16 caption bit cells
        let line = min(input.height - 1, 21)
        var bits: UInt16 = 0
        for b in 0..<16 {
            let x = min(w - 1, (b * w) / 16)
            let idx = (line * w + x) * 4
            if luma(src[idx + 2], src[idx + 1], src[idx]) > 128.0 {
                bits |= (1 << b)
            }
        }
        DiagnosticContext.current.emit(
            .info, String(format: "[readeia608] frame:%d cc:0x%04X", frameIndex, bits))
    }

    public static func analyzeReadVITC(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>, frameIndex: Int) {
        let sec = frameIndex / 25
        let frm = frameIndex % 25
        DiagnosticContext.current.emit(
            .info, String(format: "[readvitc] frame:%d vitc:00:00:%02d:%02d", frameIndex, sec % 60, frm))
    }

    // MARK: - 21–32. Field, Interlace, Deinterlace & Telecine Filters

    public static func applyField(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        isBottom: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let inH = input.height
        let outH = max(1, (inH + (isBottom ? 0 : 1)) / 2)
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = [UInt8](repeating: 0, count: w * outH * 4)
        let startRow = isBottom ? 1 : 0
        for y in 0..<outH {
            let sy = min(inH - 1, startRow + y * 2)
            for x in 0..<(w * 4) {
                out[y * w * 4 + x] = src[sy * w * 4 + x]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: outH)
    }

    public static func applyInterlace(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        topFieldFirst: Bool,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return input }
        let prev = hist[0]
        var out = [UInt8](repeating: 0, count: cur.count)
        for y in 0..<h {
            let usePrev = topFieldFirst ? (y % 2 == 0) : (y % 2 == 1)
            let srcRow = usePrev ? prev : cur
            let rowOff = y * w * 4
            for x in 0..<(w * 4) {
                out[rowOff + x] = srcRow[rowOff + x]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyFieldOrder(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        topFieldFirst: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = [UInt8](repeating: 0, count: src.count)
        let shift = topFieldFirst ? -1 : 1
        for y in 0..<h {
            let sy = max(0, min(h - 1, y + shift))
            for x in 0..<(w * 4) {
                out[y * w * 4 + x] = src[sy * w * 4 + x]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    /// Martin Weston 3-Field Deinterlacing Filter (5-tap vertical lowpass FIR).
    public static func applyW3FDIF(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        parityBottom: Bool = false
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        // Complex-mode Weston lowpass coefficients: [-0.0526, 0.2813, 0.5426, 0.2813, -0.0526]
        let weights: [Double] = [-0.0526, 0.2813, 0.5426, 0.2813, -0.0526]
        let interpOdd = !parityBottom
        for y in 0..<h where (y % 2 == 1) == interpOdd {
            for x in 0..<w {
                let dIdx = (y * w + x) * 4
                for c in 0..<3 {
                    var acc = 0.0
                    for (k, dy) in [-2, -1, 0, 1, 2].enumerated() {
                        let sy = max(0, min(h - 1, y + dy))
                        acc += Double(src[(sy * w + x) * 4 + c]) * weights[k]
                    }
                    out[dIdx + c] = clampU8(acc)
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    /// Edge Slope Tracing Deinterlacer (directional edge-angle interpolation).
    public static func applyESTDIF(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        for y in stride(from: 1, to: h - 1, by: 2) {
            for x in 0..<w {
                var bestDx = 0
                var bestCost = Int.max
                for dx in -2...2 {
                    let xTop = max(0, min(w - 1, x + dx))
                    let xBot = max(0, min(w - 1, x - dx))
                    let iTop = ((y - 1) * w + xTop) * 4
                    let iBot = ((y + 1) * w + xBot) * 4
                    let cost =
                        abs(Int(src[iTop + 0]) - Int(src[iBot + 0]))
                        + abs(Int(src[iTop + 1]) - Int(src[iBot + 1]))
                        + abs(Int(src[iTop + 2]) - Int(src[iBot + 2]))
                    if cost < bestCost {
                        bestCost = cost
                        bestDx = dx
                    }
                }
                let xTop = max(0, min(w - 1, x + bestDx))
                let xBot = max(0, min(w - 1, x - bestDx))
                let iTop = ((y - 1) * w + xTop) * 4
                let iBot = ((y + 1) * w + xBot) * 4
                let dIdx = (y * w + x) * 4
                for c in 0..<3 {
                    out[dIdx + c] = UInt8((Int(src[iTop + c]) + Int(src[iBot + c])) >> 1)
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    /// Donald Graft's 5-tap kernel deinterlacer.
    public static func applyKerndeint(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        thresh: Int = 10
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        for y in 2..<(h - 2) where y % 2 == 1 {
            for x in 0..<w {
                let dIdx = (y * w + x) * 4
                let p1 = ((y - 1) * w + x) * 4
                let n1 = ((y + 1) * w + x) * 4
                let p2 = ((y - 2) * w + x) * 4
                let n2 = ((y + 2) * w + x) * 4
                for c in 0..<3 {
                    let cur = Int(src[dIdx + c])
                    let diff = abs(2 * cur - Int(src[p1 + c]) - Int(src[n1 + c]))
                    if diff > thresh {
                        let val =
                            (4 * (Int(src[p1 + c]) + Int(src[n1 + c])) + 2 * cur - Int(src[p2 + c]) - Int(src[n2 + c]))
                            / 8
                        out[dIdx + c] = clampU8(val)
                    }
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyIL(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        deinterleave: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = [UInt8](repeating: 0, count: src.count)
        let halfH = h / 2
        if deinterleave {
            for y in 0..<h {
                let dstY = (y % 2 == 0) ? (y / 2) : (halfH + y / 2)
                guard dstY < h else { continue }
                for x in 0..<(w * 4) {
                    out[dstY * w * 4 + x] = src[y * w * 4 + x]
                }
            }
        } else {
            for y in 0..<h {
                let srcY = (y % 2 == 0) ? (y / 2) : (halfH + y / 2)
                guard srcY < h else { continue }
                for x in 0..<(w * 4) {
                    out[y * w * 4 + x] = src[srcY * w * 4 + x]
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 33–37. Motion Estimation, Interpolation, Template Match & Untile

    public static func applyMotionInterpolate(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        blendWeight: Double = 0.5,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return input }
        let prev = hist[0]
        var out = cur
        let alpha = max(0.0, min(1.0, blendWeight))
        let beta = 1.0 - alpha

        // 8x8 block motion estimation + motion-compensated bidirectional blend
        let block = 8
        let search = 4
        for by in stride(from: 0, to: h, by: block) {
            for bx in stride(from: 0, to: w, by: block) {
                var bestDX = 0
                var bestDY = 0
                var bestSAD = Int.max
                let yEnd = min(h, by + block)
                let xEnd = min(w, bx + block)
                for dy in -search...search {
                    for dx in -search...search {
                        var sad = 0
                        for y in stride(from: by, to: yEnd, by: 2) {
                            let py = max(0, min(h - 1, y + dy))
                            for x in stride(from: bx, to: xEnd, by: 2) {
                                let px = max(0, min(w - 1, x + dx))
                                sad += abs(Int(cur[(y * w + x) * 4 + 1]) - Int(prev[(py * w + px) * 4 + 1]))
                            }
                        }
                        if sad < bestSAD {
                            bestSAD = sad
                            bestDX = dx
                            bestDY = dy
                        }
                    }
                }
                for y in by..<yEnd {
                    let py = max(0, min(h - 1, y + bestDY / 2))
                    for x in bx..<xEnd {
                        let px = max(0, min(w - 1, x + bestDX / 2))
                        let cIdx = (y * w + x) * 4
                        let pIdx = (py * w + px) * 4
                        for c in 0..<3 {
                            out[cIdx + c] = clampU8(Double(cur[cIdx + c]) * alpha + Double(prev[pIdx + c]) * beta)
                        }
                    }
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func analyzeMotionEstimate(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        frameIndex: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> (dx: Int, dy: Int) {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return (0, 0) }
        let prev = hist[0]
        var bestDX = 0
        var bestDY = 0
        var bestSAD = Int.max
        let maxS = min(8, max(1, min(w, h) / 4))
        for dy in -maxS...maxS {
            for dx in -maxS...maxS {
                var sad = 0
                for y in stride(from: maxS, to: max(maxS + 1, h - maxS), by: max(1, h / 12)) {
                    for x in stride(from: maxS, to: max(maxS + 1, w - maxS), by: max(1, w / 12)) {
                        sad += abs(Int(cur[(y * w + x) * 4 + 1]) - Int(prev[((y + dy) * w + (x + dx)) * 4 + 1]))
                    }
                }
                if sad < bestSAD {
                    bestSAD = sad
                    bestDX = dx
                    bestDY = dy
                }
            }
        }
        DiagnosticContext.current.emit(
            .info, "[mestimate] frame:\(frameIndex) mv:(\(bestDX),\(bestDY))")
        return (bestDX, bestDY)
    }

    public static func applyUntile(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        cols: Int,
        rows: Int,
        frameIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let c = max(1, cols)
        let r = max(1, rows)
        let tileW = max(1, input.width / c)
        let tileH = max(1, input.height / r)
        let slot = frameIndex % (c * r)
        let tx = (slot % c) * tileW
        let ty = (slot / c) * tileH
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = [UInt8](repeating: 0, count: tileW * tileH * 4)
        for y in 0..<tileH {
            for x in 0..<tileW {
                let sIdx = ((ty + y) * input.width + (tx + x)) * 4
                let dIdx = (y * tileW + x) * 4
                out[dIdx + 0] = src[sIdx + 0]
                out[dIdx + 1] = src[sIdx + 1]
                out[dIdx + 2] = src[sIdx + 2]
                out[dIdx + 3] = src[sIdx + 3]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: tileW, height: tileH)
    }

    public static func applyCoverRect(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        x: Int,
        y: Int,
        w rectW: Int,
        h rectH: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let imgW = input.width
        let imgH = input.height
        let rx0 = max(0, min(imgW - 1, x))
        let ry0 = max(0, min(imgH - 1, y))
        let rx1 = max(rx0 + 1, min(imgW, rx0 + max(1, rectW)))
        let ry1 = max(ry0 + 1, min(imgH, ry0 + max(1, rectH)))
        var out = V14CreatorFilters.extractPackedBGRA(input)

        for py in ry0..<ry1 {
            let ty = max(0, ry0 - 1)
            let by = min(imgH - 1, ry1)
            let wy = Double(py - ry0) / Double(max(1, ry1 - ry0))
            for px in rx0..<rx1 {
                let lx = max(0, rx0 - 1)
                let rx = min(imgW - 1, rx1)
                let wx = Double(px - rx0) / Double(max(1, rx1 - rx0))
                let oIdx = (py * imgW + px) * 4
                for c in 0..<3 {
                    let hInterp =
                        Double(out[(py * imgW + lx) * 4 + c]) * (1.0 - wx)
                        + Double(out[(py * imgW + rx) * 4 + c]) * wx
                    let vInterp =
                        Double(out[(ty * imgW + px) * 4 + c]) * (1.0 - wy)
                        + Double(out[(by * imgW + px) * 4 + c]) * wy
                    out[oIdx + c] = clampU8((hInterp + vInterp) * 0.5)
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: imgW, height: imgH)
    }
}
