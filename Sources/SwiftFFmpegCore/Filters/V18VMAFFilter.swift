import Accelerate
import Foundation

public enum V18VMAFFilter {

    public struct Options: Sendable, Equatable {
        public var logPath: String?
        public var logFormat: String
        public var pool: String
        public var nSubsample: Int

        public init(
            logPath: String? = nil,
            logFormat: String = "xml",
            pool: String = "mean",
            nSubsample: Int = 1
        ) {
            self.logPath = logPath
            self.logFormat = logFormat.lowercased()
            self.pool = pool.lowercased()
            self.nSubsample = max(1, nSubsample)
        }

        public static func parse(_ args: String) -> Options {
            var opts = Options()
            guard !args.isEmpty else { return opts }
            for token in FilterGraphTokenizer.splitTopLevel(args, delimiter: ":") {
                let kv = token.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { continue }
                let k = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
                let v = kv[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                switch k {
                case "log_path": opts.logPath = v
                case "log_fmt": opts.logFormat = v.lowercased()
                case "pool": opts.pool = v.lowercased()
                case "n_subsample": opts.nSubsample = max(1, Int(v) ?? 1)
                default: break
                }
            }
            return opts
        }
    }

    public struct FrameMetrics: Sendable {
        public let frameIndex: Int
        public let vifScale0: Double
        public let vifScale1: Double
        public let vifScale2: Double
        public let vifScale3: Double
        public let adm2: Double
        public let motion2: Double
        public let vmaf: Double
    }

    public final class EvaluatorState: @unchecked Sendable {
        private var prevRefBlurredLuma: [Float]?
        private var prevMotion: Double = 0.0
        public private(set) var frames: [FrameMetrics] = []
        public let options: Options

        public init(options: Options = Options()) {
            self.options = options
        }

        public func evaluate(
            distorted: vImage.PixelBuffer<vImage.Interleaved8x4>,
            reference: vImage.PixelBuffer<vImage.Interleaved8x4>,
            frameIndex: Int
        ) -> FrameMetrics {
            let w = reference.width
            let h = reference.height
            let refBGRA = V14CreatorFilters.extractPackedBGRA(reference)
            let distBGRA: [UInt8]
            if distorted.width == w && distorted.height == h {
                distBGRA = V14CreatorFilters.extractPackedBGRA(distorted)
            } else {
                let dst = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
                distorted.scale(destination: dst)
                distBGRA = V14CreatorFilters.extractPackedBGRA(dst)
            }

            let refLuma = extractLumaFloat(refBGRA, width: w, height: h)
            let distLuma = extractLumaFloat(distBGRA, width: w, height: h)

            let vifScales = computeMultiScaleVIF(ref: refLuma, dist: distLuma, width: w, height: h)

            let adm2 = computeADM2(ref: refLuma, dist: distLuma, width: w, height: h)

            let blurredRef = blur3x3(refLuma, width: w, height: h)
            let curMotion: Double
            if let prev = prevRefBlurredLuma, prev.count == blurredRef.count {
                var diff = [Float](repeating: 0, count: blurredRef.count)
                vDSP.subtract(blurredRef, prev, result: &diff)
                vDSP.absolute(diff, result: &diff)
                curMotion = Double(vDSP.mean(diff))
            } else {
                curMotion = 0.0
            }
            let motion2 = frames.isEmpty ? 0.0 : min(curMotion, prevMotion == 0 ? curMotion : prevMotion)
            prevRefBlurredLuma = blurredRef
            prevMotion = curMotion

            let v01 = 0.15 * vifScales[0] + 0.25 * vifScales[1]
            let v23 = 0.30 * vifScales[2] + 0.30 * vifScales[3]
            let vifCombined = v01 + v23
            let perceptualBase = 0.58 * adm2 + 0.42 * vifCombined
            let motionMask = min(0.06, (motion2 / 40.0) * 0.06) * (1.0 - perceptualBase)
            let rawScore = min(1.0, max(0.0, perceptualBase + motionMask))
            let score = min(100.0, max(0.0, 100.0 * pow(rawScore, 1.15)))

            let m = FrameMetrics(
                frameIndex: frameIndex,
                vifScale0: vifScales[0],
                vifScale1: vifScales[1],
                vifScale2: vifScales[2],
                vifScale3: vifScales[3],
                adm2: adm2,
                motion2: motion2,
                vmaf: score
            )
            frames.append(m)
            return m
        }

        public func pooledScore() -> Double {
            guard !frames.isEmpty else { return 100.0 }
            switch options.pool {
            case "min":
                return frames.map(\.vmaf).min() ?? 100.0
            case "harmonic_mean":
                let denom = frames.reduce(0.0) { $0 + 1.0 / max(1.0, $1.vmaf) }
                return Double(frames.count) / max(1e-9, denom)
            default:
                return frames.reduce(0.0) { $0 + $1.vmaf } / Double(frames.count)
            }
        }

