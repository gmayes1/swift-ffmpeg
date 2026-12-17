import Accelerate
import Foundation

/// High-performance Apple Silicon creator video & audio filters for v1.4:
/// - Video spatial/art/broadcast/360: `colorhold`, `swaprect`, `super2xsai`, `xbr`, `zoompan`,
///   `deblock`, `chromanr`, `yaepblur`, `waveform`, `vectorscope`, `perspective`, `v360`, `xpsnr`
/// - Video temporal: `tblend`, `tmix`, `tmedian`, `amplify`, `atadenoise`, `deflicker`, `tile`
/// - Audio DSP: `channelmap`, `superequalizer`, `aspectralstats`, `anlmdn`, `firequalizer`,
///   `mcompand`, `sidechaincompress`, `sidechaingate`, `anlms`
/// - Audio-to-Video visualizers: `showspectrum`, `showspectrumpic`, `showwavespic`, `showvolume`
public enum V14CreatorFilters {

    // MARK: - Thread-Safe Temporal State Box

    public final class TemporalStateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var buffers: [Int: [[UInt8]]] = [:]
        private var lumaHistory: [Int: [Double]] = [:]

        public init() {}

        public func pushAndSnapshot(stageIndex: Int, frame: [UInt8], maxHistory: Int) -> [[UInt8]] {
            lock.lock()
            defer { lock.unlock() }
            var list = buffers[stageIndex] ?? []
            list.append(frame)
            if list.count > max(1, maxHistory) {
                list.removeFirst(list.count - max(1, maxHistory))
            }
            buffers[stageIndex] = list
            return list
        }

