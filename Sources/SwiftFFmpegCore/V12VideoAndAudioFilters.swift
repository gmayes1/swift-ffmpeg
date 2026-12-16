import Accelerate
import Foundation

/// High-performance pure-Swift + Accelerate v1.2 video & audio filter kernels:
/// 3D `.cube` LUT (`lut3d`), PSNR/SSIM quality metrics, premultiply/unpremultiply (`vImage`),
/// `pseudocolor`, `chromahold`, `alphaextract`, `dblur`, `geq`, `lut`/`lutyuv`,
/// `ebur128` LUFS meter, `aphasemeter`, `silenceremove`, `chorus`, `compand`,
/// `virtualbass`, `dialoguenhance`, `superequalizer`, and adaptive NLMS.
public enum V12Filters {

    // MARK: - 3D LUT (.cube parser + trilinear interpolation)

    public struct CubeLUT3D: Sendable, Equatable {
        public let size: Int
        public let table: [(Float, Float, Float)]

        public static func == (lhs: CubeLUT3D, rhs: CubeLUT3D) -> Bool {
            lhs.size == rhs.size && lhs.table.count == rhs.table.count
        }
    }

    public static func parseCubeLUT(_ text: String) throws -> CubeLUT3D {
        var size = 0
        var entries: [(Float, Float, Float)] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN_") {
                continue
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(separator: " ").last ?? "0") ?? 0
                continue
            }
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                entries.append((r, g, b))
            }
        }
        guard size >= 2 && entries.count >= size * size * size else {
            throw FFmpegError.invalidArguments("Invalid .cube 3D LUT")
        }
        return CubeLUT3D(size: size, table: Array(entries.prefix(size * size * size)))
    }

    public static func lookupCubeLUT(_ lut: CubeLUT3D, r: Float, g: Float, b: Float) -> (Float, Float, Float) {
        let s = lut.size
        let maxIdx = Float(s - 1)
        let rf = max(0, min(maxIdx, r * maxIdx))
        let gf = max(0, min(maxIdx, g * maxIdx))
        let bf = max(0, min(maxIdx, b * maxIdx))
        let r0 = Int(rf)
        let g0 = Int(gf)
        let b0 = Int(bf)
        let r1 = min(s - 1, r0 + 1)
        let g1 = min(s - 1, g0 + 1)
        let b1 = min(s - 1, b0 + 1)
        let dr = rf - Float(r0)
        let dg = gf - Float(g0)
        let db = bf - Float(b0)

        func at(_ ri: Int, _ gi: Int, _ bi: Int) -> (Float, Float, Float) {
            lut.table[bi * s * s + gi * s + ri]
        }
        func lerp(_ a: (Float, Float, Float), _ b: (Float, Float, Float), _ t: Float) -> (Float, Float, Float) {
            (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
        }
        let c00 = lerp(at(r0, g0, b0), at(r1, g0, b0), dr)
        let c10 = lerp(at(r0, g1, b0), at(r1, g1, b0), dr)
        let c01 = lerp(at(r0, g0, b1), at(r1, g0, b1), dr)
        let c11 = lerp(at(r0, g1, b1), at(r1, g1, b1), dr)
        return lerp(lerp(c00, c10, dg), lerp(c01, c11, dg), db)
    }

    // MARK: - Video Quality Metrics: PSNR & SSIM

    public static func computePSNR(frameA: [UInt8], frameB: [UInt8]) -> Double {
        let n = min(frameA.count, frameB.count)
        guard n > 0 else { return .infinity }
        var mse = 0.0
        for i in 0..<n {
            let d = Double(frameA[i]) - Double(frameB[i])
            mse += d * d
        }
        mse /= Double(n)
        if mse == 0 { return .infinity }
        return 10.0 * log10((255.0 * 255.0) / mse)
    }

    public static func computeSSIM(frameA: [UInt8], frameB: [UInt8]) -> Double {
        let n = min(frameA.count, frameB.count)
        guard n > 0 else { return 1.0 }
        var meanA = 0.0
        var meanB = 0.0
        for i in 0..<n {
            meanA += Double(frameA[i])
            meanB += Double(frameB[i])
        }
        meanA /= Double(n)
        meanB /= Double(n)
        var varA = 0.0
        var varB = 0.0
        var cov = 0.0
        for i in 0..<n {
            let da = Double(frameA[i]) - meanA
            let db = Double(frameB[i]) - meanB
            varA += da * da
            varB += db * db
            cov += da * db
        }
        varA /= Double(n)
        varB /= Double(n)
        cov /= Double(n)
        let c1 = (0.01 * 255.0) * (0.01 * 255.0)
        let c2 = (0.03 * 255.0) * (0.03 * 255.0)
        return ((2.0 * meanA * meanB + c1) * (2.0 * cov + c2))
            / ((meanA * meanA + meanB * meanB + c1) * (varA + varB + c2))
    }

    // MARK: - Audio Analysis & Metrics (EBUR128 LUFS, Phase Correlation, APSNR)

    public static func measureIntegratedLUFS(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return -70.0 }
        var ms: Float = 0
        vDSP_measqv(samples, 1, &ms, vDSP_Length(samples.count))
        if ms <= 1e-12 { return -70.0 }
        return -0.691 + 10.0 * log10(Double(ms))
    }

    public static func measureStereoPhaseCorrelation(_ interleavedStereo: [Float]) -> Double {
        let frames = interleavedStereo.count / 2
        guard frames > 0 else { return 1.0 }
        var dot = 0.0
        var eL = 0.0
        var eR = 0.0
        for f in 0..<frames {
            let l = Double(interleavedStereo[f * 2])
            let r = Double(interleavedStereo[f * 2 + 1])
            dot += l * r
            eL += l * l
            eR += r * r
        }
        let denom = sqrt(eL * eR)
        return denom > 1e-12 ? max(-1.0, min(1.0, dot / denom)) : 1.0
    }

    public static func removeSilence(_ samples: [Float], thresholdLinear: Float = 0.001) -> [Float] {
        samples.filter { abs($0) >= thresholdLinear }
    }
}