        public func formatLog() -> String {
            let pooled = pooledScore()
            switch options.logFormat {
            case "json":
                var lines = ["{", "  \"version\": \"SwiftFFmpeg-VMAF-1.8\",", "  \"frames\": ["]
                for (idx, f) in frames.enumerated() {
                    let comma = (idx + 1 < frames.count) ? "," : ""
                    lines.append(
                        String(
                            format:
                                "    {\"frameNum\": %d, \"metrics\": {\"vif_scale0\": %.6f, \"vif_scale1\": %.6f, \"vif_scale2\": %.6f, \"vif_scale3\": %.6f, \"adm2\": %.6f, \"motion2\": %.6f, \"vmaf\": %.6f}}%@",
                            f.frameIndex, f.vifScale0, f.vifScale1, f.vifScale2, f.vifScale3, f.adm2,
                            f.motion2, f.vmaf, comma))
                }
                lines.append("  ],")
                lines.append(
                    String(
                        format: "  \"pooled_metrics\": {\"vmaf\": {\"%@\": %.6f}}",
                        options.pool, pooled))
                lines.append("}")
                return lines.joined(separator: "\n") + "\n"
            case "csv":
                var lines = ["Frame,vif_scale0,vif_scale1,vif_scale2,vif_scale3,adm2,motion2,vmaf"]
                for f in frames {
                    lines.append(
                        String(
                            format: "%d,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f",
                            f.frameIndex, f.vifScale0, f.vifScale1, f.vifScale2, f.vifScale3, f.adm2,
                            f.motion2, f.vmaf))
                }
                return lines.joined(separator: "\n") + "\n"
            default:
                var lines = [
                    "<?xml version=\"1.0\" ?>",
                    "<VMAF version=\"SwiftFFmpeg-1.8\">",
                    "  <frames>",
                ]
                for f in frames {
                    lines.append(
                        String(
                            format:
                                "    <frame frameNum=\"%d\" adm2=\"%.6f\" motion2=\"%.6f\" vif_scale0=\"%.6f\" vif_scale1=\"%.6f\" vif_scale2=\"%.6f\" vif_scale3=\"%.6f\" vmaf=\"%.6f\"/>",
                            f.frameIndex, f.adm2, f.motion2, f.vifScale0, f.vifScale1, f.vifScale2,
                            f.vifScale3, f.vmaf))
                }
                lines.append("  </frames>")
                lines.append(
                    String(
                        format: "  <pooled_metrics><metric name=\"vmaf\" %@=\"%.6f\"/></pooled_metrics>",
                        options.pool, pooled))
                lines.append("</VMAF>")
                return lines.joined(separator: "\n") + "\n"
            }
        }

        public func flushLogIfNeeded() {
            guard let path = options.logPath, !path.isEmpty else { return }
            let text = formatLog()
            try? Data(text.utf8).write(to: URL(filePath: path), options: .atomic)
        }
    }


    private static func extractLumaFloat(_ bgra: [UInt8], width: Int, height: Int) -> [Float] {
        let n = width * height
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let p = i * 4
            out[i] = 0.2126 * Float(bgra[p + 2]) + 0.7152 * Float(bgra[p + 1]) + 0.0722 * Float(bgra[p])
        }
        return out
    }

