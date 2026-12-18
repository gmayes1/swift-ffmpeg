import Accelerate
import CoreImage
import Foundation

/// Apple-Silicon-native v1.3 video filters, CoreImage bridge, HDR tonemapping,
/// EPX pixel-art scaling, visualizers, palette quantization, compositing & quality metrics.
public enum V13VideoFilters {

    // MARK: - Apple CoreImage Bridge (`coreimage` & `coreimagesrc`)

    public static func applyCoreImageFilter(
        name: String,
        parameters: [String: Any] = [:],
        to input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let bytesPerRow = w * 4
        var raw = Data(count: bytesPerRow * h)
        input.withUnsafeVImageBuffer { src in
            guard let base = src.data else { return }
            raw.withUnsafeMutableBytes { dst in
                guard let dBase = dst.baseAddress else { return }
                for y in 0..<h {
                    memcpy(dBase.advanced(by: y * bytesPerRow), base.advanced(by: y * src.rowBytes), bytesPerRow)
                }
            }
        }
        let ciImage = CIImage(
            bitmapData: raw,
            bytesPerRow: bytesPerRow,
            size: CGSize(width: w, height: h),
            format: .BGRA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        guard let filter = CIFilter(name: name) else { return input }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        for (k, v) in parameters {
            if filter.inputKeys.contains(k) {
                filter.setValue(v, forKey: k)
            }
        }
        guard let outputImage = filter.outputImage else { return input }
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
        dest.withUnsafeVImageBuffer { dstBuf in
            guard let dBase = dstBuf.data else { return }
            ctx.render(
                outputImage,
                toBitmap: dBase,
                rowBytes: dstBuf.rowBytes,
                bounds: CGRect(x: 0, y: 0, width: w, height: h),
                format: .BGRA8,
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )
        }
        return dest
    }

    public static func renderCoreImageSource(
        name: String,
        width: Int,
        height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: width, height: height)
        guard let filter = CIFilter(name: name), let out = filter.outputImage else { return dest }
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        dest.withUnsafeVImageBuffer { dstBuf in
            guard let dBase = dstBuf.data else { return }
            ctx.render(
                out,
                toBitmap: dBase,
                rowBytes: dstBuf.rowBytes,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .BGRA8,
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )
        }
        return dest
    }

    // MARK: - HDR Tonemapping (`tonemap`: reinhard, hable, aces, mobius, gamma)

    public static func tonemapSample(_ x: Float, mode: String, peak: Float = 1.0) -> Float {
        let v = max(0, x * peak)
        switch mode.lowercased() {
        case "hable":
            func f(_ t: Float) -> Float {
                let a: Float = 0.15
                let b: Float = 0.50
                let c: Float = 0.10
                let d: Float = 0.20
                let e: Float = 0.02
                let f0: Float = 0.30
                return ((t * (a * t + c * b) + d * e) / (t * (a * t + b) + d * f0)) - e / f0
            }
            return max(0, min(1, f(v * 2.0) / max(1e-5, f(11.2))))
        case "aces":
            let num = v * (2.51 * v + 0.03)
            let den = v * (2.43 * v + 0.59) + 0.14
            return max(0, min(1, num / max(1e-5, den)))
        case "gamma":
            return max(0, min(1, powf(v, 1.0 / 2.2)))
        default:  // reinhard / mobius
            return max(0, min(1, v / (1.0 + v)))
        }
    }

    // MARK: - EPX / Scale2x Pixel-Art 2x Upscaler

