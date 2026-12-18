import Accelerate
import CoreImage
import CoreVideo
import Foundation

/// Apple Silicon creator video filters for v1.6:
/// - Color & Keying: `lut1d`, `selectivecolor`, `huesaturation`, `hsvkey`, `hsvhold`,
///   `colormatrix`, `colorspace`, `elbg`, `latticepal`
/// - Geometry & Artistic: `shear`, `tiltandshift`, `hqx`, `floodfill`, `maskfun`,
///   `shufflepixels`, `removelogo`
/// - Denoise, Frequency & Post-Processing: `gradfun`, `nlmeans`, `dctdnoiz`, `fftfilt`,
///   `fftdnoiz`, `owdenoise`, `vaguedenoiser`, `removegrain`, `smartblur`, `sab`,
///   `spp`, `fspp`, `pp7`, `uspp`, `dedot`
/// - Temporal & Stabilization: `backgroundkey`, `lagfun`, `tlut2`, `tmidequalizer`,
///   `photosensitivity`, `deshake`
/// - Apple Hardware-Path & Surface Ops: `scale_vt`, `transpose_vt`, `yadif_videotoolbox`,
///   `premultiply_dynamic`, `hwupload`, `hwdownload`, `hwmap`
public enum V16CreatorVideoFilters {

    // MARK: - 1D LUT Representation

    public struct CubeLUT1D: Sendable {
        public let rTable: [UInt8]
        public let gTable: [UInt8]
        public let bTable: [UInt8]

        public init(rTable: [UInt8], gTable: [UInt8], bTable: [UInt8]) {
            self.rTable = rTable
            self.gTable = gTable
            self.bTable = bTable
        }

        public static let identity: CubeLUT1D = {
            let id = (0..<256).map { UInt8($0) }
            return CubeLUT1D(rTable: id, gTable: id, bTable: id)
        }()

        public static func parse(filePath: String) throws -> CubeLUT1D {
            let text = try String(contentsOfFile: filePath, encoding: .utf8)
            return try parse(contents: text)
        }

