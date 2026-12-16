import Accelerate
import Foundation

public enum AudioFilter: Sendable {
    case anull
    case volume(Float)
    case aresample(sampleRate: Int)
    case aformat(sampleFormat: AudioSampleFormat?, sampleRate: Int?, channels: Int?)
    case highpass(frequency: Double, q: Double)
    case lowpass(frequency: Double, q: Double)
    case bandpass(frequency: Double, q: Double)
    case equalizer(frequency: Double, q: Double, gainDB: Double)
    case afade(isFadeOut: Bool, startSeconds: Double, durationSeconds: Double)
    case atempo(factor: Double)
    case loudnorm(targetRMSDB: Double)
    case silencedetect(noiseDB: Double, durationSeconds: Double)

    public static func parseChain(_ graph: String?) throws -> [AudioFilter] {
        guard let graph, !graph.trimmingCharacters(in: .whitespaces).isEmpty else {
            return []
        }
        var filters: [AudioFilter] = []
        for rawItem in graph.split(separator: ",") {
            let item = rawItem.trimmingCharacters(in: .whitespaces)
            let parts = item.split(separator: "=", maxSplits: 1)
            let name = String(parts[0]).lowercased()
            let arg = parts.count > 1 ? String(parts[1]) : ""
            let kv = parseKeyValues(arg)

            switch name {
            case "anull":
                filters.append(.anull)
            case "volume":
                let val = kv["volume"] ?? arg
                guard let factor = parseVolumeFactor(val) else {
                    throw FFmpegError.unsupportedFilter("volume=\(arg)")
                }
                filters.append(.volume(factor))
            case "aresample":
                guard let sr = Int(arg), sr > 0 else {
                    throw FFmpegError.unsupportedFilter("aresample=\(arg)")
                }
                filters.append(.aresample(sampleRate: sr))
            case "aformat":
                var fmt: AudioSampleFormat?
                var sr: Int?
                var ch: Int?
                for (k, v) in kv {
                    switch k {
                    case "sample_fmts", "f": fmt = AudioSampleFormat(ffmpegFormat: v)
                    case "sample_rates", "r": sr = Int(v)
                    case "channel_layouts", "c":
                        if v.lowercased() == "mono" { ch = 1 }
                        else if v.lowercased() == "stereo" { ch = 2 }
                        else { ch = Int(v) }
                    default: break
                    }
                }
                filters.append(.aformat(sampleFormat: fmt, sampleRate: sr, channels: ch))
            case "highpass":
                let freq = (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? Double(arg) ?? 200.0
                let q = kv["w"].flatMap(Double.init) ?? 0.70710678
                filters.append(.highpass(frequency: max(1.0, freq), q: max(0.1, q)))
            case "lowpass":
                let freq = (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? Double(arg) ?? 500.0
                let q = kv["w"].flatMap(Double.init) ?? 0.70710678
                filters.append(.lowpass(frequency: max(1.0, freq), q: max(0.1, q)))
            case "bandpass":
                let freq = (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? Double(arg) ?? 1000.0
                let q = kv["w"].flatMap(Double.init) ?? 1.0
                filters.append(.bandpass(frequency: max(1.0, freq), q: max(0.1, q)))
            case "equalizer":
                let freq = (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? 1000.0
                let q = (kv["w"] ?? kv["width"]).flatMap(Double.init) ?? 1.0
                let g = (kv["g"] ?? kv["gain"]).flatMap(Double.init) ?? 0.0
                filters.append(.equalizer(frequency: max(1.0, freq), q: max(0.1, q), gainDB: g))
            case "afade":
                let type = (kv["t"] ?? kv["type"] ?? "in").lowercased()
                let st = (kv["st"] ?? kv["start_time"]).flatMap(Double.init) ?? 0.0
                let dur = (kv["d"] ?? kv["duration"]).flatMap(Double.init) ?? 1.0
                filters.append(.afade(isFadeOut: type == "out", startSeconds: st, durationSeconds: max(0.001, dur)))
            case "atempo":
                guard let tempo = Double(arg), tempo >= 0.5, tempo <= 2.0 else {
                    throw FFmpegError.unsupportedFilter("atempo=\(arg)")
                }
                filters.append(.atempo(factor: tempo))
            case "loudnorm", "dynaudnorm":
                let target = (kv["i"] ?? kv["integrated"]).flatMap(Double.init) ?? -16.0
                filters.append(.loudnorm(targetRMSDB: target))
            case "silencedetect":
                let noiseStr = kv["n"] ?? kv["noise"] ?? "-60dB"
                let noiseDB = parseDB(noiseStr) ?? -60.0
                let dur = (kv["d"] ?? kv["duration"]).flatMap(Double.init) ?? 2.0
                filters.append(.silencedetect(noiseDB: noiseDB, durationSeconds: max(0.01, dur)))
            default:
                throw FFmpegError.unsupportedFilter(item)
            }
        }
        return filters
    }

    private static func parseKeyValues(_ text: String) -> [String: String] {
        var dict: [String: String] = [:]
        for kv in text.split(separator: ":") {
            let pair = kv.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                dict[pair[0].lowercased()] = String(pair[1])
            }
        }
        return dict
    }

    private static func parseDB(_ text: String) -> Double? {
        let lower = text.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasSuffix("db") {
            return Double(lower.dropLast(2))
        }
        if let linear = Double(lower), linear > 0 {
            return 20.0 * log10(linear)
        }
        return nil
    }

    private static func parseVolumeFactor(_ text: String) -> Float? {
        let lower = text.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasSuffix("db") {
            guard let db = Float(lower.dropLast(2)) else { return nil }
            return powf(10.0, db / 20.0)
        }
        return Float(lower)
    }
}

/// Stateful per-stream DSP processor executing `AudioFilter` chains on interleaved `Float` samples.
public final class AudioDSPProcessor {
    private enum Stage {
        case volume(Float)
        case biquad(vDSP.Biquad<Float>)
        case fade(isFadeOut: Bool, startSeconds: Double, durationSeconds: Double)
        case atempo(factor: Double)
        case loudnorm(targetLinearRMS: Float)
        case silencedetect(thresholdLinear: Float, minDuration: Double, inSilence: Bool, silenceStart: Double)
    }

    private var stages: [Stage] = []
    private let sampleRate: Double
    private let channels: Int
    private var processedFrames: Int = 0
    private var runningEnvelope: Float = 0.1
    private var tempoRemainder: [Float] = []

    public init(filters: [AudioFilter], sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(1, channels)

        for filter in filters {
            switch filter {
            case .anull, .aresample, .aformat:
                break
            case let .volume(gain):
                if abs(gain - 1.0) > 1e-6 {
                    stages.append(.volume(gain))
                }
            case let .highpass(freq, q):
                if let bq = makeBiquad(kind: .highpass, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case let .lowpass(freq, q):
                if let bq = makeBiquad(kind: .lowpass, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case let .bandpass(freq, q):
                if let bq = makeBiquad(kind: .bandpass, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case let .equalizer(freq, q, gainDB):
                if let bq = makeBiquad(kind: .peaking, freq: freq, q: q, gainDB: gainDB) {
                    stages.append(.biquad(bq))
                }
            case let .afade(isOut, st, dur):
                stages.append(.fade(isFadeOut: isOut, startSeconds: st, durationSeconds: dur))
            case let .atempo(factor):
                if abs(factor - 1.0) > 1e-4 {
                    stages.append(.atempo(factor: factor))
                }
            case let .loudnorm(targetDB):
                let targetRMS = Float(pow(10.0, targetDB / 20.0))
                stages.append(.loudnorm(targetLinearRMS: targetRMS))
            case let .silencedetect(noiseDB, dur):
                let threshold = Float(pow(10.0, noiseDB / 20.0))
                stages.append(.silencedetect(
                    thresholdLinear: threshold,
                    minDuration: dur,
                    inSilence: false,
                    silenceStart: 0.0
                ))
            }
        }
    }

    public var isIdentity: Bool {
        stages.isEmpty
    }

    public func process(_ samples: inout [Float]) {
        guard !stages.isEmpty, !samples.isEmpty else {
            processedFrames += samples.count / channels
            return
        }

        let inputFrames = samples.count / channels
        var scratch = [Float](repeating: 0, count: samples.count)

        for idx in stages.indices {
            switch stages[idx] {
            case let .volume(gain):
                vDSP.multiply(gain, samples, result: &scratch)
                samples = scratch

            case var .biquad(bq):
                if scratch.count != samples.count { scratch = [Float](repeating: 0, count: samples.count) }
                bq.apply(input: samples, output: &scratch)
                samples = scratch
                stages[idx] = .biquad(bq)

            case let .fade(isOut, st, dur):
                let frames = samples.count / channels
                for f in 0..<frames {
                    let t = Double(processedFrames + f) / sampleRate
                    let p = max(0.0, min(1.0, (t - st) / dur))
                    let gain = Float(isOut ? (1.0 - p) : p)
                    let base = f * channels
                    for c in 0..<channels {
                        samples[base + c] *= gain
                    }
                }

            case let .loudnorm(targetRMS):
                var rms: Float = 0
                vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
                let smoothed = 0.9 * runningEnvelope + 0.1 * max(rms, 1e-4)
                runningEnvelope = smoothed
                let gain = min(8.0, max(0.1, targetRMS / smoothed))
                vDSP.multiply(gain, samples, result: &scratch)
                samples = scratch

            case let .silencedetect(threshold, minDur, inSilence, silenceStart):
                var curSilence = inSilence
                var curStart = silenceStart
                let frames = samples.count / channels
                for f in 0..<frames {
                    var peak: Float = 0
                    let base = f * channels
                    for c in 0..<channels {
                        peak = max(peak, abs(samples[base + c]))
                    }
                    let t = Double(processedFrames + f) / sampleRate
                    if peak < threshold {
                        if !curSilence {
                            curSilence = true
                            curStart = t
                        }
                    } else if curSilence {
                        let dur = t - curStart
                        if dur >= minDur {
                            let msg = String(
                                format: "[silencedetect] silence_start: %.6f | silence_end: %.6f | silence_duration: %.6f\n",
                                curStart, t, dur
                            )
                            FileHandle.standardError.write(Data(msg.utf8))
                        }
                        curSilence = false
                    }
                }
                stages[idx] = .silencedetect(
                    thresholdLinear: threshold,
                    minDuration: minDur,
                    inSilence: curSilence,
                    silenceStart: curStart
                )

            case let .atempo(factor):
                samples = timeStretchOLAP(samples: samples, factor: factor)
                scratch = [Float](repeating: 0, count: samples.count)
            }
        }

        processedFrames += inputFrames
    }

    public func flushSilenceDetectIfNeeded() {
        let endTime = Double(processedFrames) / sampleRate
        for stage in stages {
            if case let .silencedetect(_, minDur, true, start) = stage {
                let dur = endTime - start
                if dur >= minDur {
                    let msg = String(
                        format: "[silencedetect] silence_start: %.6f | silence_end: %.6f | silence_duration: %.6f\n",
                        start, endTime, dur
                    )
                    FileHandle.standardError.write(Data(msg.utf8))
                }
            }
        }
    }

    // Overlap-Add (OLA) time stretching without pitch shift
    private func timeStretchOLAP(samples: [Float], factor: Double) -> [Float] {
        tempoRemainder.append(contentsOf: samples)
        let windowFrames = 1024
        let synthesisHop = windowFrames / 2
        let analysisHop = max(64, Int((Double(synthesisHop) * factor).rounded()))
        let totalFrames = tempoRemainder.count / channels
        guard totalFrames >= windowFrames else {
            return []
        }

        var hann = [Float](repeating: 0, count: windowFrames)
        vDSP_hann_window(&hann, vDSP_Length(windowFrames), Int32(vDSP_HANN_NORM))

        let numGrains = (totalFrames - windowFrames) / analysisHop + 1
        let outFrames = (numGrains - 1) * synthesisHop + windowFrames
        var output = [Float](repeating: 0, count: outFrames * channels)
        var norm = [Float](repeating: 0, count: outFrames)

        for g in 0..<numGrains {
            let inStart = g * analysisHop
            let outStart = g * synthesisHop
            for f in 0..<windowFrames {
                let w = hann[f]
                norm[outStart + f] += w
                let iBase = (inStart + f) * channels
                let oBase = (outStart + f) * channels
                for c in 0..<channels {
                    output[oBase + c] += tempoRemainder[iBase + c] * w
                }
            }
        }

        let emittedFrames = numGrains * synthesisHop
        for f in 0..<min(emittedFrames, outFrames) {
            let denom = max(norm[f], 1e-4)
            let oBase = f * channels
            for c in 0..<channels {
                output[oBase + c] /= denom
            }
        }

        let consumedFrames = numGrains * analysisHop
        let remainingSamples = tempoRemainder.count - consumedFrames * channels
        if remainingSamples > 0 {
            tempoRemainder = Array(tempoRemainder.suffix(remainingSamples))
        } else {
            tempoRemainder.removeAll(keepingCapacity: true)
        }
        return Array(output.prefix(emittedFrames * channels))
    }

    private enum BiquadKind {
        case highpass, lowpass, bandpass, peaking
    }

    private func makeBiquad(kind: BiquadKind, freq: Double, q: Double, gainDB: Double) -> vDSP.Biquad<Float>? {
        let omega = 2.0 * .pi * min(freq, sampleRate * 0.49) / sampleRate
        let sinW = sin(omega)
        let cosW = cos(omega)
        let alpha = sinW / (2.0 * q)

        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch kind {
        case .lowpass:
            b0 = (1.0 - cosW) / 2.0
            b1 = 1.0 - cosW
            b2 = (1.0 - cosW) / 2.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW
            a2 = 1.0 - alpha
        case .highpass:
            b0 = (1.0 + cosW) / 2.0
            b1 = -(1.0 + cosW)
            b2 = (1.0 + cosW) / 2.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW
            a2 = 1.0 - alpha
        case .bandpass:
            b0 = alpha
            b1 = 0.0
            b2 = -alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW
            a2 = 1.0 - alpha
        case .peaking:
            let A = pow(10.0, gainDB / 40.0)
            b0 = 1.0 + alpha * A
            b1 = -2.0 * cosW
            b2 = 1.0 - alpha * A
            a0 = 1.0 + alpha / A
            a1 = -2.0 * cosW
            a2 = 1.0 - alpha / A
        }

        let coeffs = [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
        return vDSP.Biquad(
            coefficients: coeffs,
            channelCount: vDSP_Length(channels),
            sectionCount: 1,
            ofType: Float.self
        )
    }
}