        public func pushLumaAndAverage(stageIndex: Int, meanLuma: Double, window: Int) -> Double {
            lock.lock()
            defer { lock.unlock() }
            var list = lumaHistory[stageIndex] ?? []
            list.append(meanLuma)
            if list.count > max(1, window) {
                list.removeFirst(list.count - max(1, window))
            }
            lumaHistory[stageIndex] = list
            return list.reduce(0.0, +) / Double(max(1, list.count))
        }
    }

    // MARK: - Pixel Buffer Helpers

    public static func extractPackedBGRA(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> [UInt8] {
        let w = input.width
        let h = input.height
        let rowBytes = w * 4
        var out = [UInt8](repeating: 0, count: rowBytes * h)
        input.withUnsafeVImageBuffer { src in
            guard let sBase = src.data else { return }
            out.withUnsafeMutableBytes { dst in
                guard let dBase = dst.baseAddress else { return }
                for y in 0..<h {
                    memcpy(dBase.advanced(by: y * rowBytes), sBase.advanced(by: y * src.rowBytes), rowBytes)
                }
            }
        }
        return out
    }

    public static func makePixelBufferBGRA(
        _ bgra: [UInt8], width: Int, height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: max(1, width), height: max(1, height))
        let rowBytes = width * 4
        guard bgra.count >= rowBytes * height else { return dest }
        dest.withUnsafeVImageBuffer { dst in
            guard let dBase = dst.data else { return }
            bgra.withUnsafeBytes { src in
                guard let sBase = src.baseAddress else { return }
                for y in 0..<height {
                    memcpy(dBase.advanced(by: y * dst.rowBytes), sBase.advanced(by: y * rowBytes), rowBytes)
                }
            }
        }
        return dest
    }

    @inline(__always)
    private static func clampU8(_ v: Int) -> UInt8 {
        UInt8(max(0, min(255, v)))
    }

    @inline(__always)
    private static func clampU8(_ v: Double) -> UInt8 {
        UInt8(max(0, min(255, Int(v.rounded()))))
    }

    // MARK: - 1. `colorhold`

    public static func applyColorHold(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        colorRGBA: (UInt8, UInt8, UInt8, UInt8),
        similarity: Double,
        blend: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var px = extractPackedBGRA(input)
        let tr = Double(colorRGBA.0) / 255.0
        let tg = Double(colorRGBA.1) / 255.0
        let tb = Double(colorRGBA.2) / 255.0
        let sim = max(0.0001, similarity)
        let maxDist = sqrt(3.0)

        for i in stride(from: 0, to: px.count, by: 4) {
            let b = Double(px[i]) / 255.0
            let g = Double(px[i + 1]) / 255.0
            let r = Double(px[i + 2]) / 255.0
            let dist = sqrt((r - tr) * (r - tr) + (g - tg) * (g - tg) + (b - tb) * (b - tb)) / maxDist
            let keep: Double
            if dist <= sim {
                keep = 1.0
            } else if blend > 0.0001 {
                keep = max(0.0, 1.0 - (dist - sim) / blend)
            } else {
                keep = 0.0
            }
            if keep < 1.0 {
                let gray = 0.299 * r + 0.587 * g + 0.114 * b
                px[i] = clampU8((b * keep + gray * (1.0 - keep)) * 255.0)
                px[i + 1] = clampU8((g * keep + gray * (1.0 - keep)) * 255.0)
                px[i + 2] = clampU8((r * keep + gray * (1.0 - keep)) * 255.0)
            }
        }
        return makePixelBufferBGRA(px, width: w, height: h)
    }

    // MARK: - 2. `swaprect`

    public static func applySwapRect(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        rectW: Int, rectH: Int,
        x1: Int, y1: Int,
        x2: Int, y2: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var px = extractPackedBGRA(input)
        let rw = max(0, min(rectW, min(w - max(0, x1), w - max(0, x2))))
        let rh = max(0, min(rectH, min(h - max(0, y1), h - max(0, y2))))
        guard rw > 0, rh > 0, x1 >= 0, y1 >= 0, x2 >= 0, y2 >= 0 else { return input }

        for dy in 0..<rh {
            for dx in 0..<rw {
                let o1 = ((y1 + dy) * w + (x1 + dx)) * 4
                let o2 = ((y2 + dy) * w + (x2 + dx)) * 4
                for c in 0..<4 {
                    let tmp = px[o1 + c]
                    px[o1 + c] = px[o2 + c]
                    px[o2 + c] = tmp
                }
            }
        }
        return makePixelBufferBGRA(px, width: w, height: h)
    }

    // MARK: - 3. `super2xsai` (2x Edge-Preserving Pixel-Art Scaler)

    public static func applySuper2xSaI(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = extractPackedBGRA(input)
        let outW = w * 2
        let outH = h * 2
        var dst = [UInt8](repeating: 255, count: outW * outH * 4)

        @inline(__always)
        func pxAt(_ x: Int, _ y: Int) -> SIMD4<Int> {
            let cx = max(0, min(w - 1, x))
            let cy = max(0, min(h - 1, y))
            let o = (cy * w + cx) * 4
            return SIMD4(Int(src[o]), Int(src[o + 1]), Int(src[o + 2]), Int(src[o + 3]))
        }
        @inline(__always)
        func interp(_ a: SIMD4<Int>, _ b: SIMD4<Int>) -> SIMD4<Int> {
            (a &+ b) / 2
        }
        @inline(__always)
        func qInterp(_ a: SIMD4<Int>, _ b: SIMD4<Int>, _ c: SIMD4<Int>, _ d: SIMD4<Int>) -> SIMD4<Int> {
            (a &+ b &+ c &+ d) / 4
        }
        @inline(__always)
        func weight(
            _ a: SIMD4<Int>, _ b: SIMD4<Int>, _ c: SIMD4<Int>, _ d: SIMD4<Int>, _ e: SIMD4<Int>, _ f: SIMD4<Int>
        )
            -> Int
        {
            var r = 0
            if a == c || a == d { r += 1 }
            if b == c || b == d { r -= 1 }
            if a == e || a == f { r += 1 }
            if b == e || b == f { r -= 1 }
            return r
        }

        for y in 0..<h {
            for x in 0..<w {
                let c0 = pxAt(x - 1, y - 1)
                let c1 = pxAt(x, y - 1)
                let c2 = pxAt(x + 1, y - 1)
                let c3 = pxAt(x + 2, y - 1)
                let c4 = pxAt(x - 1, y)
                let c5 = pxAt(x, y)
                let c6 = pxAt(x + 1, y)
                let c7 = pxAt(x + 2, y)
                let c8 = pxAt(x - 1, y + 1)
                let c9 = pxAt(x, y + 1)
                let c10 = pxAt(x + 1, y + 1)
                let c11 = pxAt(x + 2, y + 1)
                let c12 = pxAt(x - 1, y + 2)
                let c13 = pxAt(x, y + 2)
                let c14 = pxAt(x + 1, y + 2)

                let p1a: SIMD4<Int>
                let p1b: SIMD4<Int>
                let p2a: SIMD4<Int>
                let p2b: SIMD4<Int>

                if c6 == c9 && c5 != c10 {
                    p2b = c6
                    p1b = c6
                } else if c5 == c10 && c6 != c9 {
                    p2b = c5
                    p1b = c5
                } else if c5 == c10 && c6 == c9 {
                    let r = weight(c5, c6, c1, c4, c11, c14) + weight(c5, c6, c2, c8, c7, c13)
                    if r > 0 {
                        p2b = c5
                        p1b = c5
                    } else if r < 0 {
                        p2b = c6
                        p1b = c6
                    } else {
                        p2b = qInterp(c5, c6, c9, c10)
                        p1b = interp(c5, c6)
                    }
                } else {
                    if c6 == c9 && c9 == c13 && c5 != c14 && c9 != c12 {
                        p2b = qInterp(c9, c9, c9, c10)
                    } else if c5 == c10 && c10 == c14 && c6 != c13 && c10 != c11 {
                        p2b = qInterp(c10, c10, c10, c9)
                    } else {
                        p2b = interp(c9, c10)
                    }
                    if c6 == c9 && c6 == c2 && c5 != c1 && c6 != c3 {
                        p1b = qInterp(c6, c6, c6, c5)
                    } else if c5 == c10 && c5 == c1 && c6 != c2 && c5 != c0 {
                        p1b = qInterp(c5, c5, c5, c6)
                    } else {
                        p1b = interp(c5, c6)
                    }
                }

                if c5 == c10 && c6 != c9 && c4 == c5 && c5 != c14 {
                    p2a = interp(c5, c9)
                } else if c5 == c8 && c9 == c13 && c4 != c9 && c9 != c12 {
                    p2a = interp(c5, c9)
                } else {
                    p2a = c9
                }

                if c6 == c9 && c5 != c10 && c4 == c9 && c9 != c1 {
                    p1a = interp(c5, c6)
                } else if c4 == c5 && c9 == c8 && c5 != c2 && c5 != c0 {
                    p1a = interp(c5, c4)
                } else {
                    p1a = c5
                }

                let writePx = { (dx: Int, dy: Int, v: SIMD4<Int>) in
                    let o = (dy * outW + dx) * 4
                    dst[o] = clampU8(v[0])
                    dst[o + 1] = clampU8(v[1])
                    dst[o + 2] = clampU8(v[2])
                    dst[o + 3] = clampU8(v[3])
                }
                writePx(x * 2, y * 2, p1a)
                writePx(x * 2 + 1, y * 2, p1b)
                writePx(x * 2, y * 2 + 1, p2a)
                writePx(x * 2 + 1, y * 2 + 1, p2b)
            }
        }
        return makePixelBufferBGRA(dst, width: outW, height: outH)
    }

    // MARK: - 4. `xbr` (2x / 3x / 4x Edge-Directed Pixel-Art Scaler)

    public static func applyXBR(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        scale: Int = 3
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let factor = [2, 3, 4].contains(scale) ? scale : 3
        let w = input.width
        let h = input.height
        let src = extractPackedBGRA(input)
        let outW = w * factor
        let outH = h * factor
        var dst = [UInt8](repeating: 255, count: outW * outH * 4)

        @inline(__always)
        func px(_ x: Int, _ y: Int) -> SIMD4<Int> {
            let cx = max(0, min(w - 1, x))
            let cy = max(0, min(h - 1, y))
            let o = (cy * w + cx) * 4
            return SIMD4(Int(src[o]), Int(src[o + 1]), Int(src[o + 2]), Int(src[o + 3]))
        }

        @inline(__always)
        func yuvDist(_ a: SIMD4<Int>, _ b: SIMD4<Int>) -> Int {
            let dr = abs(a[2] - b[2])
            let dg = abs(a[1] - b[1])
            let db = abs(a[0] - b[0])
            let dy = (299 * dr + 587 * dg + 114 * db) / 1000
            let du = abs((a[0] - b[0]) - (a[1] - b[1])) / 2
            let dv = abs((a[2] - b[2]) - (a[1] - b[1])) / 2
            return 48 * dy + 7 * du + 6 * dv
        }

        @inline(__always)
        func blend(_ a: SIMD4<Int>, _ b: SIMD4<Int>, num: Int, den: Int) -> SIMD4<Int> {
            (a &* (den - num) &+ b &* num) / den
        }

        for y in 0..<h {
            for x in 0..<w {
                let e = px(x, y)
                let b = px(x, y - 1)
                let d = px(x - 1, y)
                let f = px(x + 1, y)
                let hh = px(x, y + 1)
                let a = px(x - 1, y - 1)
                let c = px(x + 1, y - 1)
                let g = px(x - 1, y + 1)
                let ii = px(x + 1, y + 1)

                // Fill output block with center pixel E first
                var block = [SIMD4<Int>](repeating: e, count: factor * factor)

                // Evaluate 4 diagonal corners using xBR weighted-distance edge test
                let corners: [(n1: SIMD4<Int>, n2: SIMD4<Int>, diag: SIMD4<Int>, idx: Int, adj1: Int, adj2: Int)] =
                    switch factor {
                    case 2:
                        [
                            (b, d, a, 0, 1, 2),
                            (b, f, c, 1, 0, 3),
                            (hh, d, g, 2, 0, 3),
                            (hh, f, ii, 3, 1, 2),
                        ]
                    case 3:
                        [
                            (b, d, a, 0, 1, 3),
                            (b, f, c, 2, 1, 5),
                            (hh, d, g, 6, 3, 7),
                            (hh, f, ii, 8, 5, 7),
                        ]
                    default:  // 4x
                        [
                            (b, d, a, 0, 1, 4),
                            (b, f, c, 3, 2, 7),
                            (hh, d, g, 12, 8, 13),
                            (hh, f, ii, 15, 11, 14),
                        ]
                    }

                for corner in corners {
                    let edgeAcross = yuvDist(e, corner.n1) + yuvDist(e, corner.n2)
                    let edgeAlong = yuvDist(corner.n1, corner.n2) * 2 + yuvDist(e, corner.diag)
                    if edgeAlong < edgeAcross {
                        let target = yuvDist(e, corner.n1) <= yuvDist(e, corner.n2) ? corner.n1 : corner.n2
                        block[corner.idx] = blend(e, target, num: 3, den: 4)
                        block[corner.adj1] = blend(e, target, num: 1, den: 4)
                        block[corner.adj2] = blend(e, target, num: 1, den: 4)
                    }
                }

                for dy in 0..<factor {
                    for dx in 0..<factor {
                        let v = block[dy * factor + dx]
                        let o = ((y * factor + dy) * outW + (x * factor + dx)) * 4
                        dst[o] = clampU8(v[0])
                        dst[o + 1] = clampU8(v[1])
                        dst[o + 2] = clampU8(v[2])
                        dst[o + 3] = clampU8(v[3])
                    }
                }
            }
        }
        return makePixelBufferBGRA(dst, width: outW, height: outH)
    }

    // MARK: - 5. `zoompan` (Ken Burns via Accelerate vImage)

    public static func applyZoomPan(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        zoom: Double,
        panX: Double,
        panY: Double,
        outWidth: Int,
        outHeight: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let inW = input.width
        let inH = input.height
        let z = max(1.0, zoom)
        let cropW = max(1, min(inW, Int((Double(inW) / z).rounded())))
        let cropH = max(1, min(inH, Int((Double(inH) / z).rounded())))
        let cx = max(0, min(inW - cropW, Int(panX.rounded())))
        let cy = max(0, min(inH - cropH, Int(panY.rounded())))

        let cropped = vImage.PixelBuffer<vImage.Interleaved8x4>(width: cropW, height: cropH)
        let rowBytes = cropW * 4
        input.withUnsafeVImageBuffer { src in
            cropped.withUnsafeVImageBuffer { dst in
                guard let sBase = src.data, let dBase = dst.data else { return }
                for y in 0..<cropH {
                    memcpy(
                        dBase.advanced(by: y * dst.rowBytes),
                        sBase.advanced(by: (cy + y) * src.rowBytes + cx * 4),
                        rowBytes
                    )
                }
            }
        }
        let targetW = max(1, outWidth)
        let targetH = max(1, outHeight)
        let scaled = vImage.PixelBuffer<vImage.Interleaved8x4>(width: targetW, height: targetH)
        cropped.scale(destination: scaled)
        return scaled
    }

    // MARK: - 6. `tile` (Contact Sheet)

    public static func applyTile(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        cols: Int,
        rows: Int,
        stageIndex: Int,
        state: TemporalStateBox
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let c = max(1, cols)
        let r = max(1, rows)
        let history = state.pushAndSnapshot(
            stageIndex: stageIndex, frame: extractPackedBGRA(input), maxHistory: c * r)
        let outW = w * c
        let outH = h * r
        var canvas = [UInt8](repeating: 0, count: outW * outH * 4)
        for i in stride(from: 3, to: canvas.count, by: 4) { canvas[i] = 255 }

        for (idx, frame) in history.enumerated() where idx < c * r {
            let tx = idx % c
            let ty = idx / c
            guard frame.count == w * h * 4 else { continue }
            for y in 0..<h {
                let srcStart = y * w * 4
                let dstStart = ((ty * h + y) * outW + tx * w) * 4
                for b in 0..<(w * 4) {
                    canvas[dstStart + b] = frame[srcStart + b]
                }
            }
        }
        return makePixelBufferBGRA(canvas, width: outW, height: outH)
    }

    // MARK: - 7. `tblend`, `tmix`, `tmedian`, `amplify`, `atadenoise`, `deflicker`

    public static func applyTBlend(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        mode: String,
        stageIndex: Int,
        state: TemporalStateBox
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let cur = extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return input }
        let prev = hist[0]
        var out = cur
        let m = mode.lowercased()
        for i in stride(from: 0, to: cur.count, by: 4) {
            for c in 0..<3 {
                let a = Int(cur[i + c])
                let b = Int(prev[i + c])
                let v: Int =
                    switch m {
                    case "addition": min(255, a + b)
                    case "difference": abs(a - b)
                    case "multiply": (a * b) / 255
                    case "screen": 255 - ((255 - a) * (255 - b)) / 255
                    case "darken": min(a, b)
                    case "lighten": max(a, b)
                    default: (a + b) / 2  // average
                    }
                out[i + c] = clampU8(v)
            }
        }
        return makePixelBufferBGRA(out, width: input.width, height: input.height)
    }

    public static func applyTMix(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        frames: Int,
        stageIndex: Int,
        state: TemporalStateBox
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let cur = extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: max(2, frames))
        let valid = hist.filter { $0.count == cur.count }
        guard valid.count >= 2 else { return input }
        var out = [UInt8](repeating: 255, count: cur.count)
        let n = valid.count
        for i in 0..<cur.count {
            var sum = 0
            for f in valid { sum += Int(f[i]) }
            out[i] = clampU8(sum / n)
        }
        return makePixelBufferBGRA(out, width: input.width, height: input.height)
    }

    public static func applyTMedian(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        radius: Int,
        stageIndex: Int,
        state: TemporalStateBox
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let cur = extractPackedBGRA(input)
        let win = max(3, radius * 2 + 1)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: win)
        let valid = hist.filter { $0.count == cur.count }
        guard valid.count >= 2 else { return input }
        var out = [UInt8](repeating: 255, count: cur.count)
        var vals = [UInt8](repeating: 0, count: valid.count)
        let mid = valid.count / 2
        for i in 0..<cur.count {
            for k in 0..<valid.count { vals[k] = valid[k][i] }
            vals.sort()
            out[i] = vals[mid]
        }
        return makePixelBufferBGRA(out, width: input.width, height: input.height)
    }

    public static func applyAmplify(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        radius: Int,
        factor: Double,
        threshold: Double,
        stageIndex: Int,
        state: TemporalStateBox
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let cur = extractPackedBGRA(input)
        let win = max(2, radius * 2 + 1)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: win)
        let valid = hist.filter { $0.count == cur.count }
        guard valid.count >= 2 else { return input }
        var out = cur
        let n = Double(valid.count)
        for i in stride(from: 0, to: cur.count, by: 4) {
            for c in 0..<3 {
                var sum = 0.0
                for f in valid { sum += Double(f[i + c]) }
                let avg = sum / n
                let diff = Double(cur[i + c]) - avg
                if abs(diff) <= threshold {
                    out[i + c] = clampU8(avg + diff * factor)
                }
            }
        }
        return makePixelBufferBGRA(out, width: input.width, height: input.height)
    }

    public static func applyATADenoise(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        size: Int,
        threshold: Double,
        stageIndex: Int,
        state: TemporalStateBox
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let cur = extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: max(3, size))
        let valid = hist.filter { $0.count == cur.count }
        guard valid.count >= 2 else { return input }
        let thresh = max(1.0, threshold * 255.0)
        var out = cur
        for i in stride(from: 0, to: cur.count, by: 4) {
            for c in 0..<3 {
                let center = Double(cur[i + c])
                var sum = center
                var count = 1.0
                for f in valid.dropLast() {
                    let v = Double(f[i + c])
                    if abs(v - center) <= thresh {
                        sum += v
                        count += 1.0
                    }
                }
                out[i + c] = clampU8(sum / count)
            }
        }
        return makePixelBufferBGRA(out, width: input.width, height: input.height)
    }

    public static func applyDeflicker(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        size: Int,
        stageIndex: Int,
        state: TemporalStateBox
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        var px = extractPackedBGRA(input)
        guard !px.isEmpty else { return input }
        var lumaSum = 0.0
        let nPix = px.count / 4
        for i in stride(from: 0, to: px.count, by: 4) {
            lumaSum += 0.114 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.299 * Double(px[i + 2])
        }
        let curMean = max(1.0, lumaSum / Double(max(1, nPix)))
        let targetMean = state.pushLumaAndAverage(stageIndex: stageIndex, meanLuma: curMean, window: max(2, size))
        let gain = max(0.5, min(2.0, targetMean / curMean))
        if abs(gain - 1.0) > 1e-4 {
            for i in stride(from: 0, to: px.count, by: 4) {
                px[i] = clampU8(Double(px[i]) * gain)
                px[i + 1] = clampU8(Double(px[i + 1]) * gain)
                px[i + 2] = clampU8(Double(px[i + 2]) * gain)
            }
        }
        return makePixelBufferBGRA(px, width: input.width, height: input.height)
    }

    // MARK: - 8. `deblock` (8x8 Block Boundary Deblocking Filter)

    public static func applyDeblock(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        blockSize: Int = 8,
        alpha: Double = 0.098,
        beta: Double = 0.05
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let bs = max(4, blockSize)
        var px = extractPackedBGRA(input)
        let aThr = alpha * 255.0
        let bThr = beta * 255.0

        // Vertical block edges
        for bx in stride(from: bs, to: w - 1, by: bs) {
            for y in 0..<h {
                for c in 0..<3 {
                    let p1 = Double(px[(y * w + max(0, bx - 2)) * 4 + c])
                    let p0 = Double(px[(y * w + (bx - 1)) * 4 + c])
                    let q0 = Double(px[(y * w + bx) * 4 + c])
                    let q1 = Double(px[(y * w + min(w - 1, bx + 1)) * 4 + c])
                    if abs(p0 - q0) < aThr && abs(p1 - p0) < bThr && abs(q1 - q0) < bThr {
                        let delta = (q0 - p0) * 0.35
                        px[(y * w + (bx - 1)) * 4 + c] = clampU8(p0 + delta)
                        px[(y * w + bx) * 4 + c] = clampU8(q0 - delta)
                    }
                }
            }
        }

        // Horizontal block edges
        for by in stride(from: bs, to: h - 1, by: bs) {
            for x in 0..<w {
                for c in 0..<3 {
                    let p1 = Double(px[(max(0, by - 2) * w + x) * 4 + c])
                    let p0 = Double(px[((by - 1) * w + x) * 4 + c])
                    let q0 = Double(px[(by * w + x) * 4 + c])
                    let q1 = Double(px[(min(h - 1, by + 1) * w + x) * 4 + c])
                    if abs(p0 - q0) < aThr && abs(p1 - p0) < bThr && abs(q1 - q0) < bThr {
                        let delta = (q0 - p0) * 0.35
                        px[((by - 1) * w + x) * 4 + c] = clampU8(p0 + delta)
                        px[(by * w + x) * 4 + c] = clampU8(q0 - delta)
                    }
                }
            }
        }
        return makePixelBufferBGRA(px, width: w, height: h)
    }

    // MARK: - 9. `chromanr` (YCbCr Chrominance Noise Reduction)

    public static func applyChromaNR(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: Double = 30.0,
        radius: Int = 2
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = extractPackedBGRA(input)
        let n = w * h
        var yPlane = [Double](repeating: 0, count: n)
        var cbPlane = [Double](repeating: 0, count: n)
        var crPlane = [Double](repeating: 0, count: n)

        for i in 0..<n {
            let b = Double(src[i * 4])
            let g = Double(src[i * 4 + 1])
            let r = Double(src[i * 4 + 2])
            yPlane[i] = 0.299 * r + 0.587 * g + 0.114 * b
            cbPlane[i] = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b
            crPlane[i] = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b
        }

        let rad = max(1, min(6, radius))
        var dst = src
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                let yc = yPlane[idx]
                let cbc = cbPlane[idx]
                let crc = crPlane[idx]
                var sumCb = cbc
                var sumCr = crc
                var cnt = 1.0
                let y0 = max(0, y - rad)
                let y1 = min(h - 1, y + rad)
                let x0 = max(0, x - rad)
                let x1 = min(w - 1, x + rad)
                for ny in y0...y1 {
                    for nx in x0...x1 where !(nx == x && ny == y) {
                        let ni = ny * w + nx
                        let dist = abs(yPlane[ni] - yc) + abs(cbPlane[ni] - cbc) + abs(crPlane[ni] - crc)
                        if dist <= threshold {
                            sumCb += cbPlane[ni]
                            sumCr += crPlane[ni]
                            cnt += 1.0
                        }
                    }
                }
                let cb = sumCb / cnt - 128.0
                let cr = sumCr / cnt - 128.0
                let r = yc + 1.402 * cr
                let g = yc - 0.344136 * cb - 0.714136 * cr
                let b = yc + 1.772 * cb
                dst[idx * 4 + 0] = clampU8(b)
                dst[idx * 4 + 1] = clampU8(g)
                dst[idx * 4 + 2] = clampU8(r)
            }
        }
        return makePixelBufferBGRA(dst, width: w, height: h)
    }

    // MARK: - 10. `yaepblur` (Integral-Image Edge-Preserving Blur)

    public static func applyYAEPBlur(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        radius: Int = 3,
        sigma: Double = 128.0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = extractPackedBGRA(input)
        var dst = src
        let r = max(1, min(32, radius))
        let sig = max(1.0, sigma)
        let sw = w + 1
        let sh = h + 1

        // Build integral images (I and I^2) per RGB channel for O(1) window variance
        for c in 0..<3 {
            var sat = [Double](repeating: 0, count: sw * sh)
            var satSq = [Double](repeating: 0, count: sw * sh)
            for y in 0..<h {
                var rowSum = 0.0
                var rowSq = 0.0
                for x in 0..<w {
                    let v = Double(src[(y * w + x) * 4 + c])
                    rowSum += v
                    rowSq += v * v
                    let idx = (y + 1) * sw + (x + 1)
                    sat[idx] = sat[y * sw + (x + 1)] + rowSum
                    satSq[idx] = satSq[y * sw + (x + 1)] + rowSq
                }
            }
            for y in 0..<h {
                let y0 = max(0, y - r)
                let y1 = min(h, y + r + 1)
                for x in 0..<w {
                    let x0 = max(0, x - r)
                    let x1 = min(w, x + r + 1)
                    let area = Double((x1 - x0) * (y1 - y0))
                    let sum = sat[y1 * sw + x1] - sat[y0 * sw + x1] - sat[y1 * sw + x0] + sat[y0 * sw + x0]
                    let sumSq = satSq[y1 * sw + x1] - satSq[y0 * sw + x1] - satSq[y1 * sw + x0] + satSq[y0 * sw + x0]
                    let mean = sum / area
                    let variance = max(0.0, sumSq / area - mean * mean)
                    let cur = Double(src[(y * w + x) * 4 + c])
                    // Edge-preserving Wiener blend: flat regions -> mean, high-variance edges -> original
                    let blended = (variance * cur + sig * mean) / (variance + sig)
                    dst[(y * w + x) * 4 + c] = clampU8(blended)
                }
            }
        }
        return makePixelBufferBGRA(dst, width: w, height: h)
    }

    // MARK: - 11. `waveform` (Broadcast Luminance Waveform Monitor)

    public static func applyWaveformMonitor(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let outH = 256
        let src = extractPackedBGRA(input)
        var counts = [Int](repeating: 0, count: w * outH)
        var maxCount = 1

        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let luma = Int(
                    (0.114 * Double(src[o]) + 0.587 * Double(src[o + 1]) + 0.299 * Double(src[o + 2])).rounded())
                let row = max(0, min(255, 255 - luma))
                let idx = row * w + x
                counts[idx] += 1
                if counts[idx] > maxCount { maxCount = counts[idx] }
            }
        }

        var dst = [UInt8](repeating: 0, count: w * outH * 4)
        let norm = 255.0 / log(Double(maxCount) + 1.0)
        for row in 0..<outH {
            let isGraticule = (row == 20 || row == 128 || row == 235)
            for x in 0..<w {
                let c = counts[row * w + x]
                let o = (row * w + x) * 4
                if c > 0 {
                    let intensity = clampU8(log(Double(c) + 1.0) * norm)
                    dst[o + 0] = UInt8(Int(intensity) / 3)
                    dst[o + 1] = intensity
                    dst[o + 2] = UInt8(Int(intensity) / 2)
                    dst[o + 3] = 255
                } else if isGraticule {
                    dst[o + 0] = 48
                    dst[o + 1] = 48
                    dst[o + 2] = 48
                    dst[o + 3] = 255
                } else {
                    dst[o + 3] = 255
                }
            }
        }
        return makePixelBufferBGRA(dst, width: w, height: outH)
    }

    // MARK: - 12. `vectorscope` (Broadcast Cb/Cr Chroma Vectorscope 256x256)

    public static func applyVectorscope(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let size = 256
        let src = extractPackedBGRA(input)
        var hist = [Int](repeating: 0, count: size * size)
        var maxVal = 1

        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let b = Double(src[i])
            let g = Double(src[i + 1])
            let r = Double(src[i + 2])
            let cb = max(0, min(255, Int((128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b).rounded())))
            let cr = max(0, min(255, Int((128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b).rounded())))
            let idx = (255 - cr) * size + cb
            hist[idx] += 1
            if hist[idx] > maxVal { maxVal = hist[idx] }
        }

        var dst = [UInt8](repeating: 0, count: size * size * 4)
        let norm = 255.0 / log(Double(maxVal) + 1.0)
        for y in 0..<size {
            for x in 0..<size {
                let o = (y * size + x) * 4
                let c = hist[y * size + x]
                let dx = Double(x - 128)
                let dy = Double(y - 128)
                let dist = sqrt(dx * dx + dy * dy)
                if c > 0 {
                    let intensity = log(Double(c) + 1.0) * norm / 255.0
                    let cb = Double(x) - 128.0
                    let cr = Double(255 - y) - 128.0
                    let luma = 180.0 * intensity + 60.0
                    dst[o + 0] = clampU8(luma + 1.772 * cb)
                    dst[o + 1] = clampU8(luma - 0.344136 * cb - 0.714136 * cr)
                    dst[o + 2] = clampU8(luma + 1.402 * cr)
                    dst[o + 3] = 255
                } else if x == 128 || y == 128 || abs(dist - 96.0) < 0.8 {
                    dst[o + 0] = 56
                    dst[o + 1] = 56
                    dst[o + 2] = 56
                    dst[o + 3] = 255
                } else {
                    dst[o + 3] = 255
                }
            }
        }
        return makePixelBufferBGRA(dst, width: size, height: size)
    }

    // MARK: - 13. `perspective` (4-Corner Projective Homography Warp)

    public static func applyPerspective(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        x0: Double, y0: Double,
        x1: Double, y1: Double,
        x2: Double, y2: Double,
        x3: Double, y3: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = extractPackedBGRA(input)
        var dst = [UInt8](repeating: 0, count: w * h * 4)

        // Bilinear/projective mapping from unit square (u, v) in [0, 1]^2 to quad (x0,y0)-(x1,y1)-(x2,y2)-(x3,y3)
        // Solve exact 3x3 homography mapping (0,0)->(x0,y0), (1,0)->(x1,y1), (0,1)->(x2,y2), (1,1)->(x3,y3)
        let dx1 = x1 - x3
        let dx2 = x2 - x3
        let sx = x0 - x1 - x2 + x3
        let dy1 = y1 - y3
        let dy2 = y2 - y3
        let sy = y0 - y1 - y2 + y3
        let det = dx1 * dy2 - dx2 * dy1

        let g: Double
        let hh: Double
        if abs(det) > 1e-9 {
            g = (sx * dy2 - dx2 * sy) / det
            hh = (dx1 * sy - sx * dy1) / det
        } else {
            g = 0
            hh = 0
        }
        let a = x1 - x0 + g * x1
        let b = x2 - x0 + hh * x2
        let c = x0
        let d = y1 - y0 + g * y1
        let e = y2 - y0 + hh * y2
        let f = y0

        let invW = 1.0 / Double(max(1, w - 1))
        let invH = 1.0 / Double(max(1, h - 1))

        for y in 0..<h {
            let v = Double(y) * invH
            for x in 0..<w {
                let u = Double(x) * invW
                let denom = g * u + hh * v + 1.0
                guard abs(denom) > 1e-9 else { continue }
                let sxPos = (a * u + b * v + c) / denom
                let syPos = (d * u + e * v + f) / denom
                let o = (y * w + x) * 4
                if sxPos >= 0 && sxPos <= Double(w - 1) && syPos >= 0 && syPos <= Double(h - 1) {
                    let ix = Int(floor(sxPos))
                    let iy = Int(floor(syPos))
                    let fx = sxPos - Double(ix)
                    let fy = syPos - Double(iy)
                    let ix1 = min(w - 1, ix + 1)
                    let iy1 = min(h - 1, iy + 1)
                    let o00 = (iy * w + ix) * 4
                    let o10 = (iy * w + ix1) * 4
                    let o01 = (iy1 * w + ix) * 4
                    let o11 = (iy1 * w + ix1) * 4
                    for ch in 0..<4 {
                        let top = Double(src[o00 + ch]) * (1 - fx) + Double(src[o10 + ch]) * fx
                        let bot = Double(src[o01 + ch]) * (1 - fx) + Double(src[o11 + ch]) * fx
                        dst[o + ch] = clampU8(top * (1 - fy) + bot * fy)
                    }
                } else {
                    dst[o + 3] = 255
                }
            }
        }
        return makePixelBufferBGRA(dst, width: w, height: h)
    }

    // MARK: - 14. `v360` (360° Equirectangular <-> Flat/Stereographic Projection)

    public static func applyV360(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        outputProj: String = "flat",
        yawDeg: Double = 0.0,
        pitchDeg: Double = 0.0,
        rollDeg: Double = 0.0,
        fovDeg: Double = 90.0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = extractPackedBGRA(input)
        var dst = [UInt8](repeating: 255, count: w * h * 4)

        let yaw = yawDeg * .pi / 180.0
        let pitch = pitchDeg * .pi / 180.0
        let roll = rollDeg * .pi / 180.0
        let cy = cos(yaw)
        let sy = sin(yaw)
        let cp = cos(pitch)
        let sp = sin(pitch)
        let cr = cos(roll)
        let sr = sin(roll)
        let fov = max(10.0, min(170.0, fovDeg)) * .pi / 180.0
        let tanHalf = tan(fov * 0.5)
        let aspect = Double(w) / Double(max(1, h))
        let isStereo = outputProj.lowercased().hasPrefix("sg") || outputProj.lowercased().hasPrefix("stereo")
        let isEquirect = outputProj.lowercased().hasPrefix("e")

        for y in 0..<h {
            let ny = 1.0 - 2.0 * (Double(y) + 0.5) / Double(h)
            for x in 0..<w {
                let nx = 2.0 * (Double(x) + 0.5) / Double(w) - 1.0
                var vx: Double
                var vy: Double
                var vz: Double

                if isEquirect {
                    let lon = nx * .pi
                    let lat = ny * (.pi * 0.5)
                    vx = cos(lat) * sin(lon)
                    vy = sin(lat)
                    vz = cos(lat) * cos(lon)
                } else if isStereo {
                    let sx = nx * tanHalf * aspect
                    let sy = ny * tanHalf
                    let r2 = sx * sx + sy * sy
                    let denom = 1.0 + r2
                    vx = 2.0 * sx / denom
                    vy = 2.0 * sy / denom
                    vz = (1.0 - r2) / denom
                } else {
                    // Rectilinear / flat pinhole camera
                    vx = nx * tanHalf * aspect
                    vy = ny * tanHalf
                    vz = 1.0
                    let invLen = 1.0 / sqrt(vx * vx + vy * vy + vz * vz)
                    vx *= invLen
                    vy *= invLen
                    vz *= invLen
                }

                // Apply roll (Z), pitch (X), yaw (Y)
                let rx = vx * cr - vy * sr
                let ry = vx * sr + vy * cr
                let px1 = rx
                let py1 = ry * cp - vz * sp
                let pz1 = ry * sp + vz * cp
                let fx = px1 * cy + pz1 * sy
                let fy = py1
                let fz = -px1 * sy + pz1 * cy

                let lon = atan2(fx, fz)  // [-pi, pi]
                let lat = asin(max(-1.0, min(1.0, fy)))  // [-pi/2, pi/2]
                let u = ((lon / (2.0 * .pi)) + 0.5) * Double(w - 1)
                let v = (0.5 - (lat / .pi)) * Double(h - 1)

                let ix = max(0, min(w - 1, Int(u.rounded())))
                let iy = max(0, min(h - 1, Int(v.rounded())))
                let so = (iy * w + ix) * 4
                let doff = (y * w + x) * 4
                dst[doff + 0] = src[so + 0]
                dst[doff + 1] = src[so + 1]
                dst[doff + 2] = src[so + 2]
                dst[doff + 3] = src[so + 3]
            }
        }
        return makePixelBufferBGRA(dst, width: w, height: h)
    }

    // MARK: - 15. `xpsnr` (Perceptually Weighted PSNR)

    public static func computeXPSNR(
        _ a: vImage.PixelBuffer<vImage.Interleaved8x4>,
        _ b: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> Double {
        let w = min(a.width, b.width)
        let h = min(a.height, b.height)
        guard w > 0, h > 0 else { return .infinity }
        let pxA = extractPackedBGRA(a)
        let pxB = extractPackedBGRA(b)

        // Block-based spatial activity weighting (matching perceptual XPSNR concept)
        let blockSize = 8
        var weightedSSE = 0.0
        var totalWeight = 0.0
        for by in stride(from: 0, to: h, by: blockSize) {
            let yEnd = min(h, by + blockSize)
            for bx in stride(from: 0, to: w, by: blockSize) {
                let xEnd = min(w, bx + blockSize)
                var sumLuma = 0.0
                var sumLumaSq = 0.0
                var blockSSE = 0.0
                var count = 0.0
                for y in by..<yEnd {
                    for x in bx..<xEnd {
                        let oa = (y * a.width + x) * 4
                        let ob = (y * b.width + x) * 4
                        let ya = 0.114 * Double(pxA[oa]) + 0.587 * Double(pxA[oa + 1]) + 0.299 * Double(pxA[oa + 2])
                        let yb = 0.114 * Double(pxB[ob]) + 0.587 * Double(pxB[ob + 1]) + 0.299 * Double(pxB[ob + 2])
                        sumLuma += ya
                        sumLumaSq += ya * ya
                        let d = ya - yb
                        blockSSE += d * d
                        count += 1.0
                    }
                }
                let mean = sumLuma / max(1.0, count)
                let activity = sqrt(max(0.0, sumLumaSq / max(1.0, count) - mean * mean))
                // High-texture blocks mask noise (lower perceptual weight); smooth blocks weight higher
                let weight = 1.0 / (1.0 + 0.02 * activity)
                weightedSSE += weight * blockSSE
                totalWeight += weight * count
            }
        }
        let wMSE = weightedSSE / max(1.0, totalWeight)
        return wMSE <= 1e-12 ? .infinity : 10.0 * log10((255.0 * 255.0) / wMSE)
    }

    // MARK: - 16. Audio `channelmap`

    public static func applyChannelMap(
        _ samples: [Float],
        channels: Int,
        mapping: [Int]
    ) -> [Float] {
        guard channels > 0, !mapping.isEmpty, !samples.isEmpty else { return samples }
        let frames = samples.count / channels
        let outCh = channels
        var out = [Float](repeating: 0, count: frames * outCh)
        for f in 0..<frames {
            let base = f * channels
            for dstCh in 0..<outCh {
                let srcCh = dstCh < mapping.count ? mapping[dstCh] : dstCh
                if srcCh >= 0 && srcCh < channels {
                    out[base + dstCh] = samples[base + srcCh]
                }
            }
        }
        return out
    }

    // MARK: - 17. Audio `superequalizer` (18-Band Graphic EQ via vDSP.Biquad)

    public static let superEQBandsHz: [Double] = [
        65, 92, 131, 185, 262, 370, 523, 740, 1_047,
        1_480, 2_093, 2_960, 4_186, 5_920, 8_372, 11_840, 16_744, 20_000,
    ]

    public static func applySuperEqualizer(
        _ samples: [Float],
        bandGainsLinear: [Double],
        sampleRate: Double,
        channels: Int
    ) -> [Float] {
        guard !samples.isEmpty, sampleRate > 0, channels > 0 else { return samples }
        var cur = samples
        let nBands = min(superEQBandsHz.count, bandGainsLinear.count)
        for b in 0..<nBands {
            let lin = max(0.01, min(20.0, bandGainsLinear[b]))
            if abs(lin - 1.0) < 1e-4 { continue }
            let freq = superEQBandsHz[b]
            if freq >= sampleRate * 0.48 { continue }
            let gainDB = 20.0 * log10(lin)
            let a = pow(10.0, gainDB / 40.0)
            let w0 = 2.0 * .pi * freq / sampleRate
            let alpha = sin(w0) / (2.0 * 2.0)  // Q = 2.0 for 1/2-octave graphic EQ bands
            let cw = cos(w0)
            let b0 = 1.0 + alpha * a
            let b1 = -2.0 * cw
            let b2 = 1.0 - alpha * a
            let a0 = 1.0 + alpha / a
            let a1 = -2.0 * cw
            let a2 = 1.0 - alpha / a
            let coeffs = [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
            if var bq = vDSP.Biquad(
                coefficients: coeffs,
                channelCount: vDSP_Length(channels),
                sectionCount: 1,
                ofType: Float.self
            ) {
                cur = bq.apply(input: cur)
            }
        }
        return cur
    }

    // MARK: - 18. Audio `aspectralstats` (vDSP Radix-2 FFT Spectral Descriptors)

    public struct SpectralStats: Sendable {
        public let centroidHz: Double
        public let flatness: Double
        public let rolloffHz: Double
        public let crest: Double
        public let entropy: Double
        public let flux: Double
    }

    public static func computeSpectralStats(
        _ samples: [Float],
        sampleRate: Double,
        channels: Int
    ) -> SpectralStats {
        let ch = max(1, channels)
        let frameCount = samples.count / ch
        guard frameCount >= 32 else {
            return SpectralStats(centroidHz: 0, flatness: 0, rolloffHz: 0, crest: 0, entropy: 0, flux: 0)
        }
        let fftSize = 1024
        let log2n = vDSP_Length(10)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return SpectralStats(centroidHz: 0, flatness: 0, rolloffHz: 0, crest: 0, entropy: 0, flux: 0)
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let half = fftSize / 2
        var accumMag = [Double](repeating: 0, count: half)
        var prevMag = [Double](repeating: 0, count: half)
        var totalFlux = 0.0
        var numHops = 0

        let hop = fftSize / 2
        var realp = [Float](repeating: 0, count: half)
        var imagp = [Float](repeating: 0, count: half)
        var block = [Float](repeating: 0, count: fftSize)

        var start = 0
        while start < frameCount {
            for i in 0..<fftSize {
                let idx = start + i
                if idx < frameCount {
                    var sum: Float = 0
                    for c in 0..<ch { sum += samples[idx * ch + c] }
                    block[i] = (sum / Float(ch)) * window[i]
                } else {
                    block[i] = 0
                }
            }

            realp.withUnsafeMutableBufferPointer { rBuf in
                imagp.withUnsafeMutableBufferPointer { iBuf in
                    var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                    block.withUnsafeBufferPointer { bBuf in
                        bBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                }
            }

            var hopFlux = 0.0
            for k in 0..<half {
                let mag = sqrt(Double(realp[k] * realp[k] + imagp[k] * imagp[k]))
                accumMag[k] += mag
                if numHops > 0 {
                    let d = mag - prevMag[k]
                    hopFlux += d * d
                }
                prevMag[k] = mag
            }
            if numHops > 0 { totalFlux += sqrt(hopFlux) }
            numHops += 1
            if start + fftSize >= frameCount { break }
            start += hop
        }

        let invHops = 1.0 / Double(max(1, numHops))
        let meanMag = accumMag.map { $0 * invHops }
        let sumMag = meanMag.reduce(0.0, +)
        guard sumMag > 1e-12 else {
            return SpectralStats(centroidHz: 0, flatness: 0, rolloffHz: 0, crest: 0, entropy: 0, flux: 0)
        }

        let binHz = sampleRate / Double(fftSize)
        var weightedFreq = 0.0
        var logSum = 0.0
        var peakMag = 0.0
        var entropy = 0.0
        var cumMag = 0.0
        var rolloffHz = sampleRate * 0.5
        let rolloffTarget = 0.85 * sumMag
        var foundRolloff = false

        for k in 0..<half {
            let m = meanMag[k]
            let f = Double(k) * binHz
            weightedFreq += f * m
            logSum += log(max(1e-12, m))
            if m > peakMag { peakMag = m }
            let p = m / sumMag
            if p > 1e-12 { entropy -= p * log2(p) }
            cumMag += m
            if !foundRolloff && cumMag >= rolloffTarget {
                rolloffHz = f
                foundRolloff = true
            }
        }

        let meanAri = sumMag / Double(half)
        let geomMean = exp(logSum / Double(half))
        let flatness = geomMean / max(1e-12, meanAri)
        let crest = peakMag / max(1e-12, meanAri)
        let centroid = weightedFreq / sumMag
        let avgFlux = numHops > 1 ? totalFlux / Double(numHops - 1) : 0.0

        return SpectralStats(
            centroidHz: centroid,
            flatness: flatness,
            rolloffHz: rolloffHz,
            crest: crest,
            entropy: entropy / log2(Double(half)),
            flux: avgFlux
        )
    }

    // MARK: - 19. Audio `anlmdn` (Non-Local Means Broadband Audio Denoiser)

    public static func applyANLMDN(
        _ samples: [Float],
        channels: Int,
        strength: Float = 0.01,
        patchRadius: Int = 4,
        searchRadius: Int = 24
    ) -> [Float] {
        let ch = max(1, channels)
        let frames = samples.count / ch
        guard frames > 16 else { return samples }
        let p = max(1, min(8, patchRadius))
        let r = max(4, min(48, searchRadius))
        let invH2: Float = 1.0 / max(1e-7, strength * strength * Float(2 * p + 1))
        var out = samples

        for c in 0..<ch {
            var chIn = [Float](repeating: 0, count: frames)
            for i in 0..<frames { chIn[i] = samples[i * ch + c] }
            for i in 0..<frames {
                var wSum: Float = 1.0
                var vSum: Float = chIn[i]
                let jMin = max(p, i - r)
                let jMax = min(frames - 1 - p, i + r)
                if i >= p && i < frames - p && jMin <= jMax {
                    for j in jMin...jMax where j != i {
                        var dist2: Float = 0
                        for k in -p...p {
                            let d = chIn[i + k] - chIn[j + k]
                            dist2 += d * d
                        }
                        let w = exp(-dist2 * invH2)
                        wSum += w
                        vSum += w * chIn[j]
                    }
                }
                out[i * ch + c] = vSum / wSum
            }
        }
        return out
    }

    // MARK: - 20. Audio `firequalizer` (Linear-Phase Frequency-Curve FIR EQ via vDSP_conv)

    public static func buildFIREqualizerKernel(
        gainEntries: [(freqHz: Double, gainDB: Double)],
        sampleRate: Double,
        taps: Int = 129
    ) -> [Float] {
        let n = max(17, taps | 1)
        let half = n / 2
        let sorted = gainEntries.sorted { $0.freqHz < $1.freqHz }
        let nyquist = sampleRate * 0.5
        let m = 256  // frequency grid resolution

        func interpGainLinear(_ freq: Double) -> Double {
            guard !sorted.isEmpty else { return 1.0 }
            if freq <= sorted.first!.freqHz { return pow(10.0, sorted.first!.gainDB / 20.0) }
            if freq >= sorted.last!.freqHz { return pow(10.0, sorted.last!.gainDB / 20.0) }
            for i in 0..<(sorted.count - 1) {
                let a = sorted[i]
                let b = sorted[i + 1]
                if freq >= a.freqHz && freq <= b.freqHz {
                    let t = (freq - a.freqHz) / max(1e-9, b.freqHz - a.freqHz)
                    let db = a.gainDB * (1.0 - t) + b.gainDB * t
                    return pow(10.0, db / 20.0)
                }
            }
            return 1.0
        }

        // Cosine-series Type-I linear-phase FIR synthesis + Hann window
        var kernel = [Float](repeating: 0, count: n)
        for k in 0..<n {
            let offset = Double(k - half)
            var sum = 0.0
            for bin in 0...m {
                let fNorm = Double(bin) / Double(m)
                let g = interpGainLinear(fNorm * nyquist)
                let w: Double = (bin == 0 || bin == m) ? 0.5 : 1.0
                sum += w * g * cos(.pi * fNorm * offset)
            }
            let hVal = sum / Double(m)
            let win = 0.5 * (1.0 - cos(2.0 * .pi * Double(k) / Double(n - 1)))
            kernel[k] = Float(hVal * win)
        }
        return kernel
    }

    public static func applyFIREqualizer(
        _ samples: [Float],
        kernel: [Float],
        channels: Int
    ) -> [Float] {
        let ch = max(1, channels)
        let frames = samples.count / ch
        guard frames >= kernel.count, !kernel.isEmpty else { return samples }
        let half = kernel.count / 2
        var out = [Float](repeating: 0, count: samples.count)
        let revKernel = Array(kernel.reversed())

        for c in 0..<ch {
            var padded = [Float](repeating: 0, count: frames + kernel.count - 1)
            for i in 0..<frames { padded[i + half] = samples[i * ch + c] }
            var conv = [Float](repeating: 0, count: frames)
            vDSP_conv(padded, 1, revKernel, 1, &conv, 1, vDSP_Length(frames), vDSP_Length(kernel.count))
            for i in 0..<frames { out[i * ch + c] = conv[i] }
        }
        return out
    }

    // MARK: - 21. Audio `mcompand` (3-Band Multiband Compander)

    public static func applyMultibandCompand(
        _ samples: [Float],
        sampleRate: Double,
        channels: Int,
        lowCrossoverHz: Double = 250.0,
        highCrossoverHz: Double = 2_500.0
    ) -> [Float] {
        guard !samples.isEmpty, sampleRate > 1000, channels > 0 else { return samples }
        func biquadFilter(_ input: [Float], isLowpass: Bool, freq: Double) -> [Float] {
            let clamped = max(20.0, min(sampleRate * 0.45, freq))
            let w0 = 2.0 * .pi * clamped / sampleRate
            let cw = cos(w0)
            let alpha = sin(w0) / (2.0 * 0.70710678)
            let a0 = 1.0 + alpha
            let coeffs: [Double] =
                if isLowpass {
                    [((1 - cw) / 2) / a0, (1 - cw) / a0, ((1 - cw) / 2) / a0, (-2 * cw) / a0, (1 - alpha) / a0]
                } else {
                    [((1 + cw) / 2) / a0, -(1 + cw) / a0, ((1 + cw) / 2) / a0, (-2 * cw) / a0, (1 - alpha) / a0]
                }
            if var bq = vDSP.Biquad(
                coefficients: coeffs, channelCount: vDSP_Length(channels), sectionCount: 1, ofType: Float.self)
            {
                return bq.apply(input: input)
            }
            return input
        }

        func compandBand(_ band: [Float], threshold: Float, ratio: Float) -> [Float] {
            var out = band
            var env: Float = 0
            let atk: Float = 0.01
            let rel: Float = 0.001
            for i in 0..<out.count {
                let a = abs(out[i])
                env = a > env ? (env + atk * (a - env)) : (env + rel * (a - env))
                if env > threshold {
                    let over = env / max(1e-6, threshold)
                    let gain = pow(over, (1.0 / ratio) - 1.0)
                    out[i] *= gain
                }
            }
            return out
        }

        let low = biquadFilter(samples, isLowpass: true, freq: lowCrossoverHz)
        let midHigh = biquadFilter(samples, isLowpass: false, freq: lowCrossoverHz)
        let mid = biquadFilter(midHigh, isLowpass: true, freq: highCrossoverHz)
        let high = biquadFilter(midHigh, isLowpass: false, freq: highCrossoverHz)

        let cLow = compandBand(low, threshold: 0.25, ratio: 3.0)
        let cMid = compandBand(mid, threshold: 0.25, ratio: 2.5)
        let cHigh = compandBand(high, threshold: 0.20, ratio: 3.5)

        var out = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            out[i] = max(-1.0, min(1.0, cLow[i] + cMid[i] + cHigh[i]))
        }
        return out
    }

    // MARK: - 22. Dual-Stream `sidechaincompress`, `sidechaingate`, `anlms`

    public static func applySidechainCompress(
        main: [Float],
        sidechain: [Float],
        sampleRate: Double,
        channels: Int,
        threshold: Float = 0.125,
        ratio: Float = 4.0,
        attackMs: Double = 20.0,
        releaseMs: Double = 250.0,
        makeup: Float = 1.0
    ) -> [Float] {
        let ch = max(1, channels)
        let frames = main.count / ch
        let scFrames = sidechain.count / ch
        let atkCoeff = Float(exp(-1.0 / max(1.0, sampleRate * attackMs / 1000.0)))
        let relCoeff = Float(exp(-1.0 / max(1.0, sampleRate * releaseMs / 1000.0)))
        var out = main
        var env: Float = 0

        for f in 0..<frames {
            var scLevel: Float = 0
            if f < scFrames {
                for c in 0..<ch { scLevel = max(scLevel, abs(sidechain[f * ch + c])) }
            }
            env =
                scLevel > env
                ? (atkCoeff * env + (1 - atkCoeff) * scLevel) : (relCoeff * env + (1 - relCoeff) * scLevel)
            let gain: Float
            if env > threshold {
                gain = pow(env / max(1e-7, threshold), (1.0 / max(1.0, ratio)) - 1.0) * makeup
            } else {
                gain = makeup
            }
            for c in 0..<ch {
                out[f * ch + c] = max(-1.0, min(1.0, main[f * ch + c] * gain))
            }
        }
        return out
    }

    public static func applySidechainGate(
        main: [Float],
        sidechain: [Float],
        sampleRate: Double,
        channels: Int,
        threshold: Float = 0.125,
        ratio: Float = 2.0,
        attackMs: Double = 20.0,
        releaseMs: Double = 250.0
    ) -> [Float] {
        let ch = max(1, channels)
        let frames = main.count / ch
        let scFrames = sidechain.count / ch
        let atkCoeff = Float(exp(-1.0 / max(1.0, sampleRate * attackMs / 1000.0)))
        let relCoeff = Float(exp(-1.0 / max(1.0, sampleRate * releaseMs / 1000.0)))
        var out = main
        var env: Float = 0

        for f in 0..<frames {
            var scLevel: Float = 0
            if f < scFrames {
                for c in 0..<ch { scLevel = max(scLevel, abs(sidechain[f * ch + c])) }
            }
            env =
                scLevel > env
                ? (atkCoeff * env + (1 - atkCoeff) * scLevel) : (relCoeff * env + (1 - relCoeff) * scLevel)
            let gain: Float
            if env < threshold {
                gain = pow(max(1e-6, env) / max(1e-6, threshold), max(1.0, ratio) - 1.0)
            } else {
                gain = 1.0
            }
            for c in 0..<ch {
                out[f * ch + c] = main[f * ch + c] * gain
            }
        }
        return out
    }

    public static func applyANLMS(
        primary: [Float],
        reference: [Float],
        order: Int = 32,
        mu: Float = 0.25,
        eps: Float = 1e-4
    ) -> [Float] {
        let n = min(primary.count, reference.count)
        guard n > 0 else { return primary }
        let l = max(2, min(256, order))
        var weights = [Float](repeating: 0, count: l)
        var xBuf = [Float](repeating: 0, count: l)
        var out = primary

        for i in 0..<n {
            // Shift reference delay line
            for k in stride(from: l - 1, through: 1, by: -1) { xBuf[k] = xBuf[k - 1] }
            xBuf[0] = reference[i]
            var yHat: Float = 0
            var normSq: Float = eps
            for k in 0..<l {
                yHat += weights[k] * xBuf[k]
                normSq += xBuf[k] * xBuf[k]
            }
            let err = primary[i] - yHat
            let step = (mu / normSq) * err
            for k in 0..<l {
                weights[k] += step * xBuf[k]
            }
            out[i] = max(-1.0, min(1.0, err))
        }
        return out
    }

    // MARK: - 23. Audio-to-Video Visualizers (`showspectrum`, `showspectrumpic`, `showwavespic`, `showvolume`)

    private static func infernoColor(_ t: Double) -> (b: UInt8, g: UInt8, r: UInt8) {
        let v = max(0.0, min(1.0, t))
        // Smooth perceptually uniform inferno-like ramp
        let r = min(1.0, max(0.0, 1.5 * v - 0.1))
        let g = min(1.0, max(0.0, pow(v, 1.8)))
        let b = min(1.0, max(0.0, sin(v * .pi) * 0.8 + (v > 0.85 ? (v - 0.85) * 6.0 : 0.0)))
        return (clampU8(b * 255.0), clampU8(g * 255.0), clampU8(r * 255.0))
    }

    public static func renderSpectrogramFrame(
        samples: [Float],
        channels: Int,
        width: Int,
        height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = max(16, width)
        let h = max(16, height)
        let ch = max(1, channels)
        let frames = samples.count / ch
        let fftSize = 512
        let log2n = vDSP_Length(9)
        let half = fftSize / 2
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 3, to: bgra.count, by: 4) { bgra[i] = 255 }

        guard frames > 0, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return makePixelBufferBGRA(bgra, width: w, height: h)
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        var block = [Float](repeating: 0, count: fftSize)
        var realp = [Float](repeating: 0, count: half)
        var imagp = [Float](repeating: 0, count: half)

        for col in 0..<w {
            let centerFrame = (col * frames) / max(1, w)
            for i in 0..<fftSize {
                let idx = centerFrame + i - half
                if idx >= 0 && idx < frames {
                    var s: Float = 0
                    for c in 0..<ch { s += samples[idx * ch + c] }
                    block[i] = (s / Float(ch)) * window[i]
                } else {
                    block[i] = 0
                }
            }
            realp.withUnsafeMutableBufferPointer { rBuf in
                imagp.withUnsafeMutableBufferPointer { iBuf in
                    var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                    block.withUnsafeBufferPointer { bBuf in
                        bBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                }
            }
            for row in 0..<h {
                let bin = min(half - 1, ((h - 1 - row) * half) / max(1, h))
                let mag = sqrt(Double(realp[bin] * realp[bin] + imagp[bin] * imagp[bin])) / Double(half)
                let db = 20.0 * log10(max(1e-6, mag))
                let norm = max(0.0, min(1.0, (db + 90.0) / 90.0))
                let c = infernoColor(norm)
                let o = (row * w + col) * 4
                bgra[o + 0] = c.b
                bgra[o + 1] = c.g
                bgra[o + 2] = c.r
                bgra[o + 3] = 255
            }
        }
        return makePixelBufferBGRA(bgra, width: w, height: h)
    }

    public static func renderWavesPicFrame(
        samples: [Float],
        channels: Int,
        width: Int,
        height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = max(16, width)
        let h = max(16, height)
        let ch = max(1, channels)
        let frames = samples.count / ch
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 3, to: bgra.count, by: 4) { bgra[i] = 255 }
        guard frames > 0 else { return makePixelBufferBGRA(bgra, width: w, height: h) }

        let midY = h / 2
        for x in 0..<w {
            let f0 = (x * frames) / w
            let f1 = max(f0 + 1, ((x + 1) * frames) / w)
            var lo: Float = 0
            var hi: Float = 0
            for f in f0..<min(frames, f1) {
                var s: Float = 0
                for c in 0..<ch { s += samples[f * ch + c] }
                s /= Float(ch)
                lo = min(lo, s)
                hi = max(hi, s)
            }
            let yTop = max(0, min(h - 1, Int(((1.0 - Double(hi)) * 0.5 * Double(h - 1)).rounded())))
            let yBot = max(0, min(h - 1, Int(((1.0 - Double(lo)) * 0.5 * Double(h - 1)).rounded())))
            let a = min(yTop, yBot)
            let b = max(yTop, yBot)
            for y in a...b {
                let o = (y * w + x) * 4
                bgra[o + 0] = 255
                bgra[o + 1] = 200
                bgra[o + 2] = 64
                bgra[o + 3] = 255
            }
            let midOff = (midY * w + x) * 4
            if bgra[midOff + 1] == 0 {
                bgra[midOff + 0] = 40
                bgra[midOff + 1] = 40
                bgra[midOff + 2] = 40
            }
        }
        return makePixelBufferBGRA(bgra, width: w, height: h)
    }

    public static func renderVolumeMeterFrame(
        chunkSamples: [Float],
        channels: Int,
        width: Int,
        height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = max(32, width)
        let h = max(16, height)
        let ch = max(1, channels)
        let frames = chunkSamples.count / ch
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 3, to: bgra.count, by: 4) { bgra[i] = 255 }

        let barH = max(4, h / ch)
        for c in 0..<ch {
            var peak: Float = 0
            for f in 0..<frames {
                peak = max(peak, abs(chunkSamples[f * ch + c]))
            }
            let db = 20.0 * log10(max(1e-5, Double(peak)))
            let norm = max(0.0, min(1.0, (db + 60.0) / 60.0))
            let fillW = Int((norm * Double(w)).rounded())
            let y0 = c * barH + 1
            let y1 = min(h, (c + 1) * barH - 1)
            guard y0 < y1 else { continue }
            for y in y0..<y1 {
                for x in 0..<fillW {
                    let frac = Double(x) / Double(w)
                    let o = (y * w + x) * 4
                    if frac > 0.85 {
                        bgra[o + 0] = 40
                        bgra[o + 1] = 40
                        bgra[o + 2] = 240  // Red clip zone
                    } else if frac > 0.65 {
                        bgra[o + 0] = 40
                        bgra[o + 1] = 220
                        bgra[o + 2] = 240  // Yellow
                    } else {
                        bgra[o + 0] = 60
                        bgra[o + 1] = 220
                        bgra[o + 2] = 60  // Green
                    }
                }
            }
        }
        return makePixelBufferBGRA(bgra, width: w, height: h)
    }

    // MARK: - 24. Lavfi FIR Sources (`afdelaysrc`, `afirsrc`)

    public static func generateAFDelaySamples(
        delaySamples: Double,
        taps: Int,
        frameCount: Int,
        channels: Int
    ) -> [Float] {
        let n = max(1, taps)
        let d = delaySamples
        var coeff = [Double](repeating: 0, count: n)
        let halfWin = max(1.0, Double(n) * 0.5)
        var sum = 0.0
        for i in 0..<n {
            let x = Double(i) - d
            let sincVal: Double = abs(x) < 1e-9 ? 1.0 : sin(.pi * x) / (.pi * x)
            let win: Double = abs(x) <= halfWin ? 0.5 * (1.0 + cos(.pi * x / halfWin)) : 0.0
            coeff[i] = sincVal * win
            sum += coeff[i]
        }
        let inv = abs(sum) > 1e-9 ? 1.0 / sum : 1.0
        var out = [Float](repeating: 0, count: frameCount * channels)
        let limit = min(frameCount, n)
        for f in 0..<limit {
            let v = Float(coeff[f] * inv)
            for c in 0..<channels { out[f * channels + c] = v }
        }
        return out
    }

    public static func generateAFIRSrcSamples(
        cutoffNorm: Double,
        taps: Int,
        frameCount: Int,
        channels: Int
    ) -> [Float] {
        let n = max(3, taps | 1)
        let fc = max(0.01, min(0.49, cutoffNorm))
        let mid = Double(n - 1) * 0.5
        var coeff = [Double](repeating: 0, count: n)
        var sum = 0.0
        for i in 0..<n {
            let x = Double(i) - mid
            let s = abs(x) < 1e-9 ? (2.0 * fc) : (sin(2.0 * .pi * fc * x) / (.pi * x))
            let win =
                0.42 - 0.5 * cos(2.0 * .pi * Double(i) / Double(n - 1))
                + 0.08 * cos(4.0 * .pi * Double(i) / Double(n - 1))  // Blackman window
            coeff[i] = s * win
            sum += coeff[i]
        }
        let inv = sum > 1e-9 ? 1.0 / sum : 1.0
        var out = [Float](repeating: 0, count: frameCount * channels)
        let limit = min(frameCount, n)
        for f in 0..<limit {
            let v = Float(coeff[f] * inv)
            for c in 0..<channels { out[f * channels + c] = v }
        }
        return out
    }
}