        public static func parse(contents: String) throws -> CubeLUT1D {
            var domainMin: (Double, Double, Double) = (0, 0, 0)
            var domainMax: (Double, Double, Double) = (1, 1, 1)
            var entriesR: [Double] = []
            var entriesG: [Double] = []
            var entriesB: [Double] = []

            for rawLine in contents.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") || line.hasPrefix("LUT_1D_SIZE")
                    || line.hasPrefix("Version") || line.hasPrefix("From") || line.hasPrefix("Length")
                    || line.hasPrefix("Components") || line.hasPrefix("{") || line.hasPrefix("}")
                {
                    continue
                }
                let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
                if parts.first == "DOMAIN_MIN", parts.count >= 4,
                    let r = Double(parts[1]), let g = Double(parts[2]), let b = Double(parts[3])
                {
                    domainMin = (r, g, b)
                    continue
                }
                if parts.first == "DOMAIN_MAX", parts.count >= 4,
                    let r = Double(parts[1]), let g = Double(parts[2]), let b = Double(parts[3])
                {
                    domainMax = (r, g, b)
                    continue
                }
                if parts.count >= 3,
                    let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2])
                {
                    entriesR.append(r)
                    entriesG.append(g)
                    entriesB.append(b)
                } else if parts.count == 1, let v = Double(parts[0]) {
                    entriesR.append(v)
                    entriesG.append(v)
                    entriesB.append(v)
                }
            }

            guard entriesR.count >= 2 else {
                throw FFmpegError.unsupportedFilter("lut1d: file contains fewer than 2 LUT entries")
            }

            func sample(_ arr: [Double], dMin: Double, dMax: Double) -> [UInt8] {
                let n = arr.count
                let span = max(1e-9, dMax - dMin)
                return (0..<256).map { i in
                    let norm = (Double(i) / 255.0 - dMin) / span
                    let clamped = max(0.0, min(1.0, norm))
                    let pos = clamped * Double(n - 1)
                    let idx0 = Int(pos)
                    let idx1 = min(n - 1, idx0 + 1)
                    let frac = pos - Double(idx0)
                    let val = arr[idx0] * (1.0 - frac) + arr[idx1] * frac
                    return UInt8(max(0, min(255, Int((val * 255.0).rounded()))))
                }
            }

            return CubeLUT1D(
                rTable: sample(entriesR, dMin: domainMin.0, dMax: domainMax.0),
                gTable: sample(entriesG, dMin: domainMin.1, dMax: domainMax.1),
                bTable: sample(entriesB, dMin: domainMin.2, dMax: domainMax.2)
            )
        }
    }

    // MARK: - Helpers

    @inline(__always)
    private static func clampU8(_ v: Int) -> UInt8 {
        UInt8(max(0, min(255, v)))
    }

    @inline(__always)
    private static func clampU8(_ v: Double) -> UInt8 {
        UInt8(max(0, min(255, Int(v.rounded()))))
    }

    @inline(__always)
    private static func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, v: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        var h = 0.0
        if delta > 1e-9 {
            if maxC == r {
                h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                h = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                h = 60.0 * (((r - g) / delta) + 4.0)
            }
            if h < 0 { h += 360.0 }
        }
        let s = maxC > 1e-9 ? delta / maxC : 0.0
        return (h, s, maxC)
    }

    @inline(__always)
    private static func hsvToRGB(_ h: Double, _ s: Double, _ v: Double) -> (r: Double, g: Double, b: Double) {
        let hh = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let c = v * s
        let x = c * (1.0 - abs((hh / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = v - c
        let (r1, g1, b1): (Double, Double, Double) =
            switch Int(hh / 60.0) {
            case 0: (c, x, 0)
            case 1: (x, c, 0)
            case 2: (0, c, x)
            case 3: (0, x, c)
            case 4: (x, 0, c)
            default: (c, 0, x)
            }
        return (r1 + m, g1 + m, b1 + m)
    }

    // MARK: - 1. `lut1d`

    public static func applyLUT1D(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        lut: CubeLUT1D
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        var bLUT = lut.bTable
        var gLUT = lut.gTable
        var rLUT = lut.rTable
        var aLUT = (0..<256).map { UInt8($0) }
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: input.width, height: input.height)
        input.withUnsafeVImageBuffer { sBuf in
            dest.withUnsafeVImageBuffer { dBuf in
                var s = sBuf
                var d = dBuf
                bLUT.withUnsafeMutableBufferPointer { bp in
                    gLUT.withUnsafeMutableBufferPointer { gp in
                        rLUT.withUnsafeMutableBufferPointer { rp in
                            aLUT.withUnsafeMutableBufferPointer { ap in
                                _ = vImageTableLookUp_ARGB8888(
                                    &s, &d, bp.baseAddress, gp.baseAddress, rp.baseAddress, ap.baseAddress,
                                    vImage_Flags(kvImageNoFlags))
                            }
                        }
                    }
                }
            }
        }
        return dest
    }

    // MARK: - 2. `selectivecolor`

    public struct SelectiveColorConfig: Sendable {
        public let reds: (c: Double, m: Double, y: Double, k: Double)
        public let yellows: (c: Double, m: Double, y: Double, k: Double)
        public let greens: (c: Double, m: Double, y: Double, k: Double)
        public let cyans: (c: Double, m: Double, y: Double, k: Double)
        public let blues: (c: Double, m: Double, y: Double, k: Double)
        public let magentas: (c: Double, m: Double, y: Double, k: Double)
        public let whites: (c: Double, m: Double, y: Double, k: Double)
        public let neutrals: (c: Double, m: Double, y: Double, k: Double)
        public let blacks: (c: Double, m: Double, y: Double, k: Double)
        public let isRelative: Bool

        public init(
            reds: (Double, Double, Double, Double) = (0, 0, 0, 0),
            yellows: (Double, Double, Double, Double) = (0, 0, 0, 0),
            greens: (Double, Double, Double, Double) = (0, 0, 0, 0),
            cyans: (Double, Double, Double, Double) = (0, 0, 0, 0),
            blues: (Double, Double, Double, Double) = (0, 0, 0, 0),
            magentas: (Double, Double, Double, Double) = (0, 0, 0, 0),
            whites: (Double, Double, Double, Double) = (0, 0, 0, 0),
            neutrals: (Double, Double, Double, Double) = (0, 0, 0, 0),
            blacks: (Double, Double, Double, Double) = (0, 0, 0, 0),
            isRelative: Bool = false
        ) {
            self.reds = reds
            self.yellows = yellows
            self.greens = greens
            self.cyans = cyans
            self.blues = blues
            self.magentas = magentas
            self.whites = whites
            self.neutrals = neutrals
            self.blacks = blacks
            self.isRelative = isRelative
        }
    }

    public static func applySelectiveColor(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        config: SelectiveColorConfig
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var buf = V14CreatorFilters.extractPackedBGRA(input)

        @inline(__always)
        func adjustChannel(val: Double, cmykDelta: Double, kDelta: Double, weight: Double) -> Double {
            guard weight > 1e-6 else { return 0.0 }
            let kAdj = kDelta * (config.isRelative ? (1.0 - val) : 1.0)
            let cAdj = cmykDelta * (config.isRelative ? (1.0 - val) : 1.0)
            return -(cAdj + kAdj) * weight
        }

        for i in stride(from: 0, to: buf.count, by: 4) {
            let b = Double(buf[i + 0]) / 255.0
            let g = Double(buf[i + 1]) / 255.0
            let r = Double(buf[i + 2]) / 255.0

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let midC = r + g + b - maxC - minC

            var dR = 0.0
            var dG = 0.0
            var dB = 0.0

            let groups: [(Double, (c: Double, m: Double, y: Double, k: Double))] = [
                (r == maxC ? maxC - midC : 0.0, config.reds),
                (b == minC ? midC - minC : 0.0, config.yellows),
                (g == maxC ? maxC - midC : 0.0, config.greens),
                (r == minC ? midC - minC : 0.0, config.cyans),
                (b == maxC ? maxC - midC : 0.0, config.blues),
                (g == minC ? midC - minC : 0.0, config.magentas),
                (minC > 0.5 ? (minC - 0.5) * 2.0 : 0.0, config.whites),
                (1.0 - abs(maxC - 0.5) - abs(minC - 0.5), config.neutrals),
                (maxC < 0.5 ? (0.5 - maxC) * 2.0 : 0.0, config.blacks),
            ]

            for (weight, adj) in groups where weight > 1e-6 {
                dR += adjustChannel(val: r, cmykDelta: adj.c, kDelta: adj.k, weight: weight)
                dG += adjustChannel(val: g, cmykDelta: adj.m, kDelta: adj.k, weight: weight)
                dB += adjustChannel(val: b, cmykDelta: adj.y, kDelta: adj.k, weight: weight)
            }

            buf[i + 0] = clampU8((b + dB) * 255.0)
            buf[i + 1] = clampU8((g + dG) * 255.0)
            buf[i + 2] = clampU8((r + dR) * 255.0)
        }
        return V14CreatorFilters.makePixelBufferBGRA(buf, width: w, height: h)
    }

    // MARK: - 3. `huesaturation`

    public static func applyHueSaturation(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        hueDegrees: Double,
        saturation: Double,
        intensity: Double,
        strength: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var buf = V14CreatorFilters.extractPackedBGRA(input)
        let str = max(0.0, min(100.0, strength)) / 100.0

        for i in stride(from: 0, to: buf.count, by: 4) {
            let b = Double(buf[i + 0]) / 255.0
            let g = Double(buf[i + 1]) / 255.0
            let r = Double(buf[i + 2]) / 255.0

            let (hh, ss, vv) = rgbToHSV(r, g, b)
            let newH = hh + hueDegrees * str
            let newS = max(0.0, min(1.0, ss * (1.0 + saturation * str)))
            let newV = max(0.0, min(1.0, vv + intensity * str))
            let (nr, ng, nb) = hsvToRGB(newH, newS, newV)

            buf[i + 0] = clampU8(nb * 255.0)
            buf[i + 1] = clampU8(ng * 255.0)
            buf[i + 2] = clampU8(nr * 255.0)
        }
        return V14CreatorFilters.makePixelBufferBGRA(buf, width: w, height: h)
    }

    // MARK: - 4 & 5. `hsvkey` & `hsvhold`

    public static func applyHSVKey(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        targetHue: Double,
        targetSat: Double,
        targetVal: Double,
        similarity: Double,
        blend: Double,
        isHold: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var buf = V14CreatorFilters.extractPackedBGRA(input)
        let sim = max(1e-4, similarity)
        let bld = max(0.0, blend)

        for i in stride(from: 0, to: buf.count, by: 4) {
            let b = Double(buf[i + 0]) / 255.0
            let g = Double(buf[i + 1]) / 255.0
            let r = Double(buf[i + 2]) / 255.0
            let (hh, ss, vv) = rgbToHSV(r, g, b)

            var dh = abs(hh - targetHue)
            if dh > 180.0 { dh = 360.0 - dh }
            dh /= 180.0
            let ds = targetSat >= 0 ? abs(ss - targetSat) : 0.0
            let dv = targetVal >= 0 ? abs(vv - targetVal) : 0.0
            let dist = sqrt(dh * dh + ds * ds + dv * dv)

            let factor: Double
            if dist <= sim {
                factor = 0.0
            } else if bld > 1e-6 && dist < sim + bld {
                factor = (dist - sim) / bld
            } else {
                factor = 1.0
            }

            if isHold {
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let keep = 1.0 - factor
                buf[i + 0] = clampU8((b * keep + luma * factor) * 255.0)
                buf[i + 1] = clampU8((g * keep + luma * factor) * 255.0)
                buf[i + 2] = clampU8((r * keep + luma * factor) * 255.0)
            } else {
                let origA = Double(buf[i + 3]) / 255.0
                buf[i + 3] = clampU8(origA * factor * 255.0)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(buf, width: w, height: h)
    }

    // MARK: - 6 & 7. `colormatrix` & `colorspace`

    private static func yuvMatrixCoefficients(_ name: String) -> (kr: Double, kb: Double) {
        switch name.lowercased() {
        case "bt601", "smpte170m", "bt470bg": (0.299, 0.114)
        case "bt2020", "bt2020nc", "bt2020_ncl": (0.2627, 0.0593)
        case "fcc": (0.30, 0.11)
        case "smpte240m": (0.212, 0.087)
        default: (0.2126, 0.0722)  // bt709
        }
    }

    public static func applyColorMatrix(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        src: String,
        dst: String
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let (krS, kbS) = yuvMatrixCoefficients(src)
        let kgS = 1.0 - krS - kbS
        let (krD, kbD) = yuvMatrixCoefficients(dst)
        let kgD = 1.0 - krD - kbD

        // RGB -> YCbCr(src) -> RGB(dst) combined 3x3 matrix
        let yRow = (krS, kgS, kbS)
        let cbRow = (-krS / (2.0 * (1.0 - kbS)), -kgS / (2.0 * (1.0 - kbS)), 0.5)
        let crRow = (0.5, -kgS / (2.0 * (1.0 - krS)), -kbS / (2.0 * (1.0 - krS)))

        let rFromCr = 2.0 * (1.0 - krD)
        let gFromCb = -2.0 * kbD * (1.0 - kbD) / kgD
        let gFromCr = -2.0 * krD * (1.0 - krD) / kgD
        let bFromCb = 2.0 * (1.0 - kbD)

        func rowCombine(_ yW: Double, _ cbW: Double, _ crW: Double) -> (Double, Double, Double) {
            (
                yW * yRow.0 + cbW * cbRow.0 + crW * crRow.0,
                yW * yRow.1 + cbW * cbRow.1 + crW * crRow.1,
                yW * yRow.2 + cbW * cbRow.2 + crW * crRow.2
            )
        }

        let rOut = rowCombine(1.0, 0.0, rFromCr)
        let gOut = rowCombine(1.0, gFromCb, gFromCr)
        let bOut = rowCombine(1.0, bFromCb, 0.0)

        let divisor: Int32 = 4096
        let d = Double(divisor)
        // vImageMatrixMultiply_ARGB8888 is column-major over BGRA channels [B, G, R, A]
        var matrix: [Int16] = [
            Int16((bOut.2 * d).rounded()), Int16((gOut.2 * d).rounded()), Int16((rOut.2 * d).rounded()), 0,
            Int16((bOut.1 * d).rounded()), Int16((gOut.1 * d).rounded()), Int16((rOut.1 * d).rounded()), 0,
            Int16((bOut.0 * d).rounded()), Int16((gOut.0 * d).rounded()), Int16((rOut.0 * d).rounded()), 0,
            0, 0, 0, Int16(divisor),
        ]
        var preBias: [Int16] = [0, 0, 0, 0]
        var postBias: [Int32] = [0, 0, 0, 0]

        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: input.width, height: input.height)
        input.withUnsafeVImageBuffer { sBuf in
            dest.withUnsafeVImageBuffer { dBuf in
                var s = sBuf
                var out = dBuf
                _ = vImageMatrixMultiply_ARGB8888(
                    &s, &out, &matrix, divisor, &preBias, &postBias, vImage_Flags(kvImageNoFlags))
            }
        }
        return dest
    }

    public static func applyColorspace(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        targetSpace: String,
        isLimitedRange: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let converted = applyColorMatrix(input, src: "bt709", dst: targetSpace)
        guard isLimitedRange else { return converted }
        var lut = (0..<256).map { i in
            UInt8(max(16, min(235, Int((16.0 + Double(i) * (219.0 / 255.0)).rounded()))))
        }
        var aLUT = (0..<256).map { UInt8($0) }
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: converted.width, height: converted.height)
        converted.withUnsafeVImageBuffer { sBuf in
            dest.withUnsafeVImageBuffer { dBuf in
                var s = sBuf
                var d = dBuf
                lut.withUnsafeMutableBufferPointer { cp in
                    aLUT.withUnsafeMutableBufferPointer { ap in
                        _ = vImageTableLookUp_ARGB8888(
                            &s, &d, cp.baseAddress, cp.baseAddress, cp.baseAddress, ap.baseAddress,
                            vImage_Flags(kvImageNoFlags))
                    }
                }
            }
        }
        return dest
    }

    // MARK: - 8. `shear` (Accelerate vImageAffineWarp)

    public static func applyShear(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        shx: Double,
        shy: Double,
        fillRGBA: (UInt8, UInt8, UInt8, UInt8)
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cx = Float(w) * 0.5
        let cy = Float(h) * 0.5
        let sx = Float(shx)
        let sy = Float(shy)
        var transform = vImage_AffineTransform(
            a: 1.0,
            b: sy,
            c: sx,
            d: 1.0,
            tx: -sx * cy,
            ty: -sy * cx
        )
        var bg: [Pixel_8] = [fillRGBA.2, fillRGBA.1, fillRGBA.0, fillRGBA.3]
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
        input.withUnsafeVImageBuffer { sBuf in
            dest.withUnsafeVImageBuffer { dBuf in
                var s = sBuf
                var d = dBuf
                _ = vImageAffineWarp_ARGB8888(
                    &s, &d, nil, &transform, &bg, vImage_Flags(kvImageBackgroundColorFill))
            }
        }
        return dest
    }

    // MARK: - 9. `tiltandshift`

    public static func applyTiltAndShift(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        start: Double,
        end: Double,
        blurRadius: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let kSize = UInt32(max(3, (blurRadius * 2) | 1))
        let blurred = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
        input.withUnsafeVImageBuffer { sBuf in
            blurred.withUnsafeVImageBuffer { dBuf in
                var s = sBuf
                var d = dBuf
                _ = vImageTentConvolve_ARGB8888(
                    &s, &d, nil, 0, 0, kSize, kSize, nil, vImage_Flags(kvImageEdgeExtend))
            }
        }
        let sharpBytes = V14CreatorFilters.extractPackedBGRA(input)
        let blurBytes = V14CreatorFilters.extractPackedBGRA(blurred)
        var out = [UInt8](repeating: 0, count: sharpBytes.count)

        let focusStart = max(0.0, min(1.0, min(start, end)))
        let focusEnd = max(focusStart + 0.01, min(1.0, max(start, end)))
        let transition = 0.15

        for y in 0..<h {
            let yn = Double(y) / Double(max(1, h - 1))
            let blurWeight: Double
            if yn >= focusStart && yn <= focusEnd {
                blurWeight = 0.0
            } else if yn < focusStart {
                blurWeight = min(1.0, (focusStart - yn) / transition)
            } else {
                blurWeight = min(1.0, (yn - focusEnd) / transition)
            }
            let sharpWeight = 1.0 - blurWeight
            let rowOff = y * w * 4
            for x in 0..<(w * 4) {
                let idx = rowOff + x
                out[idx] = clampU8(Double(sharpBytes[idx]) * sharpWeight + Double(blurBytes[idx]) * blurWeight)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 10. `gradfun`

    public static func applyGradfun(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        strength: Double,
        radius: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let kSize = UInt32(max(3, min(31, (radius * 2) | 1)))
        let meanBuf = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
        input.withUnsafeVImageBuffer { sBuf in
            meanBuf.withUnsafeVImageBuffer { dBuf in
                var s = sBuf
                var d = dBuf
                _ = vImageBoxConvolve_ARGB8888(
                    &s, &d, nil, 0, 0, kSize, kSize, nil, vImage_Flags(kvImageEdgeExtend))
            }
        }

        let src = V14CreatorFilters.extractPackedBGRA(input)
        let avg = V14CreatorFilters.extractPackedBGRA(meanBuf)
        var out = src
        let thr = max(0.51, strength) * 2.0
        let bayer4: [Double] = [
            0, 8, 2, 10,
            12, 4, 14, 6,
            3, 11, 1, 9,
            15, 7, 13, 5,
        ]

        for y in 0..<h {
            for x in 0..<w {
                let dither = (bayer4[(y & 3) * 4 + (x & 3)] / 16.0) - 0.5
                let base = (y * w + x) * 4
                for c in 0..<3 {
                    let s = Double(src[base + c])
                    let m = Double(avg[base + c])
                    let diff = abs(s - m)
                    if diff < thr {
                        let weight = 1.0 - (diff / thr)
                        let v = s + (m - s) * weight + dither * weight * 1.5
                        out[base + c] = clampU8(v)
                    }
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 11. `nlmeans` (Non-Local Means Denoiser)

    public static func applyNLMeans(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        strength: Double,
        patchSize: Int,
        researchSize: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        let pR = max(1, min(3, patchSize / 2))
        let sR = max(1, min(5, researchSize / 2))
        let h2 = max(1.0, strength * strength * 10.0)
        let patchArea = Double((2 * pR + 1) * (2 * pR + 1))

        for y in 0..<h {
            for x in 0..<w {
                var wSum = 0.0
                var accB = 0.0
                var accG = 0.0
                var accR = 0.0

                for dy in -sR...sR {
                    let ny = max(0, min(h - 1, y + dy))
                    for dx in -sR...sR {
                        let nx = max(0, min(w - 1, x + dx))
                        var ssd = 0.0
                        for py in -pR...pR {
                            let y1 = max(0, min(h - 1, y + py))
                            let y2 = max(0, min(h - 1, ny + py))
                            for px in -pR...pR {
                                let x1 = max(0, min(w - 1, x + px))
                                let x2 = max(0, min(w - 1, nx + px))
                                let i1 = (y1 * w + x1) * 4
                                let i2 = (y2 * w + x2) * 4
                                let db = Double(src[i1 + 0]) - Double(src[i2 + 0])
                                let dg = Double(src[i1 + 1]) - Double(src[i2 + 1])
                                let dr = Double(src[i1 + 2]) - Double(src[i2 + 2])
                                ssd += (db * db + dg * dg + dr * dr) / 3.0
                            }
                        }
                        let weight = exp(-(ssd / patchArea) / h2)
                        let nIdx = (ny * w + nx) * 4
                        wSum += weight
                        accB += Double(src[nIdx + 0]) * weight
                        accG += Double(src[nIdx + 1]) * weight
                        accR += Double(src[nIdx + 2]) * weight
                    }
                }
                let idx = (y * w + x) * 4
                let inv = 1.0 / max(1e-9, wSum)
                out[idx + 0] = clampU8(accB * inv)
                out[idx + 1] = clampU8(accG * inv)
                out[idx + 2] = clampU8(accR * inv)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 12. `dctdnoiz` & `spp` / `fspp` / `pp7` / `uspp` (vDSP 8x8 2D DCT)

    private static let dct8Basis: [Float] = {
        var c = [Float](repeating: 0, count: 64)
        for u in 0..<8 {
            let alpha: Double = (u == 0) ? sqrt(1.0 / 8.0) : sqrt(2.0 / 8.0)
            for x in 0..<8 {
                c[u * 8 + x] = Float(alpha * cos(.pi * (2.0 * Double(x) + 1.0) * Double(u) / 16.0))
            }
        }
        return c
    }()

    private static let dct8BasisT: [Float] = {
        var ct = [Float](repeating: 0, count: 64)
        for r in 0..<8 {
            for col in 0..<8 {
                ct[col * 8 + r] = dct8Basis[r * 8 + col]
            }
        }
        return ct
    }()

    private static func dct8x8Forward2D(_ block: [Float]) -> [Float] {
        var tmp = [Float](repeating: 0, count: 64)
        var out = [Float](repeating: 0, count: 64)
        vDSP_mmul(dct8Basis, 1, block, 1, &tmp, 1, 8, 8, 8)
        vDSP_mmul(tmp, 1, dct8BasisT, 1, &out, 1, 8, 8, 8)
        return out
    }

    private static func dct8x8Inverse2D(_ coeffs: [Float]) -> [Float] {
        var tmp = [Float](repeating: 0, count: 64)
        var out = [Float](repeating: 0, count: 64)
        vDSP_mmul(dct8BasisT, 1, coeffs, 1, &tmp, 1, 8, 8, 8)
        vDSP_mmul(tmp, 1, dct8Basis, 1, &out, 1, 8, 8, 8)
        return out
    }

    public static func applyDCTDenoise(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        sigma: Double,
        step: Int = 4,
        softThreshold: Bool = false
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        guard w >= 8, h >= 8 else { return input }
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var acc = [Float](repeating: 0, count: w * h * 3)
        var weights = [Float](repeating: 0, count: w * h)
        let strideStep = max(1, min(8, step))
        let thresh = Float(sigma * 3.0)

        var yStarts = Array(stride(from: 0, through: h - 8, by: strideStep))
        if yStarts.last != h - 8 { yStarts.append(h - 8) }
        var xStarts = Array(stride(from: 0, through: w - 8, by: strideStep))
        if xStarts.last != w - 8 { xStarts.append(w - 8) }

        var block = [Float](repeating: 0, count: 64)
        for by in yStarts {
            for bx in xStarts {
                for c in 0..<3 {
                    for r in 0..<8 {
                        for col in 0..<8 {
                            block[r * 8 + col] = Float(src[((by + r) * w + (bx + col)) * 4 + c])
                        }
                    }
                    var coeffs = dct8x8Forward2D(block)
                    for k in 1..<64 {
                        let v = coeffs[k]
                        let av = abs(v)
                        if av < thresh {
                            coeffs[k] = 0
                        } else if softThreshold {
                            coeffs[k] = v > 0 ? (v - thresh) : (v + thresh)
                        }
                    }
                    let recon = dct8x8Inverse2D(coeffs)
                    for r in 0..<8 {
                        for col in 0..<8 {
                            let p = (by + r) * w + (bx + col)
                            acc[p * 3 + c] += recon[r * 8 + col]
                            if c == 0 { weights[p] += 1.0 }
                        }
                    }
                }
            }
        }

        var out = src
        for p in 0..<(w * h) {
            let wt = max(1.0, weights[p])
            out[p * 4 + 0] = clampU8(Double(acc[p * 3 + 0] / wt))
            out[p * 4 + 1] = clampU8(Double(acc[p * 3 + 1] / wt))
            out[p * 4 + 2] = clampU8(Double(acc[p * 3 + 2] / wt))
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 13 & 14. `fftfilt` & `fftdnoiz` (2D vDSP FFT)

    private static func nextPow2(_ n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return max(2, p)
    }

    public static func fft2DInPlace(
        setup: FFTSetup,
        real: inout [Float],
        imag: inout [Float],
        fw: Int,
        fh: Int,
        log2W: vDSP_Length,
        log2H: vDSP_Length,
        direction: FFTDirection
    ) {
        real.withUnsafeMutableBufferPointer { rPtr in
            imag.withUnsafeMutableBufferPointer { iPtr in
                let rBase = rPtr.baseAddress!
                let iBase = iPtr.baseAddress!
                // 1D FFT along each row
                for y in 0..<fh {
                    var rowSplit = DSPSplitComplex(realp: rBase.advanced(by: y * fw), imagp: iBase.advanced(by: y * fw))
                    vDSP_fft_zip(setup, &rowSplit, 1, log2W, direction)
                }
                // 1D FFT along each column (stride = fw)
                for x in 0..<fw {
                    var colSplit = DSPSplitComplex(realp: rBase.advanced(by: x), imagp: iBase.advanced(by: x))
                    vDSP_fft_zip(setup, &colSplit, vDSP_Stride(fw), log2H, direction)
                }
            }
        }
    }

    public static func apply2DFFTPipeline(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        transformSpectrum: (_ real: inout [Float], _ imag: inout [Float], _ fw: Int, _ fh: Int) -> Void
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let fw = nextPow2(w)
        let fh = nextPow2(h)
        let log2W = vDSP_Length(Int(round(log2(Double(fw)))))
        let log2H = vDSP_Length(Int(round(log2(Double(fh)))))
        guard let setup = vDSP_create_fftsetup(max(log2W, log2H), FFTRadix(kFFTRadix2)) else {
            return input
        }
        defer { vDSP_destroy_fftsetup(setup) }

        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        let count = fw * fh
        let scale = 1.0 / Float(count)

        for c in 0..<3 {
            var real = [Float](repeating: 0, count: count)
            var imag = [Float](repeating: 0, count: count)
            for y in 0..<h {
                for x in 0..<w {
                    real[y * fw + x] = Float(src[(y * w + x) * 4 + c])
                }
            }
            fft2DInPlace(
                setup: setup, real: &real, imag: &imag, fw: fw, fh: fh,
                log2W: log2W, log2H: log2H, direction: FFTDirection(kFFTDirection_Forward))
            transformSpectrum(&real, &imag, fw, fh)
            fft2DInPlace(
                setup: setup, real: &real, imag: &imag, fw: fw, fh: fh,
                log2W: log2W, log2H: log2H, direction: FFTDirection(kFFTDirection_Inverse))
            for y in 0..<h {
                for x in 0..<w {
                    out[(y * w + x) * 4 + c] = clampU8(Double(real[y * fw + x] * scale))
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyFFTFilt(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        dcOffset: Double,
        weightExpr: FilterExpr?
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        apply2DFFTPipeline(input) { real, imag, fw, fh in
            real[0] += Float(dcOffset) * Float(fw * fh)
            guard let expr = weightExpr else { return }
            for y in 0..<fh {
                let fy = y <= fh / 2 ? y : fh - y
                for x in 0..<fw {
                    let fx = x <= fw / 2 ? x : fw - x
                    let ctx = FilterExpr.Context(variables: [
                        "X": Double(fx), "Y": Double(fy), "W": Double(fw), "H": Double(fh),
                        "N": 0.0,
                    ])
                    let g = Float(expr.evaluate(in: ctx))
                    real[y * fw + x] *= g
                    imag[y * fw + x] *= g
                }
            }
        }
    }

    public static func applyFFTDnoiz(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        sigma: Double,
        amount: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        apply2DFFTPipeline(input) { real, imag, fw, fh in
            let noisePower = Float(sigma * sigma) * Float(fw * fh) * 4.0
            let amt = Float(max(0.0, min(1.0, amount)))
            for i in 1..<(fw * fh) {
                let power = real[i] * real[i] + imag[i] * imag[i]
                let wiener = max(0.0, (power - noisePower) / max(1e-6, power))
                let gain = 1.0 - amt * (1.0 - wiener)
                real[i] *= gain
                imag[i] *= gain
            }
        }
    }

    // MARK: - 15 & 16. `owdenoise` & `vaguedenoiser` (2D Haar Wavelet Denoiser)

    public static func applyWaveletDenoise(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: Double,
        levels: Int,
        soft: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        let thr = Float(max(0.0, threshold))
        let maxLevels = max(1, min(4, levels))

        for c in 0..<3 {
            var plane = [Float](repeating: 0, count: w * h)
            for p in 0..<(w * h) { plane[p] = Float(src[p * 4 + c]) }

            var curW = w
            var curH = h
            var history: [(Int, Int)] = []
            for _ in 0..<maxLevels {
                if curW < 2 || curH < 2 { break }
                let hw = curW / 2
                let hh = curH / 2
                history.append((curW, curH))
                var rowTmp = plane
                for y in 0..<curH {
                    for x in 0..<hw {
                        let a = plane[y * w + x * 2]
                        let b = plane[y * w + x * 2 + 1]
                        rowTmp[y * w + x] = (a + b) * 0.70710678
                        rowTmp[y * w + hw + x] = (a - b) * 0.70710678
                    }
                }
                var colTmp = rowTmp
                for x in 0..<curW {
                    for y in 0..<hh {
                        let a = rowTmp[(y * 2) * w + x]
                        let b = rowTmp[(y * 2 + 1) * w + x]
                        colTmp[y * w + x] = (a + b) * 0.70710678
                        colTmp[(hh + y) * w + x] = (a - b) * 0.70710678
                    }
                }
                plane = colTmp
                // Threshold detail subbands (HL, LH, HH)
                for y in 0..<curH {
                    for x in 0..<curW {
                        if x < hw && y < hh { continue }
                        let v = plane[y * w + x]
                        let av = abs(v)
                        if av <= thr {
                            plane[y * w + x] = 0
                        } else if soft {
                            plane[y * w + x] = v > 0 ? (v - thr) : (v + thr)
                        }
                    }
                }
                curW = hw
                curH = hh
            }

            // Inverse Haar DWT
            for (rw, rh) in history.reversed() {
                let hw = rw / 2
                let hh = rh / 2
                var colTmp = plane
                for x in 0..<rw {
                    for y in 0..<hh {
                        let lo = plane[y * w + x]
                        let hi = plane[(hh + y) * w + x]
                        colTmp[(y * 2) * w + x] = (lo + hi) * 0.70710678
                        colTmp[(y * 2 + 1) * w + x] = (lo - hi) * 0.70710678
                    }
                }
                var rowTmp = colTmp
                for y in 0..<rh {
                    for x in 0..<hw {
                        let lo = colTmp[y * w + x]
                        let hi = colTmp[y * w + hw + x]
                        rowTmp[y * w + x * 2] = (lo + hi) * 0.70710678
                        rowTmp[y * w + x * 2 + 1] = (lo - hi) * 0.70710678
                    }
                }
                plane = rowTmp
            }

            for p in 0..<(w * h) {
                out[p * 4 + c] = clampU8(Double(plane[p]))
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 17. `removegrain`

    public static func applyRemoveGrain(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        mode: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        guard mode > 0 else { return input }
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        var neighbors = [Int](repeating: 0, count: 8)

        for y in 0..<h {
            let ym = max(0, y - 1)
            let yp = min(h - 1, y + 1)
            for x in 0..<w {
                let xm = max(0, x - 1)
                let xp = min(w - 1, x + 1)
                let idx = (y * w + x) * 4
                for c in 0..<3 {
                    let center = Int(src[idx + c])
                    neighbors[0] = Int(src[(ym * w + xm) * 4 + c])
                    neighbors[1] = Int(src[(ym * w + x) * 4 + c])
                    neighbors[2] = Int(src[(ym * w + xp) * 4 + c])
                    neighbors[3] = Int(src[(y * w + xm) * 4 + c])
                    neighbors[4] = Int(src[(y * w + xp) * 4 + c])
                    neighbors[5] = Int(src[(yp * w + xm) * 4 + c])
                    neighbors[6] = Int(src[(yp * w + x) * 4 + c])
                    neighbors[7] = Int(src[(yp * w + xp) * 4 + c])

                    let res: Int
                    switch mode {
                    case 1...4:
                        var s = neighbors
                        s.sort()
                        let k = mode - 1
                        res = max(s[k], min(s[7 - k], center))
                    case 11, 12:
                        let sum =
                            4 * center + 2 * (neighbors[1] + neighbors[3] + neighbors[4] + neighbors[6])
                            + neighbors[0] + neighbors[2] + neighbors[5] + neighbors[7]
                        res = (sum + 8) >> 4
                    case 17, 18:
                        let pairs = [
                            (neighbors[0], neighbors[7]), (neighbors[1], neighbors[6]),
                            (neighbors[2], neighbors[5]), (neighbors[3], neighbors[4]),
                        ]
                        let lo = pairs.map { min($0.0, $0.1) }.max() ?? center
                        let hi = pairs.map { max($0.0, $0.1) }.min() ?? center
                        res = max(min(lo, hi), min(max(lo, hi), center))
                    case 19:
                        res = (neighbors.reduce(0, +) + 4) >> 3
                    case 20:
                        res = (neighbors.reduce(center, +) + 4) / 9
                    default:
                        var s = neighbors
                        s.sort()
                        res = max(s[1], min(s[6], center))
                    }
                    out[idx + c] = clampU8(res)
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 18 & 19. `smartblur` & `sab`

    public static func applyEdgeAwareBlur(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        radius: Int,
        strength: Double,
        threshold: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        let r = max(1, min(4, radius))
        let thr = max(1.0, threshold)
        let str = max(0.0, min(1.0, abs(strength)))
        let sigmaS2 = max(1.0, Double(r * r))
        let sigmaR2 = max(1.0, thr * thr)

        for y in 0..<h {
            for x in 0..<w {
                let cIdx = (y * w + x) * 4
                let cb = Double(src[cIdx + 0])
                let cg = Double(src[cIdx + 1])
                let cr = Double(src[cIdx + 2])
                var wSum = 0.0
                var accB = 0.0
                var accG = 0.0
                var accR = 0.0
                for dy in -r...r {
                    let ny = max(0, min(h - 1, y + dy))
                    for dx in -r...r {
                        let nx = max(0, min(w - 1, x + dx))
                        let nIdx = (ny * w + nx) * 4
                        let nb = Double(src[nIdx + 0])
                        let ng = Double(src[nIdx + 1])
                        let nr = Double(src[nIdx + 2])
                        let dist2 = Double(dx * dx + dy * dy)
                        let diff2 = ((nb - cb) * (nb - cb) + (ng - cg) * (ng - cg) + (nr - cr) * (nr - cr)) / 3.0
                        let wt = exp(-dist2 / (2.0 * sigmaS2) - diff2 / (2.0 * sigmaR2))
                        wSum += wt
                        accB += nb * wt
                        accG += ng * wt
                        accR += nr * wt
                    }
                }
                let inv = 1.0 / max(1e-9, wSum)
                out[cIdx + 0] = clampU8(cb * (1.0 - str) + (accB * inv) * str)
                out[cIdx + 1] = clampU8(cg * (1.0 - str) + (accG * inv) * str)
                out[cIdx + 2] = clampU8(cr * (1.0 - str) + (accR * inv) * str)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 20. `hqx` (HQ2x / HQ3x / HQ4x Pixel-Art Scaler)

    public static func applyHQX(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        scale: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let s = max(2, min(4, scale))
        let inW = input.width
        let inH = input.height
        let outW = inW * s
        let outH = inH * s
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = [UInt8](repeating: 255, count: outW * outH * 4)

        @inline(__always)
        func px(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
            let cx = max(0, min(inW - 1, x))
            let cy = max(0, min(inH - 1, y))
            let i = (cy * inW + cx) * 4
            return (src[i], src[i + 1], src[i + 2], src[i + 3])
        }

        @inline(__always)
        func similarYUV(_ a: (UInt8, UInt8, UInt8, UInt8), _ b: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
            let y1 = 0.299 * Double(a.2) + 0.587 * Double(a.1) + 0.114 * Double(a.0)
            let y2 = 0.299 * Double(b.2) + 0.587 * Double(b.1) + 0.114 * Double(b.0)
            if abs(y1 - y2) > 48.0 { return false }
            let u1 = -0.147 * Double(a.2) - 0.289 * Double(a.1) + 0.436 * Double(a.0)
            let u2 = -0.147 * Double(b.2) - 0.289 * Double(b.1) + 0.436 * Double(b.0)
            if abs(u1 - u2) > 7.0 { return false }
            let v1 = 0.615 * Double(a.2) - 0.515 * Double(a.1) - 0.100 * Double(a.0)
            let v2 = 0.615 * Double(b.2) - 0.515 * Double(b.1) - 0.100 * Double(b.0)
            return abs(v1 - v2) <= 6.0
        }

        @inline(__always)
        func blend(
            _ a: (UInt8, UInt8, UInt8, UInt8), _ wa: Int,
            _ b: (UInt8, UInt8, UInt8, UInt8), _ wb: Int
        ) -> (UInt8, UInt8, UInt8, UInt8) {
            let t = wa + wb
            return (
                UInt8((Int(a.0) * wa + Int(b.0) * wb) / t),
                UInt8((Int(a.1) * wa + Int(b.1) * wb) / t),
                UInt8((Int(a.2) * wa + Int(b.2) * wb) / t),
                UInt8((Int(a.3) * wa + Int(b.3) * wb) / t)
            )
        }

        for y in 0..<inH {
            for x in 0..<inW {
                let c = px(x, y)
                let up = px(x, y - 1)
                let dn = px(x, y + 1)
                let lt = px(x - 1, y)
                let rt = px(x + 1, y)
                let ul = px(x - 1, y - 1)
                let ur = px(x + 1, y - 1)
                let dl = px(x - 1, y + 1)
                let dr = px(x + 1, y + 1)

                let tl =
                    (similarYUV(up, lt) && !similarYUV(up, rt) && !similarYUV(lt, dn))
                    ? blend(up, 3, c, 1)
                    : (similarYUV(c, ul) ? blend(c, 5, up, 1) : c)
                let tr =
                    (similarYUV(up, rt) && !similarYUV(up, lt) && !similarYUV(rt, dn))
                    ? blend(up, 3, c, 1)
                    : (similarYUV(c, ur) ? blend(c, 5, up, 1) : c)
                let bl =
                    (similarYUV(dn, lt) && !similarYUV(dn, rt) && !similarYUV(lt, up))
                    ? blend(dn, 3, c, 1)
                    : (similarYUV(c, dl) ? blend(c, 5, dn, 1) : c)
                let br =
                    (similarYUV(dn, rt) && !similarYUV(dn, lt) && !similarYUV(rt, up))
                    ? blend(dn, 3, c, 1)
                    : (similarYUV(c, dr) ? blend(c, 5, dn, 1) : c)

                for sy in 0..<s {
                    for sx in 0..<s {
                        let top = sx < s / 2 ? tl : (sx == s / 2 && s == 3 ? blend(tl, 1, tr, 1) : tr)
                        let bot = sx < s / 2 ? bl : (sx == s / 2 && s == 3 ? blend(bl, 1, br, 1) : br)
                        let col = sy < s / 2 ? top : (sy == s / 2 && s == 3 ? blend(top, 1, bot, 1) : bot)
                        let oIdx = ((y * s + sy) * outW + (x * s + sx)) * 4
                        out[oIdx + 0] = col.0
                        out[oIdx + 1] = col.1
                        out[oIdx + 2] = col.2
                        out[oIdx + 3] = col.3
                    }
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: outW, height: outH)
    }

    // MARK: - 21. `floodfill`

    public static func applyFloodFill(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        seedX: Int,
        seedY: Int,
        sourceRGBA: (UInt8, UInt8, UInt8, UInt8)?,
        destRGBA: (UInt8, UInt8, UInt8, UInt8)
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        guard seedX >= 0, seedX < w, seedY >= 0, seedY < h else { return input }
        var buf = V14CreatorFilters.extractPackedBGRA(input)
        let sIdx = (seedY * w + seedX) * 4
        let targetB = sourceRGBA?.2 ?? buf[sIdx + 0]
        let targetG = sourceRGBA?.1 ?? buf[sIdx + 1]
        let targetR = sourceRGBA?.0 ?? buf[sIdx + 2]
        let dstB = destRGBA.2
        let dstG = destRGBA.1
        let dstR = destRGBA.0
        let dstA = destRGBA.3

        guard buf[sIdx + 0] == targetB && buf[sIdx + 1] == targetG && buf[sIdx + 2] == targetR else {
            return input
        }
        var visited = [Bool](repeating: false, count: w * h)
        var queue = [(seedX, seedY)]
        visited[seedY * w + seedX] = true
        var head = 0
        while head < queue.count {
            let (x, y) = queue[head]
            head += 1
            let idx = (y * w + x) * 4
            buf[idx + 0] = dstB
            buf[idx + 1] = dstG
            buf[idx + 2] = dstR
            buf[idx + 3] = dstA
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                let p = ny * w + nx
                if visited[p] { continue }
                let nIdx = p * 4
                if buf[nIdx + 0] == targetB && buf[nIdx + 1] == targetG && buf[nIdx + 2] == targetR {
                    visited[p] = true
                    queue.append((nx, ny))
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(buf, width: w, height: h)
    }

    // MARK: - 22. `maskfun`

    public static func applyMaskFun(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        low: UInt8,
        high: UInt8,
        fill: UInt8
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var buf = V14CreatorFilters.extractPackedBGRA(input)
        let lo = min(low, high)
        let hi = max(low, high)
        for i in stride(from: 0, to: buf.count, by: 4) {
            let luma = UInt8((Int(buf[i + 2]) * 77 + Int(buf[i + 1]) * 150 + Int(buf[i + 0]) * 29) >> 8)
            let outV: UInt8 = luma <= lo ? 0 : (luma >= hi ? 255 : fill)
            buf[i + 0] = outV
            buf[i + 1] = outV
            buf[i + 2] = outV
        }
        return V14CreatorFilters.makePixelBufferBGRA(buf, width: w, height: h)
    }

    // MARK: - 23. `shufflepixels`

    public static func applyShufflePixels(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        mode: String,
        inverse: Bool,
        blockW: Int,
        blockH: Int,
        seed: UInt64
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var out = src
        let bw = max(1, min(w, blockW))
        let bh = max(1, min(h, blockH))

        func permute(_ count: Int, seed: UInt64) -> [Int] {
            var arr = Array(0..<count)
            var state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
            for i in stride(from: count - 1, through: 1, by: -1) {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let j = Int((state >> 33) % UInt64(i + 1))
                arr.swapAt(i, j)
            }
            return arr
        }

        let cols = max(1, w / bw)
        let rows = max(1, h / bh)

        switch mode.lowercased() {
        case "vertical":
            let perm = permute(rows, seed: seed)
            for r in 0..<rows {
                let dstR = inverse ? r : perm[r]
                let srcR = inverse ? perm[r] : r
                for dy in 0..<bh {
                    let sY = srcR * bh + dy
                    let dY = dstR * bh + dy
                    guard sY < h, dY < h else { continue }
                    for x in 0..<(w * 4) {
                        out[dY * w * 4 + x] = src[sY * w * 4 + x]
                    }
                }
            }
        case "block":
            let total = cols * rows
            let perm = permute(total, seed: seed)
            for idx in 0..<total {
                let srcIdx = inverse ? perm[idx] : idx
                let dstIdx = inverse ? idx : perm[idx]
                let sbx = (srcIdx % cols) * bw
                let sby = (srcIdx / cols) * bh
                let dbx = (dstIdx % cols) * bw
                let dby = (dstIdx / cols) * bh
                for dy in 0..<bh {
                    for dx in 0..<bw {
                        let sOff = ((sby + dy) * w + (sbx + dx)) * 4
                        let dOff = ((dby + dy) * w + (dbx + dx)) * 4
                        out[dOff + 0] = src[sOff + 0]
                        out[dOff + 1] = src[sOff + 1]
                        out[dOff + 2] = src[sOff + 2]
                        out[dOff + 3] = src[sOff + 3]
                    }
                }
            }
        default:  // horizontal
            let perm = permute(cols, seed: seed)
            for c in 0..<cols {
                let dstC = inverse ? c : perm[c]
                let srcC = inverse ? perm[c] : c
                for y in 0..<h {
                    for dx in 0..<bw {
                        let sOff = (y * w + srcC * bw + dx) * 4
                        let dOff = (y * w + dstC * bw + dx) * 4
                        out[dOff + 0] = src[sOff + 0]
                        out[dOff + 1] = src[sOff + 1]
                        out[dOff + 2] = src[sOff + 2]
                        out[dOff + 3] = src[sOff + 3]
                    }
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 24 & 25. `elbg` & `latticepal`

    public static func applyELBG(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        codebookLength: Int,
        steps: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        let nPix = w * h
        let k = max(2, min(min(256, nPix), codebookLength))
        var centers = [(Double, Double, Double)](repeating: (0, 0, 0), count: k)
        for c in 0..<k {
            let p = (c * nPix) / k
            centers[c] = (Double(src[p * 4]), Double(src[p * 4 + 1]), Double(src[p * 4 + 2]))
        }

        let iters = max(1, min(6, steps))
        var assign = [Int](repeating: 0, count: nPix)
        for _ in 0..<iters {
            var sums = [(Double, Double, Double)](repeating: (0, 0, 0), count: k)
            var counts = [Int](repeating: 0, count: k)
            for p in 0..<nPix {
                let b = Double(src[p * 4])
                let g = Double(src[p * 4 + 1])
                let r = Double(src[p * 4 + 2])
                var bestIdx = 0
                var bestDist = Double.greatestFiniteMagnitude
                for c in 0..<k {
                    let db = b - centers[c].0
                    let dg = g - centers[c].1
                    let dr = r - centers[c].2
                    let d = db * db + dg * dg + dr * dr
                    if d < bestDist {
                        bestDist = d
                        bestIdx = c
                    }
                }
                assign[p] = bestIdx
                sums[bestIdx].0 += b
                sums[bestIdx].1 += g
                sums[bestIdx].2 += r
                counts[bestIdx] += 1
            }
            for c in 0..<k where counts[c] > 0 {
                let inv = 1.0 / Double(counts[c])
                centers[c] = (sums[c].0 * inv, sums[c].1 * inv, sums[c].2 * inv)
            }
        }

        var out = src
        for p in 0..<nPix {
            let cen = centers[assign[p]]
            out[p * 4 + 0] = clampU8(cen.0)
            out[p * 4 + 1] = clampU8(cen.1)
            out[p * 4 + 2] = clampU8(cen.2)
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyLatticePal(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var buf = V14CreatorFilters.extractPackedBGRA(input)
        // Face-centered cubic (FCC) 256-level lattice quantization (step = 42.5)
        let step = 42.5
        for i in stride(from: 0, to: buf.count, by: 4) {
            let b = Double(buf[i + 0]) / step
            let g = Double(buf[i + 1]) / step
            let r = Double(buf[i + 2]) / step
            var qb = b.rounded()
            var qg = g.rounded()
            var qr = r.rounded()
            if (Int(qb + qg + qr) & 1) != 0 {
                let eb = abs(b - qb)
                let eg = abs(g - qg)
                let er = abs(r - qr)
                if eb >= eg && eb >= er {
                    qb += b >= qb ? 1.0 : -1.0
                } else if eg >= er {
                    qg += g >= qg ? 1.0 : -1.0
                } else {
                    qr += r >= qr ? 1.0 : -1.0
                }
            }
            buf[i + 0] = clampU8(qb * step)
            buf[i + 1] = clampU8(qg * step)
            buf[i + 2] = clampU8(qr * step)
        }
        return V14CreatorFilters.makePixelBufferBGRA(buf, width: w, height: h)
    }

    // MARK: - 26 & 27. `removelogo` & `dedot`

    public static func applyRemoveLogo(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        maskPath: String?
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let src = V14CreatorFilters.extractPackedBGRA(input)
        var mask = [Bool](repeating: false, count: w * h)

        if let path = maskPath, !path.isEmpty,
            let maskFrames = try? ImageFormatPipeline.decodeImageFramesBGRA(url: URL(filePath: path)),
            let firstMask = maskFrames.first
        {
            let mb = V14CreatorFilters.extractPackedBGRA(firstMask)
            let mw = firstMask.width
            let mh = firstMask.height
            for y in 0..<min(h, mh) {
                for x in 0..<min(w, mw) {
                    let idx = (y * mw + x) * 4
                    if mb[idx + 2] > 127 || mb[idx + 1] > 127 || mb[idx + 0] > 127 {
                        mask[y * w + x] = true
                    }
                }
            }
        } else {
            // Default bottom-right 10% corner box if no mask file provided
            let x0 = max(0, w - max(2, w / 10))
            let y0 = max(0, h - max(2, h / 10))
            for y in y0..<h {
                for x in x0..<w { mask[y * w + x] = true }
            }
        }

        var out = src
        for y in 0..<h {
            for x in 0..<w where mask[y * w + x] {
                var wSum = 0.0
                var accB = 0.0
                var accG = 0.0
                var accR = 0.0
                // Sample nearest unmasked boundary pixels along cardinal rays
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                    var step = 1
                    while step < max(w, h) {
                        let nx = x + dx * step
                        let ny = y + dy * step
                        if nx < 0 || nx >= w || ny < 0 || ny >= h { break }
                        if !mask[ny * w + nx] {
                            let wt = 1.0 / Double(step)
                            let nIdx = (ny * w + nx) * 4
                            accB += Double(src[nIdx + 0]) * wt
                            accG += Double(src[nIdx + 1]) * wt
                            accR += Double(src[nIdx + 2]) * wt
                            wSum += wt
                            break
                        }
                        step += 1
                    }
                }
                if wSum > 0 {
                    let idx = (y * w + x) * 4
                    out[idx + 0] = clampU8(accB / wSum)
                    out[idx + 1] = clampU8(accG / wSum)
                    out[idx + 2] = clampU8(accR / wSum)
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyDedot(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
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
        for i in stride(from: 0, to: cur.count, by: 4) {
            let diff =
                abs(Int(cur[i + 0]) - Int(prev[i + 0]))
                + abs(Int(cur[i + 1]) - Int(prev[i + 1]))
                + abs(Int(cur[i + 2]) - Int(prev[i + 2]))
            // Suppress low-amplitude alternating dot-crawl oscillation
            if diff < 48 {
                out[i + 0] = UInt8((Int(cur[i + 0]) + Int(prev[i + 0])) >> 1)
                out[i + 1] = UInt8((Int(cur[i + 1]) + Int(prev[i + 1])) >> 1)
                out[i + 2] = UInt8((Int(cur[i + 2]) + Int(prev[i + 2])) >> 1)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 28–33. Temporal & Stabilization Filters

    public static func applyBackgroundKey(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: Double,
        similarity: Double,
        blend: Double,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 5)
        guard hist.count >= 2 else { return input }
        let bg = hist[0]
        guard bg.count == cur.count else { return input }
        var out = cur
        let thr = max(0.001, max(threshold, similarity)) * 255.0
        let bld = max(0.0, blend) * 255.0

        for i in stride(from: 0, to: cur.count, by: 4) {
            let db = Double(cur[i + 0]) - Double(bg[i + 0])
            let dg = Double(cur[i + 1]) - Double(bg[i + 1])
            let dr = Double(cur[i + 2]) - Double(bg[i + 2])
            let dist = sqrt((db * db + dg * dg + dr * dr) / 3.0)
            let alpha: Double
            if dist <= thr {
                alpha = 0.0
            } else if bld > 1e-6 && dist < thr + bld {
                alpha = (dist - thr) / bld
            } else {
                alpha = 1.0
            }
            out[i + 3] = clampU8(Double(cur[i + 3]) * alpha)
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyLagfun(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        decay: Double,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return input }
        let prev = hist[0]
        let dec = max(0.0, min(1.0, decay))
        var out = cur
        for i in stride(from: 0, to: cur.count, by: 4) {
            for c in 0..<3 {
                let decayed = Int((Double(prev[i + c]) * dec).rounded())
                out[i + c] = UInt8(max(Int(cur[i + c]), decayed))
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyTLut2(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        expr: FilterExpr,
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
        for i in stride(from: 0, to: cur.count, by: 4) {
            for c in 0..<3 {
                let ctx = FilterExpr.Context(variables: [
                    "x": Double(prev[i + c]),
                    "y": Double(cur[i + c]),
                ])
                out[i + c] = clampU8(expr.evaluate(in: ctx))
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyTMidEqualizer(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 3)
        guard hist.count >= 2, hist[0].count == cur.count else { return input }
        let ref = hist[0]
        return applyMidEqualizerPair(cur: cur, ref: ref, width: w, height: h)
    }

    public static func applyMidEqualizerPair(
        cur: [UInt8],
        ref: [UInt8],
        width: Int,
        height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let n = max(1, width * height)
        var out = cur
        for c in 0..<3 {
            var h1 = [Int](repeating: 0, count: 256)
            var h2 = [Int](repeating: 0, count: 256)
            for p in 0..<n {
                h1[Int(cur[p * 4 + c])] += 1
                h2[Int(ref[p * 4 + c])] += 1
            }
            var cdf1 = [Double](repeating: 0, count: 256)
            var cdf2 = [Double](repeating: 0, count: 256)
            var s1 = 0
            var s2 = 0
            for i in 0..<256 {
                s1 += h1[i]
                s2 += h2[i]
                cdf1[i] = Double(s1) / Double(n)
                cdf2[i] = Double(s2) / Double(n)
            }
            var lut = [UInt8](repeating: 0, count: 256)
            for i in 0..<256 {
                let targetCDF = cdf1[i]
                var j = 0
                while j < 255 && cdf2[j] < targetCDF { j += 1 }
                lut[i] = UInt8((i + j) >> 1)
            }
            for p in 0..<n {
                out[p * 4 + c] = lut[Int(cur[p * 4 + c])]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: width, height: height)
    }

    public static func applyPhotosensitivity(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        threshold: Double,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return input }
        let prev = hist[0]
        var diffSum = 0.0
        for i in stride(from: 0, to: cur.count, by: 4) {
            let l1 = 0.299 * Double(cur[i + 2]) + 0.587 * Double(cur[i + 1]) + 0.114 * Double(cur[i + 0])
            let l0 = 0.299 * Double(prev[i + 2]) + 0.587 * Double(prev[i + 1]) + 0.114 * Double(prev[i + 0])
            diffSum += abs(l1 - l0)
        }
        let meanDiff = diffSum / Double(max(1, w * h))
        let limit = max(1.0, threshold * 10.0)
        guard meanDiff > limit else { return input }
        let blendCur = limit / meanDiff
        let blendPrev = 1.0 - blendCur
        var out = cur
        for i in stride(from: 0, to: cur.count, by: 4) {
            for c in 0..<3 {
                out[i + c] = clampU8(Double(cur[i + c]) * blendCur + Double(prev[i + c]) * blendPrev)
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyDeshake(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        rx: Int,
        ry: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let hist = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        guard hist.count >= 2, hist[0].count == cur.count else { return input }
        let prev = hist[0]
        let maxDX = max(1, min(16, min(rx, w / 4)))
        let maxDY = max(1, min(16, min(ry, h / 4)))
        var bestDX = 0
        var bestDY = 0
        var bestSAD = Int.max
        let stepX = max(1, w / 16)
        let stepY = max(1, h / 16)

        for dy in -maxDY...maxDY {
            for dx in -maxDX...maxDX {
                var sad = 0
                for y in stride(from: maxDY, to: h - maxDY, by: stepY) {
                    for x in stride(from: maxDX, to: w - maxDX, by: stepX) {
                        let i1 = (y * w + x) * 4
                        let i2 = ((y + dy) * w + (x + dx)) * 4
                        sad += abs(Int(cur[i1 + 1]) - Int(prev[i2 + 1]))
                    }
                }
                if sad < bestSAD {
                    bestSAD = sad
                    bestDX = dx
                    bestDY = dy
                }
            }
        }
        guard bestDX != 0 || bestDY != 0 else { return input }
        // Half-step damped compensation to smooth camera jitter
        let shiftX = -bestDX / 2
        let shiftY = -bestDY / 2
        var out = [UInt8](repeating: 0, count: cur.count)
        for y in 0..<h {
            let sy = max(0, min(h - 1, y - shiftY))
            for x in 0..<w {
                let sx = max(0, min(w - 1, x - shiftX))
                let sIdx = (sy * w + sx) * 4
                let dIdx = (y * w + x) * 4
                out[dIdx + 0] = cur[sIdx + 0]
                out[dIdx + 1] = cur[sIdx + 1]
                out[dIdx + 2] = cur[sIdx + 2]
                out[dIdx + 3] = cur[sIdx + 3]
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 34–38. Apple Hardware-Path & Unified Memory Surface Filters

    public static func applyHardwareSurfaceRoundTrip(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, nil, &pb)
        guard status == kCVReturnSuccess, let pixelBuffer = pb else { return input }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return input }
        let dstView = vImage.PixelBuffer<vImage.Interleaved8x4>(
            data: base,
            width: w,
            height: h,
            byteCountPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            pixelFormat: vImage.Interleaved8x4.self
        )
        input.copy(to: dstView)
        let out = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
        dstView.copy(to: out)
        return out
    }

    public static func applyPremultiplyDynamic(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        unpremultiply: Bool
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        if unpremultiply {
            return VideoFilterProcessor.unpremultiply(input)
        }
        return VideoFilterProcessor.hasPartialAlpha(input) ? VideoFilterProcessor.premultiply(input) : input
    }
}