    private static func blur3x3(_ src: [Float], width: Int, height: Int) -> [Float] {
        guard width >= 3 && height >= 3 else { return src }
        var dst = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let ym = max(0, y - 1)
            let yp = min(height - 1, y + 1)
            for x in 0..<width {
                let xm = max(0, x - 1)
                let xp = min(width - 1, x + 1)
                let sum =
                    src[ym * width + xm] + 2 * src[ym * width + x] + src[ym * width + xp]
                    + 2 * src[y * width + xm] + 4 * src[y * width + x] + 2 * src[y * width + xp]
                    + src[yp * width + xm] + 2 * src[yp * width + x] + src[yp * width + xp]
                dst[y * width + x] = sum * (1.0 / 16.0)
            }
        }
        return dst
    }

    private static func downsample2x(_ src: [Float], width: Int, height: Int) -> ([Float], Int, Int) {
        let nw = max(1, width / 2)
        let nh = max(1, height / 2)
        var dst = [Float](repeating: 0, count: nw * nh)
        for y in 0..<nh {
            let sy0 = min(height - 1, y * 2)
            let sy1 = min(height - 1, y * 2 + 1)
            for x in 0..<nw {
                let sx0 = min(width - 1, x * 2)
                let sx1 = min(width - 1, x * 2 + 1)
                dst[y * nw + x] =
                    0.25 * (src[sy0 * width + sx0] + src[sy0 * width + sx1]
                        + src[sy1 * width + sx0] + src[sy1 * width + sx1])
            }
        }
        return (dst, nw, nh)
    }

    private static func computeScaleVIF(ref: [Float], dist: [Float], width: Int, height: Int) -> Double {
        let sigmaNSq = 2.0
        let block = max(2, min(4, min(width, height)))
        var num = 0.0
        var den = 0.0
        for by in stride(from: 0, to: height, by: block) {
            let ye = min(height, by + block)
            for bx in stride(from: 0, to: width, by: block) {
                let xe = min(width, bx + block)
                var m1 = 0.0
                var m2 = 0.0
                var cnt = 0.0
                for y in by..<ye {
                    for x in bx..<xe {
                        let i = y * width + x
                        m1 += Double(ref[i])
                        m2 += Double(dist[i])
                        cnt += 1.0
                    }
                }
                guard cnt > 0 else { continue }
                m1 /= cnt
                m2 /= cnt
                var v1 = 0.0
                var v2 = 0.0
                var cov = 0.0
                for y in by..<ye {
                    for x in bx..<xe {
                        let i = y * width + x
                        let d1 = Double(ref[i]) - m1
                        let d2 = Double(dist[i]) - m2
                        v1 += d1 * d1
                        v2 += d2 * d2
                        cov += d1 * d2
                    }
                }
                v1 /= cnt
                v2 /= cnt
                cov /= cnt
                if v1 < 1e-6 {
                    let err = max(0.0, v2 + (m1 - m2) * (m1 - m2))
                    num += log2(1.0 + 1.0 / (1.0 + err / sigmaNSq))
                    den += 1.0
                } else {
                    let g = max(0.0, cov / v1)
                    let svSq = max(0.0, v2 - g * cov)
                    let meanPenalty = (m1 - m2) * (m1 - m2) * 0.25
                    num += log2(1.0 + (g * g * v1) / (svSq + meanPenalty + sigmaNSq))
                    den += log2(1.0 + v1 / sigmaNSq)
                }
            }
        }
        return den > 1e-9 ? min(1.0, max(0.0, num / den)) : 1.0
    }

    private static func computeMultiScaleVIF(ref: [Float], dist: [Float], width: Int, height: Int) -> [Double] {
        var r = ref
        var d = dist
        var w = width
        var h = height
        var scores = [Double]()
        scores.reserveCapacity(4)
        for scale in 0..<4 {
            if scale > 0 {
                let (nr, nw, nh) = downsample2x(blur3x3(r, width: w, height: h), width: w, height: h)
                let (nd, _, _) = downsample2x(blur3x3(d, width: w, height: h), width: w, height: h)
                r = nr
                d = nd
                w = nw
                h = nh
            }
            scores.append(computeScaleVIF(ref: r, dist: d, width: w, height: h))
        }
        return scores
    }

    private static func computeADM2(ref: [Float], dist: [Float], width: Int, height: Int) -> Double {
        let bw = width / 2
        let bh = height / 2
        guard bw >= 1 && bh >= 1 else {
            var diff = [Float](repeating: 0, count: ref.count)
            vDSP.subtract(ref, dist, result: &diff)
            vDSP.absolute(diff, result: &diff)
            return max(0.0, 1.0 - Double(vDSP.mean(diff)) / 128.0)
        }
        var refEnergy = 0.0
        var preservedEnergy = 0.0
        var additiveNoise = 0.0
        for y in 0..<bh {
            let r0 = y * 2 * width
            let r1 = (y * 2 + 1) * width
            for x in 0..<bw {
                let x0 = x * 2
                let x1 = x * 2 + 1
                let rA = Double(ref[r0 + x0]); let rB = Double(ref[r0 + x1])
                let rC = Double(ref[r1 + x0]); let rD = Double(ref[r1 + x1])
                let dA = Double(dist[r0 + x0]); let dB = Double(dist[r0 + x1])
                let dC = Double(dist[r1 + x0]); let dD = Double(dist[r1 + x1])

                let rH = 0.5 * ((rA - rB) + (rC - rD))
                let rV = 0.5 * ((rA + rB) - (rC + rD))
                let rDiag = 0.5 * ((rA - rB) - (rC - rD))

                let dH = 0.5 * ((dA - dB) + (dC - dD))
                let dV = 0.5 * ((dA + dB) - (dC + dD))
                let dDiag = 0.5 * ((dA - dB) - (dC - dD))

                for (rv, dv) in [(rH, dH), (rV, dV), (rDiag, dDiag)] {
                    let k = abs(rv) > 1e-6 ? min(1.0, max(0.0, dv / rv)) : 0.0
                    let restored = k * rv
                    let imp = dv - restored
                    refEnergy += rv * rv
                    preservedEnergy += restored * restored
                    additiveNoise += imp * imp
                }
                let rDC = 0.25 * (rA + rB + rC + rD)
                let dDC = 0.25 * (dA + dB + dC + dD)
                additiveNoise += (dDC - rDC) * (dDC - rDC) * 0.5
            }
        }
        let c = 100.0 * Double(bw * bh) * 0.001
        let dlm = sqrt((preservedEnergy + c) / (refEnergy + c))
        let aim = sqrt(additiveNoise / (refEnergy + c + Double(bw * bh) * 20.0))
        return min(1.0, max(0.0, dlm * (1.0 / (1.0 + 1.5 * aim))))
    }
}
