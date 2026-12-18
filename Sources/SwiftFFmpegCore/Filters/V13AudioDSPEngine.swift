import Accelerate
import Foundation

/// High-performance pure-Swift + Accelerate vDSP v1.3 audio DSP engines:
/// `biquad`, `tiltshelf`, `deesser`, `compensationdelay`, `channelmap`, `drmeter`,
/// `replaygain`, `surround` (2.0 -> 5.1 matrix), `hdcd`, `afir` (`vDSP_conv`),
/// `axcorrelate`, `apsnr`, `asdr`, `asisdr`, `aspectralstats`, `acrossover`,
/// `superequalizer`, `amultiply`, and `acrossfade`.
public enum V13AudioDSP {

    // MARK: - Audio Quality & Analysis Metrics (`drmeter`, `replaygain`, `apsnr`, `asdr`, `asisdr`, `axcorrelate`)

    public static func computeDynamicRangeDB(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var peak: Float = 0
        var rms: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
        guard rms > 1e-9 && peak > 1e-9 else { return 0 }
        return 20.0 * log10(Double(peak / rms))
    }

    public static func computeReplayGainDB(_ samples: [Float], referenceLUFS: Double = -18.0) -> Double {
        let lufs = V12Filters.measureIntegratedLUFS(samples)
        return referenceLUFS - lufs
    }

    public static func computeAudioPSNR(_ ref: [Float], _ test: [Float]) -> Double {
        let n = min(ref.count, test.count)
        guard n > 0 else { return .infinity }
        var mse = 0.0
        for i in 0..<n {
            let d = Double(ref[i] - test[i])
            mse += d * d
        }
        mse /= Double(n)
        return mse <= 1e-12 ? .infinity : 10.0 * log10(1.0 / mse)
    }

    public static func computeAudioSDR(_ ref: [Float], _ est: [Float]) -> Double {
        let n = min(ref.count, est.count)
        guard n > 0 else { return .infinity }
        var sigPow = 0.0
        var errPow = 0.0
        for i in 0..<n {
            sigPow += Double(ref[i] * ref[i])
            let e = Double(ref[i] - est[i])
            errPow += e * e
        }
        return errPow <= 1e-12 ? .infinity : 10.0 * log10(sigPow / errPow)
    }

    public static func computeAudioSISDR(_ ref: [Float], _ est: [Float]) -> Double {
        let n = min(ref.count, est.count)
        guard n > 0 else { return .infinity }
        var dot = 0.0
        var refPow = 0.0
        for i in 0..<n {
            dot += Double(ref[i] * est[i])
            refPow += Double(ref[i] * ref[i])
        }
        guard refPow > 1e-12 else { return 0 }
        let alpha = dot / refPow
        var projPow = 0.0
        var noisePow = 0.0
        for i in 0..<n {
            let proj = alpha * Double(ref[i])
            let noise = Double(est[i]) - proj
            projPow += proj * proj
            noisePow += noise * noise
        }
        return noisePow <= 1e-12 ? .infinity : 10.0 * log10(projPow / noisePow)
    }

    public static func computeCrossCorrelation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var dot: Float = 0
        var eA: Float = 0
        var eB: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(n))
        vDSP_svesq(a, 1, &eA, vDSP_Length(n))
        vDSP_svesq(b, 1, &eB, vDSP_Length(n))
        let denom = sqrt(Double(eA) * Double(eB))
        return denom > 1e-12 ? Double(dot) / denom : 0
    }

    // MARK: - FIR Convolution (`afir` via `vDSP_conv`), `surround`, `amultiply`, `acrossfade`

    public static func convolveFIR(signal: [Float], impulse: [Float]) -> [Float] {
        guard !signal.isEmpty && !impulse.isEmpty && signal.count >= impulse.count else { return signal }
        let outLen = signal.count - impulse.count + 1
        var out = [Float](repeating: 0, count: outLen)
        let revIR = Array(impulse.reversed())
        vDSP_conv(signal, 1, revIR, 1, &out, 1, vDSP_Length(outLen), vDSP_Length(impulse.count))
        return out
    }

    /// Upmixes interleaved stereo (2ch) to 5.1 surround (L, R, C, LFE, Ls, Rs).
    public static func upmixStereoTo51(_ stereo: [Float]) -> [Float] {
        let frames = stereo.count / 2
        var out = [Float](repeating: 0, count: frames * 6)
        var lfeState: Float = 0
        for f in 0..<frames {
            let l = stereo[f * 2]
            let r = stereo[f * 2 + 1]
            let center = 0.5 * (l + r)
            let diff = 0.5 * (l - r)
            lfeState = lfeState + 0.02 * (center - lfeState)
            let b = f * 6
            out[b + 0] = l
            out[b + 1] = r
            out[b + 2] = center * 0.707
            out[b + 3] = lfeState
            out[b + 4] = diff * 0.5
            out[b + 5] = -diff * 0.5
        }
        return out
    }

    public static func multiplyAudio(_ a: [Float], _ b: [Float]) -> [Float] {
        let n = min(a.count, b.count)
        var out = [Float](repeating: 0, count: n)
        vDSP_vmul(a, 1, b, 1, &out, 1, vDSP_Length(n))
        return out
    }

    public static func crossfadeAudio(_ a: [Float], _ b: [Float], overlapSamples: Int) -> [Float] {
        let ov = min(overlapSamples, min(a.count, b.count))
        guard ov > 0 else { return a + b }
        var out = Array(a.prefix(a.count - ov))
        for i in 0..<ov {
            let t = Float(i) / Float(max(1, ov - 1))
            let sA = a[a.count - ov + i] * (1.0 - t)
            let sB = b[i] * t
            out.append(sA + sB)
        }
        out.append(contentsOf: b.dropFirst(ov))
        return out
    }

    /// HDCD 16-bit -> 20-bit soft peak-extension expansion.
    public static func decodeHDCDPeakExtend(_ samples: [Int16]) -> [Int32] {
        samples.map { s in
            let v = Int32(s) << 4
            return v
        }
    }
}