    public static func scaleEPX2x(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>)
        -> vImage.PixelBuffer<vImage.Interleaved8x4>
    {
        let w = input.width
        let h = input.height
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w * 2, height: h * 2)
        input.withUnsafeVImageBuffer { src in
            dest.withUnsafeVImageBuffer { dst in
                guard let sBase = src.data, let dBase = dst.data else { return }
                func px(_ x: Int, _ y: Int) -> UInt32 {
                    let cx = max(0, min(w - 1, x))
                    let cy = max(0, min(h - 1, y))
                    return sBase.advanced(by: cy * src.rowBytes).load(fromByteOffset: cx * 4, as: UInt32.self)
                }
                for y in 0..<h {
                    let r0 = dBase.advanced(by: (y * 2) * dst.rowBytes)
                    let r1 = dBase.advanced(by: (y * 2 + 1) * dst.rowBytes)
                    for x in 0..<w {
                        let p = px(x, y)
                        let a = px(x, y - 1)
                        let b = px(x + 1, y)
                        let c = px(x - 1, y)
                        let d = px(x, y + 1)
                        var p1 = p
                        var p2 = p
                        var p3 = p
                        var p4 = p
                        if c == a && c != d && a != b { p1 = a }
                        if a == b && a != c && b != d { p2 = b }
                        if d == c && d != b && c != a { p3 = c }
                        if b == d && b != a && d != c { p4 = d }
                        r0.storeBytes(of: p1, toByteOffset: (x * 2) * 4, as: UInt32.self)
                        r0.storeBytes(of: p2, toByteOffset: (x * 2 + 1) * 4, as: UInt32.self)
                        r1.storeBytes(of: p3, toByteOffset: (x * 2) * 4, as: UInt32.self)
                        r1.storeBytes(of: p4, toByteOffset: (x * 2 + 1) * 4, as: UInt32.self)
                    }
                }
            }
        }
        return dest
    }

    // MARK: - Frame Analysis & Quality Metrics (`bbox`, `entropy`, `msad`, `corr`, `siti`, `scdet`)

    public static func computeBoundingBox(rgba: [UInt8], width: Int, height: Int, minVal: UInt8 = 16)
        -> (x: Int, y: Int, w: Int, h: Int)
    {
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let lum = (Int(rgba[i]) * 77 + Int(rgba[i + 1]) * 150 + Int(rgba[i + 2]) * 29) >> 8
                if lum >= Int(minVal) {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        if maxX < minX || maxY < minY { return (0, 0, 0, 0) }
        return (minX, minY, maxX - minX + 1, maxY - minY + 1)
    }

    public static func computeShannonEntropy(_ bytes: [UInt8]) -> Double {
        guard !bytes.isEmpty else { return 0 }
        var hist = [Int](repeating: 0, count: 256)
        for b in bytes { hist[Int(b)] += 1 }
        let n = Double(bytes.count)
        var ent = 0.0
        for c in hist where c > 0 {
            let p = Double(c) / n
            ent -= p * log2(p)
        }
        return ent
    }

    public static func computeMSAD(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var sum = 0.0
        for i in 0..<n { sum += abs(Double(a[i]) - Double(b[i])) }
        return sum / Double(n)
    }

    public static func computePearsonCorrelation(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 1.0 }
        var meanA = 0.0
        var meanB = 0.0
        for i in 0..<n {
            meanA += Double(a[i])
            meanB += Double(b[i])
        }
        meanA /= Double(n)
        meanB /= Double(n)
        var cov = 0.0
        var vA = 0.0
        var vB = 0.0
        for i in 0..<n {
            let da = Double(a[i]) - meanA
            let db = Double(b[i]) - meanB
            cov += da * db
            vA += da * da
            vB += db * db
        }
        let denom = sqrt(vA * vB)
        return denom > 1e-12 ? max(-1.0, min(1.0, cov / denom)) : 1.0
    }

    // MARK: - Compositing & Transitions (`blend`, `xfade`, `alphamerge`, `stereo3d`)

    public static func blendFrames(
        frameA: [UInt8], frameB: [UInt8], mode: String = "average", opacity: Double = 0.5
    ) -> [UInt8] {
        let n = min(frameA.count, frameB.count)
        var out = [UInt8](repeating: 255, count: n)
        for i in stride(from: 0, to: n - 3, by: 4) {
            for c in 0..<3 {
                let a = Double(frameA[i + c])
                let b = Double(frameB[i + c])
                let res: Double
                switch mode.lowercased() {
                case "addition": res = min(255, a + b)
                case "multiply": res = (a * b) / 255.0
                case "screen": res = 255.0 - ((255.0 - a) * (255.0 - b)) / 255.0
                case "difference": res = abs(a - b)
                case "darken": res = min(a, b)
                case "lighten": res = max(a, b)
                default: res = a * (1.0 - opacity) + b * opacity
                }
                out[i + c] = UInt8(max(0, min(255, Int(res.rounded()))))
            }
            out[i + 3] = frameA[i + 3]
        }
        return out
    }

    public static func xfadeFrames(
        frameA: [UInt8], frameB: [UInt8], width: Int, height: Int, progress: Double, transition: String = "fade"
    ) -> [UInt8] {
        let p = max(0.0, min(1.0, progress))
        if transition == "wipeleft" {
            let splitX = Int((Double(width) * (1.0 - p)).rounded())
            var out = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let off = (y * width + x) * 4
                    let src = x < splitX ? frameA : frameB
                    for c in 0..<4 { out[off + c] = src[off + c] }
                }
            }
            return out
        }
        return blendFrames(frameA: frameA, frameB: frameB, mode: "average", opacity: p)
    }

    public static func mergeAlpha(rgb: [UInt8], alphaGray: [UInt8]) -> [UInt8] {
        var out = rgb
        let pixels = min(rgb.count / 4, alphaGray.count / 4)
        for p in 0..<pixels {
            out[p * 4 + 3] = alphaGray[p * 4]
        }
        return out
    }

    public static func renderAnaglyphStereo3D(leftRGBA: [UInt8], rightRGBA: [UInt8]) -> [UInt8] {
        let n = min(leftRGBA.count, rightRGBA.count)
        var out = [UInt8](repeating: 255, count: n)
        for i in stride(from: 0, to: n - 3, by: 4) {
            out[i + 0] = leftRGBA[i + 0]  // Red from left eye
            out[i + 1] = rightRGBA[i + 1]  // Green from right eye
            out[i + 2] = rightRGBA[i + 2]  // Blue from right eye
            out[i + 3] = 255
        }
        return out
    }

    // MARK: - Visualizers & Palette (`histogram`, `showwaves`, `palettegen`, `paletteuse`)

    public static func renderHistogramRGBA(sourceRGBA: [UInt8], height: Int = 128) -> [UInt8] {
        let width = 256
        var counts = [Int](repeating: 0, count: 256)
        for i in stride(from: 0, to: sourceRGBA.count - 3, by: 4) {
            let lum = (Int(sourceRGBA[i]) * 77 + Int(sourceRGBA[i + 1]) * 150 + Int(sourceRGBA[i + 2]) * 29) >> 8
            counts[min(255, lum)] += 1
        }
        let maxCount = max(1, counts.max() ?? 1)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for x in 0..<width {
            let barH = (counts[x] * height) / maxCount
            for y in 0..<height {
                let off = (y * width + x) * 4
                let lit = (height - 1 - y) < barH
                out[off] = lit ? 230 : 16
                out[off + 1] = lit ? 230 : 16
                out[off + 2] = lit ? 230 : 16
                out[off + 3] = 255
            }
        }
        return out
    }

    public static func renderAudioWaveformRGBA(samples: [Float], width: Int = 256, height: Int = 128) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: out.count, by: 4) { out[i + 3] = 255 }
        guard !samples.isEmpty else { return out }
        let midY = height / 2
        for x in 0..<width {
            let sIdx = (x * samples.count) / max(1, width)
            let val = max(-1.0, min(1.0, samples[sIdx]))
            let y = max(0, min(height - 1, midY - Int((val * Float(midY - 1)).rounded())))
            let lo = min(midY, y)
            let hi = max(midY, y)
            for row in lo...hi {
                let off = (row * width + x) * 4
                out[off] = 60
                out[off + 1] = 220
                out[off + 2] = 140
                out[off + 3] = 255
            }
        }
        return out
    }

    /// Generates a 256-entry RGB palette (uniform 6x6x6 color cube + 40 grayscale ramp) and quantizes RGBA.
    public static func generatePalette256() -> [(UInt8, UInt8, UInt8)] {
        var pal: [(UInt8, UInt8, UInt8)] = []
        pal.reserveCapacity(256)
        for r in 0..<6 {
            for g in 0..<6 {
                for b in 0..<6 {
                    pal.append((UInt8(r * 51), UInt8(g * 51), UInt8(b * 51)))
                }
            }
        }
        for i in 0..<40 {
            let v = UInt8((i * 255) / 39)
            pal.append((v, v, v))
        }
        return pal
    }

    public static func applyPalette(rgba: [UInt8], palette: [(UInt8, UInt8, UInt8)]) -> [UInt8] {
        var out = rgba
        for i in stride(from: 0, to: rgba.count - 3, by: 4) {
            let r = Int(rgba[i])
            let g = Int(rgba[i + 1])
            let b = Int(rgba[i + 2])
            var best = palette[0]
            var bestDist = Int.max
            for c in palette {
                let dr = r - Int(c.0)
                let dg = g - Int(c.1)
                let db = b - Int(c.2)
                let d = dr * dr + dg * dg + db * db
                if d < bestDist {
                    bestDist = d
                    best = c
                }
            }
            out[i] = best.0
            out[i + 1] = best.1
            out[i + 2] = best.2
        }
        return out
    }
}
