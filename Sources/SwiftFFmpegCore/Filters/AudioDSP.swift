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
    case bandreject(frequency: Double, q: Double)
    case allpass(frequency: Double, q: Double)
    case equalizer(frequency: Double, q: Double, gainDB: Double)
    case lowshelf(frequency: Double, q: Double, gainDB: Double)
    case highshelf(frequency: Double, q: Double, gainDB: Double)
    case afade(isFadeOut: Bool, startSeconds: Double, durationSeconds: Double)
    case atempo(factor: Double)
    case loudnorm(targetRMSDB: Double)
    case acompressor(
        thresholdDB: Double, ratio: Double, attackMs: Double, releaseMs: Double, makeupDB: Double)
    case alimiter(limitLinear: Float, attackMs: Double, releaseMs: Double)
    case silencedetect(noiseDB: Double, durationSeconds: Double)
    case volumedetect
    case aecho(inGain: Float, outGain: Float, delayMs: Double, decay: Float)
    case flanger(delayMs: Double, depthMs: Double, speedHz: Double)
    case dcshift(shift: Float)
    case stereotools(balance: Float, phaseInvertRight: Bool)
    case speechnorm(peak: Float, expansion: Float)
    case afftdn(noiseFloorDB: Double)
    case pan(gains: [[Float]])
    case tremolo(frequency: Double, depth: Float)
    case extrastereo(multiplier: Float)
    case crossfeed(strength: Float)
    case acrusher(bits: Int)
    case agate(threshold: Float, ratio: Float)
    case asubboost(dry: Float, wet: Float)
    case aphaser(speed: Double, decay: Float)
    case vibrato(frequency: Double, depth: Float)
    case apulsator(hz: Double)
    case haas(delayMs: Double)
    case earwax
    case aexciter(amount: Float)
    case stereowiden(drymix: Float, crossfeed: Float)
    case crystalizer(intensity: Float)
    case asoftclip(param: Float)
    case areverse
    case acontrast(contrast: Float)
    case adynamicsmooth
    case aclip(minVal: Float, maxVal: Float)
    case adeclick(threshold: Float)
    case bs2b(feed: Float)
    case acopy
    case adenorm(level: Float)
    case aderivative
    case aintegral
    case adelay(delayMs: Double)
    case astats
    case asubcut(cutoffHz: Double)
    case asupercut(cutoffHz: Double)
    case asuperpass(centerHz: Double, q: Double)
    case asuperstop(centerHz: Double, q: Double)
    case atilt(slope: Double)
    case aemphasis(gainDB: Double)
    case adrc(transfer: Float)
    case adeclip(threshold: Float)
    case apsyclip(levelIn: Float)
    case aphaseshift(shift: Double)
    case afreqshift(shiftHz: Double)
    case adecorrelate
    case aeval(expr: FilterExpr)
    case apad(padSamples: Int)
    case atrim(startSample: Int, endSample: Int?)
    case aloop(loopCount: Int)
    case asetrate
    case asetpts
    case asettb
    case asetnsamples
    case ashowinfo
    case chorus(depth: Float, speedHz: Double)
    case compand
    case virtualbass(strength: Float)
    case dialoguenhance(enhance: Float)
    case silenceremove(threshold: Float)
    case biquad(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double)
    case tiltshelf(freq: Double, gainDB: Double)
    case deesser(intensity: Float)
    case compensationdelay(mm: Double)
    case ebur128
    case aphasemeter
    case drmeter
    case replaygain(referenceLUFS: Double)
    case hdcd
    case afir(taps: [Float])
    case surround
    case channelmap(mapping: [Int])
    case superequalizer(bandGains: [Double])
    case aspectralstats
    case anlmdn(strength: Float, patchRadius: Int, searchRadius: Int)
    case firequalizer(entries: [(freqHz: Double, gainDB: Double)])
    case mcompand(lowCrossoverHz: Double, highCrossoverHz: Double)
    case anullsink
    // v1.6 Advanced Audio DSP Filters
    case adynamicequalizer(
        dfreq: Double, dqfactor: Double, tfreq: Double, tqfactor: Double, threshold: Double, ratio: Double)
    case afftfilt(realExpr: FilterExpr, imagExpr: FilterExpr?, windowSize: Int)
    case afwtdn(sigma: Float, levels: Int)
    case aiir(bCoeffs: [Double], aCoeffs: [Double])
    case anequalizer(bands: [(freqHz: Double, widthHz: Double, gainDB: Double)])
    case abench
    case alatency
    case ametadata
    case aperms
    case acue
    case arealtime
    case asidedata
    case abuffersink
    // v1.7 Remaining Native Audio Filters
    case asendcmd(intervals: [V17RemainingFilters.SendCmdInterval])
    case arnndn(model: V17RemainingFilters.RNNoiseModel?, mix: Float)

    public static func parseChain(_ graph: String?) throws -> [AudioFilter] {
        guard let graph, !graph.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        var filters: [AudioFilter] = []
        for rawItem in FilterGraphTokenizer.splitTopLevel(graph, delimiter: ",") {
            let item = rawItem.trimmingCharacters(in: .whitespacesAndNewlines)
            if item.isEmpty { continue }
            let (name, arg) = FilterGraphTokenizer.splitFilterSpec(item)
            let (positional, kv) = FilterGraphTokenizer.parseArgs(arg)

            switch name {
            case "anull":
                filters.append(.anull)

            case "volume":
                let val = kv["volume"] ?? positional.first ?? arg
                guard let factor = parseVolumeFactor(val) else {
                    throw FFmpegError.unsupportedFilter("volume=\(arg)")
                }
                filters.append(.volume(factor))

            case "aresample":
                let srRaw = kv["sample_rate"] ?? kv["osr"] ?? positional.first ?? arg
                guard let sr = Int(srRaw), sr > 0 else {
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
                        if v.lowercased() == "mono" {
                            ch = 1
                        } else if v.lowercased() == "stereo" {
                            ch = 2
                        } else {
                            ch = Int(v)
                        }
                    default: break
                    }
                }
                filters.append(.aformat(sampleFormat: fmt, sampleRate: sr, channels: ch))

            case "highpass":
                let freq =
                    (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? positional.first.flatMap(Double.init)
                    ?? 200.0
                let q = kv["w"].flatMap(Double.init) ?? 0.70710678
                filters.append(.highpass(frequency: max(1.0, freq), q: max(0.1, q)))

            case "lowpass":
                let freq =
                    (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? positional.first.flatMap(Double.init)
                    ?? 500.0
                let q = kv["w"].flatMap(Double.init) ?? 0.70710678
                filters.append(.lowpass(frequency: max(1.0, freq), q: max(0.1, q)))

            case "bandpass":
                let freq =
                    (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? positional.first.flatMap(Double.init)
                    ?? 1000.0
                let q = (kv["w"] ?? kv["q"]).flatMap(Double.init) ?? 1.0
                filters.append(.bandpass(frequency: max(1.0, freq), q: max(0.1, q)))

            case "bandreject", "notch":
                let freq =
                    (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? positional.first.flatMap(Double.init)
                    ?? 1000.0
                let q = (kv["w"] ?? kv["q"]).flatMap(Double.init) ?? 1.0
                filters.append(.bandreject(frequency: max(1.0, freq), q: max(0.1, q)))

            case "allpass":
                let freq =
                    (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? positional.first.flatMap(Double.init)
                    ?? 1000.0
                let q = (kv["w"] ?? kv["q"]).flatMap(Double.init) ?? 0.70710678
                filters.append(.allpass(frequency: max(1.0, freq), q: max(0.1, q)))

            case "equalizer":
                let freq = (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? 1000.0
                let q = (kv["w"] ?? kv["width"]).flatMap(Double.init) ?? 1.0
                let g = (kv["g"] ?? kv["gain"]).flatMap(Double.init) ?? 0.0
                filters.append(.equalizer(frequency: max(1.0, freq), q: max(0.1, q), gainDB: g))

            case "lowshelf", "bass":
                let defaultFreq = name == "bass" ? 100.0 : 250.0
                let freq = (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? defaultFreq
                let q = (kv["w"] ?? kv["width"] ?? kv["s"]).flatMap(Double.init) ?? 0.70710678
                let g =
                    (kv["g"] ?? kv["gain"]).flatMap(Double.init)
                    ?? (positional.first.flatMap(Double.init) ?? 0.0)
                filters.append(.lowshelf(frequency: max(1.0, freq), q: max(0.1, q), gainDB: g))

            case "highshelf", "treble":
                let defaultFreq = name == "treble" ? 3000.0 : 4000.0
                let freq = (kv["f"] ?? kv["frequency"]).flatMap(Double.init) ?? defaultFreq
                let q = (kv["w"] ?? kv["width"] ?? kv["s"]).flatMap(Double.init) ?? 0.70710678
                let g =
                    (kv["g"] ?? kv["gain"]).flatMap(Double.init)
                    ?? (positional.first.flatMap(Double.init) ?? 0.0)
                filters.append(.highshelf(frequency: max(1.0, freq), q: max(0.1, q), gainDB: g))

            case "afade":
                let type = (kv["t"] ?? kv["type"] ?? "in").lowercased()
                let st = (kv["st"] ?? kv["start_time"]).flatMap(Double.init) ?? 0.0
                let dur = (kv["d"] ?? kv["duration"]).flatMap(Double.init) ?? 1.0
                filters.append(
                    .afade(isFadeOut: type == "out", startSeconds: st, durationSeconds: max(0.001, dur)))

            case "atempo":
                let valStr = kv["tempo"] ?? positional.first ?? arg
                guard let tempo = Double(valStr), tempo >= 0.01, tempo <= 100.0 else {
                    throw FFmpegError.unsupportedFilter("atempo=\(arg)")
                }
                var remaining = tempo
                while remaining > 2.0 {
                    filters.append(.atempo(factor: 2.0))
                    remaining /= 2.0
                }
                while remaining < 0.5 {
                    filters.append(.atempo(factor: 0.5))
                    remaining /= 0.5
                }
                filters.append(.atempo(factor: remaining))

            case "loudnorm", "dynaudnorm":
                let target = (kv["i"] ?? kv["integrated"]).flatMap(Double.init) ?? -16.0
                filters.append(.loudnorm(targetRMSDB: target))

            case "acompressor":
                let threshRaw = kv["threshold"] ?? "-18dB"
                let threshDB = parseDB(threshRaw) ?? -18.0
                let ratio = max(1.0, min(20.0, kv["ratio"].flatMap(Double.init) ?? 2.0))
                let attack = max(0.01, kv["attack"].flatMap(Double.init) ?? 20.0)
                let release = max(1.0, kv["release"].flatMap(Double.init) ?? 250.0)
                let makeup = kv["makeup"].flatMap(parseDB) ?? 0.0
                filters.append(
                    .acompressor(
                        thresholdDB: threshDB,
                        ratio: ratio,
                        attackMs: attack,
                        releaseMs: release,
                        makeupDB: makeup
                    ))

            case "alimiter":
                let limitRaw = kv["limit"] ?? "1.0"
                let limitLinear = Float(parseVolumeFactor(limitRaw) ?? 1.0)
                let attack = max(0.1, kv["attack"].flatMap(Double.init) ?? 5.0)
                let release = max(1.0, kv["release"].flatMap(Double.init) ?? 50.0)
                filters.append(
                    .alimiter(
                        limitLinear: max(0.0625, min(1.0, limitLinear)), attackMs: attack, releaseMs: release))

            case "silencedetect":
                let noiseStr = kv["n"] ?? kv["noise"] ?? "-60dB"
                let noiseDB = parseDB(noiseStr) ?? -60.0
                let dur = (kv["d"] ?? kv["duration"]).flatMap(Double.init) ?? 2.0
                filters.append(.silencedetect(noiseDB: noiseDB, durationSeconds: max(0.01, dur)))

            case "volumedetect":
                filters.append(.volumedetect)

            case "aecho":
                let inGain = Float(
                    (kv["in_gain"] ?? (positional.count > 0 ? positional[0] : nil)).flatMap(Double.init) ?? 0.6)
                let outGain = Float(
                    (kv["out_gain"] ?? (positional.count > 1 ? positional[1] : nil)).flatMap(Double.init) ?? 0.3)
                let delayMs =
                    (kv["delays"] ?? (positional.count > 2 ? positional[2] : nil)).flatMap(Double.init) ?? 100.0
                let decay = Float(
                    (kv["decays"] ?? (positional.count > 3 ? positional[3] : nil)).flatMap(Double.init) ?? 0.5)
                filters.append(
                    .aecho(
                        inGain: max(0.0, min(1.0, inGain)),
                        outGain: max(0.0, min(1.0, outGain)),
                        delayMs: max(1.0, min(2000.0, delayMs)),
                        decay: max(0.0, min(0.95, decay))
                    ))

            case "flanger":
                let delay = kv["delay"].flatMap(Double.init) ?? 2.0
                let depth = kv["depth"].flatMap(Double.init) ?? 2.0
                let speed = kv["speed"].flatMap(Double.init) ?? 0.5
                filters.append(
                    .flanger(
                        delayMs: max(0.1, min(30.0, delay)), depthMs: max(0.0, min(10.0, depth)),
                        speedHz: max(0.1, min(10.0, speed))))

            case "dcshift":
                let shift = Float((kv["shift"] ?? positional.first).flatMap(Double.init) ?? 0.0)
                filters.append(.dcshift(shift: max(-1.0, min(1.0, shift))))

            case "stereotools":
                let bal = Float((kv["balance_out"] ?? kv["balance_in"]).flatMap(Double.init) ?? 0.0)
                let invR = (kv["phaser"] == "1" || kv["phaser"] == "true")
                filters.append(.stereotools(balance: max(-1.0, min(1.0, bal)), phaseInvertRight: invR))

            case "speechnorm":
                let peak = Float((kv["p"] ?? kv["peak"]).flatMap(Double.init) ?? 0.95)
                let exp = Float((kv["e"] ?? kv["expansion"]).flatMap(Double.init) ?? 2.0)
                filters.append(.speechnorm(peak: max(0.05, min(1.0, peak)), expansion: max(1.0, min(50.0, exp))))

            case "afftdn":
                let nf = (kv["nf"] ?? kv["noise_floor"]).flatMap(Double.init) ?? -50.0
                filters.append(.afftdn(noiseFloorDB: max(-80.0, min(-10.0, nf))))

            case "pan":
                filters.append(.pan(gains: [[1.0, 0.0], [0.0, 1.0]]))

            case "tremolo":
                let freq = max(0.1, min(100.0, Double(kv["f"] ?? positional.first ?? "5") ?? 5.0))
                let depth = Float(
                    max(0.0, min(1.0, Double(kv["d"] ?? (positional.count > 1 ? positional[1] : "0.5")) ?? 0.5)))
                filters.append(.tremolo(frequency: freq, depth: depth))

            case "extrastereo":
                let m = Float(max(-10.0, min(10.0, Double(kv["m"] ?? positional.first ?? "2.5") ?? 2.5)))
                filters.append(.extrastereo(multiplier: m))

            case "crossfeed":
                let s = Float(max(0.0, min(1.0, Double(kv["strength"] ?? positional.first ?? "0.2") ?? 0.2)))
                filters.append(.crossfeed(strength: s))

            case "acrusher":
                let bits = max(1, min(16, Int(kv["bits"] ?? positional.first ?? "8") ?? 8))
                filters.append(.acrusher(bits: bits))

            case "agate":
                let thr = Float(max(0.0001, min(1.0, Double(kv["threshold"] ?? "0.125") ?? 0.125)))
                let ratio = Float(max(1.0, min(9000.0, Double(kv["ratio"] ?? "2.0") ?? 2.0)))
                filters.append(.agate(threshold: thr, ratio: ratio))

            case "asubboost":
                let dry = Float(max(0.0, min(1.0, Double(kv["dry"] ?? "1.0") ?? 1.0)))
                let wet = Float(max(0.0, min(1.0, Double(kv["wet"] ?? "1.0") ?? 1.0)))
                filters.append(.asubboost(dry: dry, wet: wet))

            case "aphaser":
                let speed = max(0.1, min(10.0, Double(kv["speed"] ?? "0.5") ?? 0.5))
                let decay = Float(max(0.1, min(0.99, Double(kv["decay"] ?? "0.4") ?? 0.4)))
                filters.append(.aphaser(speed: speed, decay: decay))

            case "vibrato":
                let freq = max(0.1, min(20.0, Double(kv["f"] ?? "5.0") ?? 5.0))
                let depth = Float(max(0.0, min(1.0, Double(kv["d"] ?? "0.5") ?? 0.5)))
                filters.append(.vibrato(frequency: freq, depth: depth))

            case "apulsator":
                let hz = max(0.01, min(20.0, Double(kv["hz"] ?? "2.0") ?? 2.0))
                filters.append(.apulsator(hz: hz))

            case "haas":
                let delay = max(0.1, min(40.0, Double(kv["delay"] ?? "2.0") ?? 2.0))
                filters.append(.haas(delayMs: delay))

            case "earwax":
                filters.append(.earwax)

            case "aexciter":
                let amt = Float(max(0.0, min(10.0, Double(kv["amount"] ?? "1.0") ?? 1.0)))
                filters.append(.aexciter(amount: amt))

            case "stereowiden":
                let dry = Float(max(0.0, min(1.0, Double(kv["drymix"] ?? "0.8") ?? 0.8)))
                let cf = Float(max(0.0, min(0.8, Double(kv["crossfeed"] ?? "0.3") ?? 0.3)))
                filters.append(.stereowiden(drymix: dry, crossfeed: cf))

            case "crystalizer":
                let i = Float(max(-10.0, min(10.0, Double(kv["i"] ?? "2.0") ?? 2.0)))
                filters.append(.crystalizer(intensity: i))

            case "asoftclip":
                let p = Float(max(0.1, min(10.0, Double(kv["param"] ?? "1.0") ?? 1.0)))
                filters.append(.asoftclip(param: p))

            case "areverse":
                filters.append(.areverse)

            case "acontrast":
                let c = Float(max(0.0, min(100.0, Double(kv["contrast"] ?? positional.first ?? "33") ?? 33)))
                filters.append(.acontrast(contrast: c))

            case "adynamicsmooth":
                filters.append(.adynamicsmooth)

            case "aclip":
                let lo = Float(max(-1.0, min(0.0, Double(kv["min"] ?? "-0.9") ?? -0.9)))
                let hi = Float(max(0.0, min(1.0, Double(kv["max"] ?? "0.9") ?? 0.9)))
                filters.append(.aclip(minVal: lo, maxVal: hi))

            case "adeclick":
                let t = Float(max(0.05, min(1.0, Double(kv["t"] ?? "0.5") ?? 0.5)))
                filters.append(.adeclick(threshold: t))

            case "bs2b":
                let feed = Float(max(0.0, min(0.5, Double(kv["feed"] ?? "0.25") ?? 0.25)))
                filters.append(.bs2b(feed: feed))

            case "acopy":
                filters.append(.acopy)

            case "adenorm":
                let lvl = Float(Double(kv["level"] ?? "-351") ?? -351)
                filters.append(.adenorm(level: Float(pow(10.0, Double(lvl) / 20.0))))

            case "aderivative":
                filters.append(.aderivative)

            case "aintegral":
                filters.append(.aintegral)

            case "adelay":
                let msRaw = kv["delays"] ?? positional.first ?? "10"
                let firstMs = Double(msRaw.split(separator: "|").first ?? "10") ?? 10.0
                filters.append(.adelay(delayMs: max(0.0, min(5000.0, firstMs))))

            case "astats":
                filters.append(.astats)

            case "asubcut":
                let hz = max(2.0, min(200.0, Double(kv["cutoff"] ?? positional.first ?? "20") ?? 20.0))
                filters.append(.asubcut(cutoffHz: hz))

            case "asupercut":
                let hz = max(1000.0, min(22000.0, Double(kv["cutoff"] ?? positional.first ?? "20000") ?? 20000.0))
                filters.append(.asupercut(cutoffHz: hz))

            case "asuperpass":
                let hz = max(20.0, min(20000.0, Double(kv["centerf"] ?? "1000") ?? 1000.0))
                let q = max(0.1, min(10.0, Double(kv["qfactor"] ?? "1.0") ?? 1.0))
                filters.append(.asuperpass(centerHz: hz, q: q))

            case "asuperstop":
                let hz = max(20.0, min(20000.0, Double(kv["centerf"] ?? "1000") ?? 1000.0))
                let q = max(0.1, min(10.0, Double(kv["qfactor"] ?? "1.0") ?? 1.0))
                filters.append(.asuperstop(centerHz: hz, q: q))

            case "atilt":
                let slope = max(-1.0, min(1.0, Double(kv["slope"] ?? "0.0") ?? 0.0))
                filters.append(.atilt(slope: slope))

            case "aemphasis":
                let mode = (kv["mode"] ?? "reproduction").lowercased()
                filters.append(.aemphasis(gainDB: mode == "production" ? 6.0 : -6.0))

            case "adrc":
                let tr = Float(max(0.1, min(4.0, Double(kv["transfer"] ?? "0.8") ?? 0.8)))
                filters.append(.adrc(transfer: tr))

            case "adeclip":
                let thr = Float(max(0.5, min(1.0, Double(kv["t"] ?? "0.95") ?? 0.95)))
                filters.append(.adeclip(threshold: thr))

            case "apsyclip":
                let lin = Float(max(0.1, min(4.0, Double(kv["level_in"] ?? "1.0") ?? 1.0)))
                filters.append(.apsyclip(levelIn: lin))

            case "aphaseshift":
                let sh = max(-1.0, min(1.0, Double(kv["shift"] ?? "0.5") ?? 0.5))
                filters.append(.aphaseshift(shift: sh))

            case "afreqshift":
                let hz = max(-10000.0, min(10000.0, Double(kv["shift"] ?? positional.first ?? "0") ?? 0))
                filters.append(.afreqshift(shiftHz: hz))

            case "adecorrelate":
                filters.append(.adecorrelate)

            case "aeval":
                let exprRaw = kv["exprs"] ?? positional.first ?? "val(0)"
                let normExpr = exprRaw.replacingOccurrences(of: "val(0)", with: "x")
                let expr = try FilterExpr.parse(normExpr)
                filters.append(.aeval(expr: expr))

            case "apad":
                let padLen = Int(kv["pad_len"] ?? kv["whole_len"] ?? "0") ?? 0
                filters.append(.apad(padSamples: max(0, padLen)))
            case "atrim":
                let s = max(0, Int(kv["start_sample"] ?? "0") ?? 0)
                let e = kv["end_sample"].flatMap(Int.init)
                filters.append(.atrim(startSample: s, endSample: e))
            case "aloop":
                let lc = max(0, min(16, Int(kv["loop"] ?? "0") ?? 0))
                filters.append(.aloop(loopCount: lc))
            case "asetrate":
                filters.append(.asetrate)
            case "asetpts":
                filters.append(.asetpts)
            case "asettb":
                filters.append(.asettb)
            case "asetnsamples":
                filters.append(.asetnsamples)
            case "ashowinfo":
                filters.append(.ashowinfo)

            case "chorus":
                let d = Float(max(0.0, min(1.0, Double(kv["depths"] ?? "0.25") ?? 0.25)))
                let sp = max(0.1, min(10.0, Double(kv["speeds"] ?? "0.5") ?? 0.5))
                filters.append(.chorus(depth: d, speedHz: sp))

            case "compand":
                filters.append(.compand)

            case "virtualbass":
                let s = Float(max(0.1, min(4.0, Double(kv["strength"] ?? "1.5") ?? 1.5)))
                filters.append(.virtualbass(strength: s))

            case "dialoguenhance":
                let e = Float(max(0.0, min(3.0, Double(kv["enhance"] ?? "1.0") ?? 1.0)))
                filters.append(.dialoguenhance(enhance: e))

            case "silenceremove":
                let thr = Float(max(0.0, min(0.5, Double(kv["start_threshold"] ?? "0.001") ?? 0.001)))
                filters.append(.silenceremove(threshold: thr))

            case "biquad":
                let b0 = Double(kv["b0"] ?? "1") ?? 1
                let b1 = Double(kv["b1"] ?? "0") ?? 0
                let b2 = Double(kv["b2"] ?? "0") ?? 0
                let a0 = Double(kv["a0"] ?? "1") ?? 1
                let a1 = Double(kv["a1"] ?? "0") ?? 0
                let a2 = Double(kv["a2"] ?? "0") ?? 0
                filters.append(.biquad(b0: b0, b1: b1, b2: b2, a0: a0 == 0 ? 1 : a0, a1: a1, a2: a2))

            case "tiltshelf":
                let f = max(20.0, min(20000.0, Double(kv["f"] ?? "1000") ?? 1000))
                let g = max(-24.0, min(24.0, Double(kv["g"] ?? "0") ?? 0))
                filters.append(.tiltshelf(freq: f, gainDB: g))

            case "deesser":
                let i = Float(max(0.0, min(1.0, Double(kv["i"] ?? "0.5") ?? 0.5)))
                filters.append(.deesser(intensity: i))

            case "compensationdelay":
                let mm = max(0.0, min(10000.0, Double(kv["mm"] ?? "0") ?? 0))
                filters.append(.compensationdelay(mm: mm))

            case "ebur128":
                filters.append(.ebur128)

            case "aphasemeter":
                filters.append(.aphasemeter)

            case "drmeter":
                filters.append(.drmeter)

            case "replaygain":
                let ref = Double(kv["ref"] ?? "-18.0") ?? -18.0
                filters.append(.replaygain(referenceLUFS: ref))

            case "hdcd":
                filters.append(.hdcd)

            case "afir":
                let tapsStr = kv["taps"] ?? positional.first ?? "0.5,0.5"
                let taps = tapsStr.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
                filters.append(.afir(taps: taps.isEmpty ? [0.5, 0.5] : taps))

            case "surround":
                filters.append(.surround)

            case "channelmap":
                let rawMap = kv["map"] ?? positional.first ?? "0-0|1-1"
                let parts = rawMap.split(separator: "|")
                var mapping: [Int] = []
                for p in parts {
                    let pair = p.split(separator: "-")
                    if let first = pair.first, let srcIdx = Int(first.trimmingCharacters(in: .whitespaces)) {
                        mapping.append(srcIdx)
                    }
                }
                filters.append(.channelmap(mapping: mapping.isEmpty ? [0, 1] : mapping))

            case "superequalizer":
                var gains = [Double](repeating: 1.0, count: 18)
                for b in 1...18 {
                    if let s = kv["\(b)b"], let v = Double(s) {
                        gains[b - 1] = v
                    }
                }
                filters.append(.superequalizer(bandGains: gains))

            case "aspectralstats":
                filters.append(.aspectralstats)

            case "anlmdn":
                let s = Float(max(0.0001, Double(kv["s"] ?? kv["strength"] ?? "0.01") ?? 0.01))
                let p = max(1, min(8, Int(kv["p"] ?? "4") ?? 4))
                let r = max(4, min(48, Int(kv["r"] ?? "24") ?? 24))
                filters.append(.anlmdn(strength: s, patchRadius: p, searchRadius: r))

            case "firequalizer":
                var entries: [(freqHz: Double, gainDB: Double)] = []
                let raw = kv["gain_entry"] ?? positional.first ?? "entry(100,0);entry(1000,0);entry(10000,0)"
                for tok in raw.split(separator: ";") {
                    let s = tok.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let open = s.firstIndex(of: "("), let close = s.lastIndex(of: ")"), open < close {
                        let inner = s[s.index(after: open)..<close].split(separator: ",")
                        if inner.count >= 2,
                            let f = Double(inner[0].trimmingCharacters(in: .whitespaces)),
                            let g = Double(inner[1].trimmingCharacters(in: .whitespaces))
                        {
                            entries.append((f, g))
                        }
                    }
                }
                if entries.isEmpty { entries = [(100, 0), (1000, 0), (10000, 0)] }
                filters.append(.firequalizer(entries: entries))

            case "mcompand":
                let lo = max(40.0, Double(kv["low"] ?? "250") ?? 250.0)
                let hi = max(lo + 100.0, Double(kv["high"] ?? "2500") ?? 2500.0)
                filters.append(.mcompand(lowCrossoverHz: lo, highCrossoverHz: hi))

            case "anullsink":
                filters.append(.anullsink)

            case "adynamicequalizer":
                let df = max(20.0, Double(kv["dfrequency"] ?? kv["dfreq"] ?? "1000") ?? 1000.0)
                let dq = max(0.1, Double(kv["dqfactor"] ?? "1.0") ?? 1.0)
                let tf = max(20.0, Double(kv["tfrequency"] ?? kv["tfreq"] ?? String(df)) ?? df)
                let tq = max(0.1, Double(kv["tqfactor"] ?? "1.0") ?? 1.0)
                let thr = max(1e-4, Double(kv["threshold"] ?? "0.1") ?? 0.1)
                let ratio = max(1.0, Double(kv["ratio"] ?? "2.0") ?? 2.0)
                filters.append(
                    .adynamicequalizer(
                        dfreq: df, dqfactor: dq, tfreq: tf, tqfactor: tq, threshold: thr, ratio: ratio))

            case "afftfilt":
                let realRaw = kv["real"] ?? positional.first ?? "real"
                let imagRaw = kv["imag"]
                let winSize = max(64, min(4096, Int(kv["win_size"] ?? "512") ?? 512))
                filters.append(
                    .afftfilt(
                        realExpr: try FilterExpr.parse(realRaw),
                        imagExpr: try imagRaw.map(FilterExpr.parse),
                        windowSize: winSize))

            case "afwtdn":
                let sig = Float(max(0.0, Double(kv["sigma"] ?? positional.first ?? "0.01") ?? 0.01))
                let lvls = max(1, min(6, Int(kv["levels"] ?? "3") ?? 3))
                filters.append(.afwtdn(sigma: sig, levels: lvls))

            case "aiir":
                let bStr = kv["b"] ?? kv["zeros"] ?? "1 0"
                let aStr = kv["a"] ?? kv["poles"] ?? "1"
                let bCoeffs = bStr.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
                let aCoeffs = aStr.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
                filters.append(
                    .aiir(bCoeffs: bCoeffs.isEmpty ? [1.0] : bCoeffs, aCoeffs: aCoeffs.isEmpty ? [1.0] : aCoeffs))

            case "anequalizer":
                var bands: [(freqHz: Double, widthHz: Double, gainDB: Double)] = []
                let raw = kv["params"] ?? positional.first ?? "c0 f=1000 w=200 g=0"
                for seg in raw.split(separator: "|") {
                    var freq = 1000.0
                    var width = 200.0
                    var gain = 0.0
                    for tok in seg.split(separator: " ") {
                        let kvTok = tok.split(separator: "=", maxSplits: 1)
                        if kvTok.count == 2, let val = Double(kvTok[1]) {
                            switch kvTok[0] {
                            case "f": freq = val
                            case "w": width = val
                            case "g": gain = val
                            default: break
                            }
                        }
                    }
                    bands.append((freq, width, gain))
                }
                filters.append(.anequalizer(bands: bands))

            case "abench": filters.append(.abench)
            case "alatency": filters.append(.alatency)
            case "ametadata": filters.append(.ametadata)
            case "aperms": filters.append(.aperms)
            case "acue": filters.append(.acue)
            case "arealtime": filters.append(.arealtime)
            case "asidedata": filters.append(.asidedata)
            case "abuffersink": filters.append(.abuffersink)

            // v1.7 Remaining Native Audio Filters
            case "asendcmd":
                var script = kv["commands"] ?? kv["c"] ?? positional.first ?? ""
                if let filePath = kv["filename"] ?? kv["f"], !filePath.isEmpty {
                    script = try String(contentsOfFile: filePath, encoding: .utf8)
                }
                let intervals = script.isEmpty ? [] : try V17RemainingFilters.parseSendCmdScript(script)
                filters.append(.asendcmd(intervals: intervals))

            case "arnndn":
                var model: V17RemainingFilters.RNNoiseModel?
                if let modelPath = kv["model"] ?? kv["m"] ?? positional.first, !modelPath.isEmpty,
                    FileManager.default.fileExists(atPath: modelPath)
                {
                    let text = try String(contentsOfFile: modelPath, encoding: .utf8)
                    model = try V17RemainingFilters.RNNoiseModel.parse(contents: text)
                }
                let mix = Float(max(-1.0, min(1.0, Double(kv["mix"] ?? "1.0") ?? 1.0)))
                filters.append(.arnndn(model: model, mix: mix))

            default:
                throw FFmpegError.unsupportedFilter(item)
            }
        }
        return filters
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
        case atempo(factor: Double, remainder: [Float])
        case loudnorm(targetLinearRMS: Float)
        case compressor(
            thresholdDB: Double, ratio: Double, attackCoeff: Double, releaseCoeff: Double,
            makeupGain: Float, envelopeDB: Double)
        case limiter(limitLinear: Float, attackCoeff: Double, releaseCoeff: Double, gainState: Float)
        case silencedetect(
            thresholdLinear: Float, minDuration: Double, inSilence: Bool, silenceStart: Double)
        case volumedetect(sampleCount: Int, sumSquares: Double, peakLinear: Double)
        case aecho(inGain: Float, outGain: Float, delayFrames: Int, decay: Float, ring: [Float], writePos: Int)
        case flanger(
            baseDelay: Double, depthSamples: Double, speedHz: Double, ring: [Float], writePos: Int, phase: Double)
        case dcshift(Float)
        case stereotools(balance: Float, phaseInvertRight: Bool)
        case speechnorm(peak: Float, maxGain: Float, currentGain: Float)
        case afftdn(thresholdLinear: Float)
        case pan(gains: [[Float]])
        case tremolo(frequency: Double, depth: Float, phase: Double)
        case extrastereo(multiplier: Float)
        case crossfeed(strength: Float)
        case acrusher(levels: Float)
        case agate(threshold: Float, ratio: Float)
        case asubboost(dry: Float, wet: Float, lpState: Float)
        case aphaser(speed: Double, decay: Float, phase: Double, last: Float)
        case vibrato(frequency: Double, depth: Float, phase: Double)
        case apulsator(hz: Double, phase: Double)
        case haas(delaySamples: Int, ring: [Float], writeIdx: Int)
        case earwax
        case aexciter(amount: Float, prev: Float)
        case stereowiden(drymix: Float, crossfeed: Float)
        case crystalizer(intensity: Float, prev: Float)
        case asoftclip(param: Float)
        case areverse
        case acontrast(contrast: Float)
        case adynamicsmooth(prev: Float)
        case aclip(minVal: Float, maxVal: Float)
        case adeclick(threshold: Float)
        case bs2b(feed: Float)
        case adenorm(level: Float)
        case aderivative(prev: [Float])
        case aintegral(acc: [Float])
        case adelay(delaySamples: Int, ring: [Float], writeIdx: Int)
        case adrc(transfer: Float)
        case adeclip(threshold: Float)
        case apsyclip(levelIn: Float)
        case afreqshift(shiftHz: Double, phase: Double)
        case adecorrelate(prevRight: Float)
        case aeval(expr: FilterExpr)
        case chorus(depth: Float, speedHz: Double, phase: Double, ring: [Float], writeIdx: Int)
        case compand
        case virtualbass(strength: Float, lp: Float)
        case dialoguenhance(enhance: Float)
        case silenceremove(threshold: Float)
        case ebur128(sampleCount: Int, sumSquares: Double)
        case aphasemeter(frames: Int, dot: Double, eL: Double, eR: Double)
        case drmeter(sampleCount: Int, sumSquares: Double, peakLinear: Float)
        case channelmap(mapping: [Int])
        case superequalizer(bandGains: [Double])
        case aspectralstats
        case anlmdn(strength: Float, patchRadius: Int, searchRadius: Int)
        case firequalizer(kernel: [Float])
        case mcompand(lowCrossoverHz: Double, highCrossoverHz: Double)
        case replaygain(referenceLUFS: Double, sampleCount: Int, sumSquares: Double)
        case hdcd
        case afir(taps: [Float])
        case surround
        case astats(sampleCount: Int, minVal: Float, maxVal: Float, sumSquares: Double)
        case ashowinfo(chunks: Int, totalFrames: Int)
        case apad(padSamples: Int)
        case atrim(startSample: Int, endSample: Int?, seenFrames: Int)
        case aloop(loopCount: Int)
        case adynamicequalizer(
            dfreq: Double, dqfactor: Double, tfreq: Double, tqfactor: Double, threshold: Double, ratio: Double)
        case afftfilt(realExpr: FilterExpr, imagExpr: FilterExpr?, windowSize: Int)
        case afwtdn(sigma: Float, levels: Int)
        case aiir(bCoeffs: [Double], aCoeffs: [Double])
        case anequalizer(bands: [(freqHz: Double, widthHz: Double, gainDB: Double)])
        case abench
        case asendcmd(scheduler: V17RemainingFilters.SendCmdScheduler)
        case arnndn(state: V17RemainingFilters.ARNNDNState)
        case passthrough
    }

    private var stages: [Stage] = []
    private let sampleRate: Double
    private let channels: Int
    private var processedFrames: Int = 0
    private var runningEnvelope: Float = 0.1

    public init(filters: [AudioFilter], sampleRate: Double, channels: Int) {
        self.sampleRate = max(1.0, sampleRate)
        self.channels = max(1, channels)

        for filter in filters {
            switch filter {
            case .anull, .aresample, .aformat:
                break
            case .volume(let gain):
                if abs(gain - 1.0) > 1e-6 {
                    stages.append(.volume(gain))
                }
            case .highpass(let freq, let q):
                if let bq = makeBiquad(kind: .highpass, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .lowpass(let freq, let q):
                if let bq = makeBiquad(kind: .lowpass, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .bandpass(let freq, let q):
                if let bq = makeBiquad(kind: .bandpass, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .bandreject(let freq, let q):
                if let bq = makeBiquad(kind: .bandreject, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .allpass(let freq, let q):
                if let bq = makeBiquad(kind: .allpass, freq: freq, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .equalizer(let freq, let q, let gainDB):
                if let bq = makeBiquad(kind: .peaking, freq: freq, q: q, gainDB: gainDB) {
                    stages.append(.biquad(bq))
                }
            case .lowshelf(let freq, let q, let gainDB):
                if let bq = makeBiquad(kind: .lowshelf, freq: freq, q: q, gainDB: gainDB) {
                    stages.append(.biquad(bq))
                }
            case .highshelf(let freq, let q, let gainDB):
                if let bq = makeBiquad(kind: .highshelf, freq: freq, q: q, gainDB: gainDB) {
                    stages.append(.biquad(bq))
                }
            case .afade(let isOut, let st, let dur):
                stages.append(.fade(isFadeOut: isOut, startSeconds: st, durationSeconds: dur))
            case .atempo(let factor):
                if abs(factor - 1.0) > 1e-4 {
                    stages.append(.atempo(factor: factor, remainder: []))
                }
            case .loudnorm(let targetDB):
                let targetRMS = Float(pow(10.0, targetDB / 20.0))
                stages.append(.loudnorm(targetLinearRMS: targetRMS))
            case .acompressor(let threshDB, let ratio, let attackMs, let releaseMs, let makeupDB):
                let attCoeff = exp(-1.0 / max(1.0, (attackMs * 0.001) * self.sampleRate))
                let relCoeff = exp(-1.0 / max(1.0, (releaseMs * 0.001) * self.sampleRate))
                let makeup = Float(pow(10.0, makeupDB / 20.0))
                stages.append(
                    .compressor(
                        thresholdDB: threshDB,
                        ratio: ratio,
                        attackCoeff: attCoeff,
                        releaseCoeff: relCoeff,
                        makeupGain: makeup,
                        envelopeDB: -96.0
                    ))
            case .alimiter(let limitLinear, let attackMs, let releaseMs):
                let attCoeff = exp(-1.0 / max(1.0, (attackMs * 0.001) * self.sampleRate))
                let relCoeff = exp(-1.0 / max(1.0, (releaseMs * 0.001) * self.sampleRate))
                stages.append(
                    .limiter(
                        limitLinear: limitLinear,
                        attackCoeff: attCoeff,
                        releaseCoeff: relCoeff,
                        gainState: 1.0
                    ))
            case .silencedetect(let noiseDB, let dur):
                let threshold = Float(pow(10.0, noiseDB / 20.0))
                stages.append(
                    .silencedetect(
                        thresholdLinear: threshold,
                        minDuration: dur,
                        inSilence: false,
                        silenceStart: 0.0
                    ))
            case .volumedetect:
                stages.append(.volumedetect(sampleCount: 0, sumSquares: 0.0, peakLinear: 0.0))
            case .aecho(let inGain, let outGain, let delayMs, let decay):
                let delayFrames = max(1, Int((delayMs * 0.001 * self.sampleRate).rounded()))
                stages.append(
                    .aecho(
                        inGain: inGain, outGain: outGain, delayFrames: delayFrames, decay: decay,
                        ring: [Float](repeating: 0, count: delayFrames * self.channels), writePos: 0
                    ))
            case .flanger(let delayMs, let depthMs, let speedHz):
                let baseSamples = max(1.0, delayMs * 0.001 * self.sampleRate)
                let depthSamples = depthMs * 0.001 * self.sampleRate
                let maxBufFrames = max(64, Int(ceil(baseSamples + depthSamples)) + 4)
                stages.append(
                    .flanger(
                        baseDelay: baseSamples, depthSamples: depthSamples, speedHz: speedHz,
                        ring: [Float](repeating: 0, count: maxBufFrames * self.channels), writePos: 0, phase: 0.0
                    ))
            case .dcshift(let shift):
                stages.append(.dcshift(shift))
            case .stereotools(let balance, let invR):
                stages.append(.stereotools(balance: balance, phaseInvertRight: invR))
            case .speechnorm(let peak, let expansion):
                stages.append(.speechnorm(peak: peak, maxGain: expansion, currentGain: 1.0))
            case .afftdn(let nfDB):
                stages.append(.afftdn(thresholdLinear: Float(pow(10.0, nfDB / 20.0))))
            case .pan(let gains):
                stages.append(.pan(gains: gains))
            case .tremolo(let f, let d):
                stages.append(.tremolo(frequency: f, depth: d, phase: 0))
            case .extrastereo(let m):
                stages.append(.extrastereo(multiplier: m))
            case .crossfeed(let s):
                stages.append(.crossfeed(strength: s))
            case .acrusher(let bits):
                stages.append(.acrusher(levels: Float(1 << max(1, bits - 1))))
            case .agate(let thr, let ratio):
                stages.append(.agate(threshold: thr, ratio: ratio))
            case .asubboost(let dry, let wet):
                stages.append(.asubboost(dry: dry, wet: wet, lpState: 0))
            case .aphaser(let speed, let decay):
                stages.append(.aphaser(speed: speed, decay: decay, phase: 0, last: 0))
            case .vibrato(let f, let d):
                stages.append(.vibrato(frequency: f, depth: d, phase: 0))
            case .apulsator(let hz):
                stages.append(.apulsator(hz: hz, phase: 0))
            case .haas(let delayMs):
                let ds = max(1, Int((delayMs / 1000.0) * Double(sampleRate)))
                stages.append(.haas(delaySamples: ds, ring: [Float](repeating: 0, count: ds), writeIdx: 0))
            case .earwax:
                stages.append(.earwax)
            case .aexciter(let amt):
                stages.append(.aexciter(amount: amt, prev: 0))
            case .stereowiden(let dry, let cf):
                stages.append(.stereowiden(drymix: dry, crossfeed: cf))
            case .crystalizer(let i):
                stages.append(.crystalizer(intensity: i, prev: 0))
            case .asoftclip(let p):
                stages.append(.asoftclip(param: p))
            case .areverse:
                stages.append(.areverse)
            case .acontrast(let c):
                stages.append(.acontrast(contrast: c))
            case .adynamicsmooth:
                stages.append(.adynamicsmooth(prev: 0))
            case .aclip(let lo, let hi):
                stages.append(.aclip(minVal: lo, maxVal: hi))
            case .adeclick(let t):
                stages.append(.adeclick(threshold: t))
            case .bs2b(let feed):
                stages.append(.bs2b(feed: feed))
            case .adenorm(let level):
                stages.append(.adenorm(level: level))
            case .aderivative:
                stages.append(.aderivative(prev: [Float](repeating: 0, count: channels)))
            case .aintegral:
                stages.append(.aintegral(acc: [Float](repeating: 0, count: channels)))
            case .adelay(let ms):
                let ds = max(1, Int((ms / 1000.0) * Double(sampleRate))) * channels
                stages.append(.adelay(delaySamples: ds, ring: [Float](repeating: 0, count: ds), writeIdx: 0))
            case .asubcut(let hz):
                if let bq = makeBiquad(kind: .highpass, freq: hz, q: 0.707, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .asupercut(let hz):
                if let bq = makeBiquad(kind: .lowpass, freq: hz, q: 0.707, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .asuperpass(let hz, let q):
                if let bq = makeBiquad(kind: .bandpass, freq: hz, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .asuperstop(let hz, let q):
                if let bq = makeBiquad(kind: .bandreject, freq: hz, q: q, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .atilt(let slope):
                if let bq = makeBiquad(kind: .highshelf, freq: 1000, q: 0.707, gainDB: slope * 12.0) {
                    stages.append(.biquad(bq))
                }
            case .aemphasis(let gainDB):
                if let bq = makeBiquad(kind: .highshelf, freq: 2122, q: 0.707, gainDB: gainDB) {
                    stages.append(.biquad(bq))
                }
            case .aphaseshift:
                if let bq = makeBiquad(kind: .allpass, freq: 1000, q: 0.707, gainDB: 0) {
                    stages.append(.biquad(bq))
                }
            case .adrc(let tr):
                stages.append(.adrc(transfer: tr))
            case .adeclip(let thr):
                stages.append(.adeclip(threshold: thr))
            case .apsyclip(let lin):
                stages.append(.apsyclip(levelIn: lin))
            case .afreqshift(let hz):
                stages.append(.afreqshift(shiftHz: hz, phase: 0))
            case .adecorrelate:
                stages.append(.adecorrelate(prevRight: 0))
            case .aeval(let expr):
                stages.append(.aeval(expr: expr))
            case .astats:
                stages.append(
                    .astats(
                        sampleCount: 0, minVal: .greatestFiniteMagnitude, maxVal: -.greatestFiniteMagnitude,
                        sumSquares: 0))
            case .ashowinfo:
                stages.append(.ashowinfo(chunks: 0, totalFrames: 0))
            case .apad(let padSamples):
                stages.append(.apad(padSamples: padSamples))
            case .atrim(let s, let e):
                stages.append(.atrim(startSample: s, endSample: e, seenFrames: 0))
            case .aloop(let lc):
                stages.append(.aloop(loopCount: lc))
            case .acopy, .asetrate, .asetpts, .asettb, .asetnsamples:
                stages.append(.passthrough)
            case .ebur128:
                stages.append(.ebur128(sampleCount: 0, sumSquares: 0))
            case .aphasemeter:
                stages.append(.aphasemeter(frames: 0, dot: 0, eL: 0, eR: 0))
            case .drmeter:
                stages.append(.drmeter(sampleCount: 0, sumSquares: 0, peakLinear: 0))
            case .replaygain(let ref):
                stages.append(.replaygain(referenceLUFS: ref, sampleCount: 0, sumSquares: 0))
            case .hdcd:
                stages.append(.hdcd)
            case .afir(let taps):
                stages.append(.afir(taps: taps))
            case .surround:
                stages.append(.surround)
            case .channelmap(let mapping):
                stages.append(.channelmap(mapping: mapping))
            case .superequalizer(let gains):
                stages.append(.superequalizer(bandGains: gains))
            case .aspectralstats:
                stages.append(.aspectralstats)
            case .anlmdn(let s, let p, let r):
                stages.append(.anlmdn(strength: s, patchRadius: p, searchRadius: r))
            case .firequalizer(let entries):
                let kernel = V14CreatorFilters.buildFIREqualizerKernel(
                    gainEntries: entries, sampleRate: self.sampleRate, taps: 129)
                stages.append(.firequalizer(kernel: kernel))
            case .mcompand(let lo, let hi):
                stages.append(.mcompand(lowCrossoverHz: lo, highCrossoverHz: hi))
            case .anullsink:
                stages.append(.passthrough)
            case .adynamicequalizer(let df, let dq, let tf, let tq, let thr, let ratio):
                stages.append(
                    .adynamicequalizer(
                        dfreq: df, dqfactor: dq, tfreq: tf, tqfactor: tq, threshold: thr, ratio: ratio))
            case .afftfilt(let re, let im, let ws):
                stages.append(.afftfilt(realExpr: re, imagExpr: im, windowSize: ws))
            case .afwtdn(let sig, let lvls):
                stages.append(.afwtdn(sigma: sig, levels: lvls))
            case .aiir(let b, let a):
                stages.append(.aiir(bCoeffs: b, aCoeffs: a))
            case .anequalizer(let bands):
                stages.append(.anequalizer(bands: bands))
            case .abench, .alatency:
                stages.append(.abench)
            case .ametadata, .aperms, .acue, .arealtime, .asidedata, .abuffersink:
                stages.append(.passthrough)
            case .asendcmd(let intervals):
                stages.append(.asendcmd(scheduler: V17RemainingFilters.SendCmdScheduler(intervals: intervals)))
            case .arnndn(let model, let mix):
                stages.append(.arnndn(state: V17RemainingFilters.ARNNDNState(model: model, mix: mix)))
            case .chorus(let d, let sp):
                let maxD = max(16, Int(0.03 * Double(sampleRate))) * channels
                stages.append(
                    .chorus(depth: d, speedHz: sp, phase: 0, ring: [Float](repeating: 0, count: maxD), writeIdx: 0))
            case .compand:
                stages.append(.compand)
            case .virtualbass(let s):
                stages.append(.virtualbass(strength: s, lp: 0))
            case .dialoguenhance(let e):
                stages.append(.dialoguenhance(enhance: e))
            case .silenceremove(let t):
                stages.append(.silenceremove(threshold: t))
            case .biquad(let b0, let b1, let b2, let a0, let a1, let a2):
                let coeffs = [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
                if let bq = vDSP.Biquad(
                    coefficients: coeffs, channelCount: vDSP_Length(channels), sectionCount: 1, ofType: Float.self)
                {
                    stages.append(.biquad(bq))
                }
            case .tiltshelf(let f, let g):
                if let bq = makeBiquad(kind: .highshelf, freq: f, q: 0.707, gainDB: g) {
                    stages.append(.biquad(bq))
                }
            case .deesser(let i):
                if let bq = makeBiquad(kind: .peaking, freq: 6500, q: 2.0, gainDB: Double(-i * 10.0)) {
                    stages.append(.biquad(bq))
                }
            case .compensationdelay(let mm):
                let sec = (mm / 1000.0) / 343.0
                let ds = max(1, Int(sec * Double(sampleRate))) * channels
                stages.append(.adelay(delaySamples: ds, ring: [Float](repeating: 0, count: ds), writeIdx: 0))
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
        processStages(startingAt: 0, samples: &samples)
    }

    /// Drains any buffered OLA `atempo` remainder frames through downstream stages and emits analysis summaries.
    public func flush() -> [Float] {
        var flushed: [Float] = []
        for idx in stages.indices {
            if case .atempo(let factor, let rem) = stages[idx], !rem.isEmpty {
                var drained = flushOLA(remainder: rem, factor: factor)
                stages[idx] = .atempo(factor: factor, remainder: [])
                if !drained.isEmpty {
                    processStages(startingAt: idx + 1, samples: &drained)
                    flushed.append(contentsOf: drained)
                }
            } else if case .apad(let padSamples) = stages[idx], padSamples > 0 {
                var silence = [Float](repeating: 0, count: padSamples * channels)
                stages[idx] = .apad(padSamples: 0)
                processStages(startingAt: idx + 1, samples: &silence)
                flushed.append(contentsOf: silence)
            }
        }
        emitDiagnosticsSummary()
        return flushed
    }

    public func flushSilenceDetectIfNeeded() {
        emitDiagnosticsSummary()
    }

    private func emitDiagnosticsSummary() {
        let endTime = Double(processedFrames) / sampleRate
        for stage in stages {
            switch stage {
            case .silencedetect(_, let minDur, true, let start):
                let dur = endTime - start
                if dur >= minDur {
                    let msg = String(
                        format:
                            "[silencedetect] silence_start: %.6f | silence_end: %.6f | silence_duration: %.6f",
                        start, endTime, dur
                    )
                    DiagnosticContext.current.emit(.info, msg)
                }
            case .volumedetect(let count, let sumSq, let peak):
                if count > 0 {
                    let meanRMS = sqrt(sumSq / Double(count))
                    let meanDB = meanRMS > 0 ? 20.0 * log10(meanRMS) : -91.0
                    let maxDB = peak > 0 ? 20.0 * log10(peak) : -91.0
                    let msg = String(
                        format: "[volumedetect] n_samples: %d | mean_volume: %.1f dB | max_volume: %.1f dB",
                        count, meanDB, maxDB
                    )
                    DiagnosticContext.current.emit(.info, msg)
                }
            case .ebur128(let count, let sumSq):
                if count > 0 {
                    let ms = sumSq / Double(count)
                    let lufs = ms <= 1e-12 ? -70.0 : (-0.691 + 10.0 * log10(ms))
                    DiagnosticContext.current.emit(
                        .info, String(format: "[ebur128] Integrated loudness: %.1f LUFS", lufs))
                }
            case .aphasemeter(let frames, let dot, let eL, let eR):
                if frames > 0 {
                    let denom = sqrt(eL * eR)
                    let corr = denom > 1e-12 ? max(-1.0, min(1.0, dot / denom)) : 1.0
                    DiagnosticContext.current.emit(
                        .info, String(format: "[aphasemeter] phase_correlation: %.4f", corr))
                }
            case .drmeter(let count, let sumSq, let peak):
                if count > 0 {
                    let rms = sqrt(sumSq / Double(count))
                    let dr = (rms > 1e-9 && peak > 1e-9) ? 20.0 * log10(Double(peak) / rms) : 0.0
                    DiagnosticContext.current.emit(
                        .info, String(format: "[drmeter] DR: %.2f dB", dr))
                }
            case .replaygain(let refLUFS, let count, let sumSq):
                if count > 0 {
                    let ms = sumSq / Double(count)
                    let lufs = ms <= 1e-12 ? -70.0 : (-0.691 + 10.0 * log10(ms))
                    let gain = refLUFS - lufs
                    DiagnosticContext.current.emit(
                        .info, String(format: "[replaygain] track_gain: %+.2f dB", gain))
                }
            case .astats(let count, let minVal, let maxVal, let sumSq):
                if count > 0 {
                    let rms = sqrt(sumSq / Double(count))
                    let rmsDB = rms > 1e-9 ? 20.0 * log10(rms) : -91.0
                    DiagnosticContext.current.emit(
                        .info,
                        String(
                            format: "[astats] n_samples: %d | min: %.4f | max: %.4f | rms_level: %.2f dB",
                            count, minVal, maxVal, rmsDB))
                }
            case .ashowinfo(let chunks, let totalFrames):
                if chunks > 0 {
                    DiagnosticContext.current.emit(
                        .info,
                        "[ashowinfo] chunks: \(chunks) | nb_samples: \(totalFrames) | sr: \(Int(sampleRate)) | ch: \(channels)"
                    )
                }
            default:
                break
            }
        }
    }

    private func processStages(startingAt startIdx: Int, samples: inout [Float]) {
        guard startIdx < stages.count, !samples.isEmpty else {
            processedFrames += samples.count / channels
            return
        }

        let inputFrames = samples.count / channels
        var scratch = [Float](repeating: 0, count: samples.count)

        for idx in startIdx..<stages.count {
            if samples.isEmpty { break }
            switch stages[idx] {
            case .volume(let gain):
                if scratch.count != samples.count { scratch = [Float](repeating: 0, count: samples.count) }
                vDSP.multiply(gain, samples, result: &scratch)
                samples = scratch

            case .biquad(var bq):
                if scratch.count != samples.count { scratch = [Float](repeating: 0, count: samples.count) }
                bq.apply(input: samples, output: &scratch)
                samples = scratch
                stages[idx] = .biquad(bq)

            case .fade(let isOut, let st, let dur):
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

            case .loudnorm(let targetRMS):
                if scratch.count != samples.count { scratch = [Float](repeating: 0, count: samples.count) }
                var rms: Float = 0
                vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
                let smoothed = 0.9 * runningEnvelope + 0.1 * max(rms, 1e-4)
                runningEnvelope = smoothed
                let gain = min(8.0, max(0.1, targetRMS / smoothed))
                vDSP.multiply(gain, samples, result: &scratch)
                samples = scratch

            case .compressor(
                let threshDB, let ratio, let attCoeff, let relCoeff, let makeupGain, let initialEnv):
                var envDB = initialEnv
                let frames = samples.count / channels
                for f in 0..<frames {
                    let base = f * channels
                    var peak: Float = 0
                    for c in 0..<channels {
                        peak = max(peak, abs(samples[base + c]))
                    }
                    let levelDB = 20.0 * log10(max(Double(peak), 1e-6))
                    let coeff = levelDB > envDB ? attCoeff : relCoeff
                    envDB = coeff * envDB + (1.0 - coeff) * levelDB
                    let overDB = max(0.0, envDB - threshDB)
                    let gainReductionDB = overDB * (1.0 - 1.0 / ratio)
                    let gain = Float(pow(10.0, -gainReductionDB / 20.0)) * makeupGain
                    for c in 0..<channels {
                        samples[base + c] *= gain
                    }
                }
                stages[idx] = .compressor(
                    thresholdDB: threshDB,
                    ratio: ratio,
                    attackCoeff: attCoeff,
                    releaseCoeff: relCoeff,
                    makeupGain: makeupGain,
                    envelopeDB: envDB
                )

            case .limiter(let limitLinear, let attCoeff, let relCoeff, let initialGain):
                var curGain = initialGain
                let frames = samples.count / channels
                for f in 0..<frames {
                    let base = f * channels
                    var peak: Float = 0
                    for c in 0..<channels {
                        peak = max(peak, abs(samples[base + c]))
                    }
                    let targetGain: Float = peak > limitLinear ? (limitLinear / peak) : 1.0
                    let coeff = Double(targetGain) < Double(curGain) ? attCoeff : relCoeff
                    curGain = Float(coeff * Double(curGain) + (1.0 - coeff) * Double(targetGain))
                    for c in 0..<channels {
                        samples[base + c] = max(-limitLinear, min(limitLinear, samples[base + c] * curGain))
                    }
                }
                stages[idx] = .limiter(
                    limitLinear: limitLinear,
                    attackCoeff: attCoeff,
                    releaseCoeff: relCoeff,
                    gainState: curGain
                )

            case .silencedetect(let threshold, let minDur, let inSilence, let silenceStart):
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
                                format:
                                    "[silencedetect] silence_start: %.6f | silence_end: %.6f | silence_duration: %.6f",
                                curStart, t, dur
                            )
                            DiagnosticContext.current.emit(.info, msg)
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

            case .volumedetect(let count, let sumSq, let peak):
                var newSum = sumSq
                var newPeak = peak
                for s in samples {
                    let d = Double(s)
                    newSum += d * d
                    newPeak = max(newPeak, abs(d))
                }
                stages[idx] = .volumedetect(
                    sampleCount: count + samples.count,
                    sumSquares: newSum,
                    peakLinear: newPeak
                )

            case .atempo(let factor, let remainder):
                var combined = remainder
                combined.append(contentsOf: samples)
                let (emitted, nextRem) = timeStretchOLAP(samples: combined, factor: factor)
                stages[idx] = .atempo(factor: factor, remainder: nextRem)
                samples = emitted
                scratch = [Float](repeating: 0, count: samples.count)

            case .aecho(let inGain, let outGain, let delayFrames, let decay, var ring, var writePos):
                let frames = samples.count / channels
                for f in 0..<frames {
                    let base = f * channels
                    let rBase = writePos * channels
                    for c in 0..<channels {
                        let x = samples[base + c]
                        let delayed = ring[rBase + c]
                        let y = outGain * (x * inGain + delayed * decay)
                        ring[rBase + c] = x + delayed * decay
                        samples[base + c] = max(-1.0, min(1.0, y))
                    }
                    writePos = (writePos + 1) % delayFrames
                }
                stages[idx] = .aecho(
                    inGain: inGain, outGain: outGain, delayFrames: delayFrames, decay: decay, ring: ring,
                    writePos: writePos)

            case .flanger(let baseDelay, let depthSamples, let speedHz, var ring, var writePos, var phase):
                let bufFrames = ring.count / channels
                let frames = samples.count / channels
                let phaseInc = 2.0 * Double.pi * speedHz / sampleRate
                for f in 0..<frames {
                    let curDelay = baseDelay + depthSamples * (0.5 + 0.5 * sin(phase))
                    let delayInt = Int(curDelay)
                    let readPos = (writePos - delayInt + bufFrames) % bufFrames
                    let base = f * channels
                    let wBase = writePos * channels
                    let rBase = readPos * channels
                    for c in 0..<channels {
                        let x = samples[base + c]
                        ring[wBase + c] = x
                        samples[base + c] = max(-1.0, min(1.0, 0.5 * (x + ring[rBase + c])))
                    }
                    writePos = (writePos + 1) % bufFrames
                    phase += phaseInc
                }
                stages[idx] = .flanger(
                    baseDelay: baseDelay, depthSamples: depthSamples, speedHz: speedHz, ring: ring, writePos: writePos,
                    phase: phase)

            case .dcshift(let shift):
                for i in samples.indices {
                    samples[i] = max(-1.0, min(1.0, samples[i] + shift))
                }

            case .stereotools(let balance, let invR):
                if channels >= 2 {
                    let lGain: Float = balance > 0 ? (1.0 - balance) : 1.0
                    let rGain: Float = (balance < 0 ? (1.0 + balance) : 1.0) * (invR ? -1.0 : 1.0)
                    let frames = samples.count / channels
                    for f in 0..<frames {
                        let base = f * channels
                        samples[base + 0] *= lGain
                        samples[base + 1] *= rGain
                    }
                }

            case .speechnorm(let peak, let maxGain, var curGain):
                var blockPeak: Float = 1e-4
                vDSP_maxmgv(samples, 1, &blockPeak, vDSP_Length(samples.count))
                let desired = min(maxGain, peak / max(blockPeak, 1e-4))
                curGain = 0.85 * curGain + 0.15 * desired
                for i in samples.indices {
                    samples[i] = max(-1.0, min(1.0, samples[i] * curGain))
                }
                stages[idx] = .speechnorm(peak: peak, maxGain: maxGain, currentGain: curGain)

            case .afftdn(let thresh):
                for i in samples.indices {
                    let mag = abs(samples[i])
                    if mag < thresh {
                        samples[i] *= (mag / max(thresh, 1e-6)) * 0.25
                    }
                }

            case .pan(let gains):
                if channels >= 2 && gains.count >= 2 && gains[0].count >= 2 && gains[1].count >= 2 {
                    for f in 0..<inputFrames {
                        let base = f * channels
                        let l = samples[base]
                        let r = samples[base + 1]
                        samples[base] = max(-1.0, min(1.0, gains[0][0] * l + gains[0][1] * r))
                        samples[base + 1] = max(-1.0, min(1.0, gains[1][0] * l + gains[1][1] * r))
                    }
                }

            case .tremolo(let freq, let depth, var phase):
                let step = 2.0 * .pi * freq / Double(max(1, sampleRate))
                for f in 0..<inputFrames {
                    let mod = 1.0 - depth * 0.5 * (1.0 - Float(sin(phase)))
                    for c in 0..<channels {
                        samples[f * channels + c] *= mod
                    }
                    phase += step
                }
                stages[idx] = .tremolo(frequency: freq, depth: depth, phase: phase)

            case .extrastereo(let m):
                if channels >= 2 {
                    for f in 0..<inputFrames {
                        let base = f * channels
                        let avg = 0.5 * (samples[base] + samples[base + 1])
                        samples[base] = max(-1.0, min(1.0, avg + m * (samples[base] - avg)))
                        samples[base + 1] = max(-1.0, min(1.0, avg + m * (samples[base + 1] - avg)))
                    }
                }

            case .crossfeed(let s):
                if channels >= 2 {
                    for f in 0..<inputFrames {
                        let base = f * channels
                        let l = samples[base]
                        let r = samples[base + 1]
                        samples[base] = max(-1.0, min(1.0, l * (1.0 - s * 0.5) + r * (s * 0.5)))
                        samples[base + 1] = max(-1.0, min(1.0, r * (1.0 - s * 0.5) + l * (s * 0.5)))
                    }
                }

            case .acrusher(let levels):
                for i in samples.indices {
                    samples[i] = (samples[i] * levels).rounded() / levels
                }

            case .agate(let thr, let ratio):
                for i in samples.indices {
                    let mag = abs(samples[i])
                    if mag < thr {
                        samples[i] /= ratio
                    }
                }

            case .asubboost(let dry, let wet, var lpState):
                let alpha: Float = 0.02
                for i in samples.indices {
                    lpState = lpState + alpha * (samples[i] - lpState)
                    samples[i] = max(-1.0, min(1.0, dry * samples[i] + wet * lpState))
                }
                stages[idx] = .asubboost(dry: dry, wet: wet, lpState: lpState)

            case .aphaser(let speed, let decay, var phase, var last):
                let step = 2.0 * .pi * speed / Double(max(1, sampleRate))
                for f in 0..<inputFrames {
                    let mod = Float(0.5 + 0.5 * sin(phase))
                    for c in 0..<channels {
                        let x = samples[f * channels + c]
                        let y = x + decay * mod * last
                        last = y
                        samples[f * channels + c] = max(-1.0, min(1.0, y))
                    }
                    phase += step
                }
                stages[idx] = .aphaser(speed: speed, decay: decay, phase: phase, last: last)

            case .vibrato(let freq, let depth, var phase):
                let step = 2.0 * .pi * freq / Double(max(1, sampleRate))
                for f in 0..<inputFrames {
                    let gain = 1.0 - depth * 0.1 * Float(sin(phase))
                    for c in 0..<channels {
                        samples[f * channels + c] = max(-1.0, min(1.0, samples[f * channels + c] * gain))
                    }
                    phase += step
                }
                stages[idx] = .vibrato(frequency: freq, depth: depth, phase: phase)

            case .apulsator(let hz, var phase):
                if channels >= 2 {
                    let step = 2.0 * .pi * hz / Double(max(1, sampleRate))
                    for f in 0..<inputFrames {
                        let pan = Float(0.5 + 0.5 * sin(phase))
                        samples[f * channels] *= pan
                        samples[f * channels + 1] *= (1.0 - pan)
                        phase += step
                    }
                }
                stages[idx] = .apulsator(hz: hz, phase: phase)

            case .haas(let delaySamples, var ring, var writeIdx):
                if channels >= 2 && delaySamples > 0 {
                    for f in 0..<inputFrames {
                        let rIdx = f * channels + 1
                        let delayed = ring[writeIdx]
                        ring[writeIdx] = samples[rIdx]
                        samples[rIdx] = delayed
                        writeIdx = (writeIdx + 1) % delaySamples
                    }
                }
                stages[idx] = .haas(delaySamples: delaySamples, ring: ring, writeIdx: writeIdx)

            case .earwax:
                if channels >= 2 {
                    for f in 0..<inputFrames {
                        let base = f * channels
                        let l = samples[base]
                        let r = samples[base + 1]
                        samples[base] = max(-1.0, min(1.0, 0.85 * l + 0.15 * r))
                        samples[base + 1] = max(-1.0, min(1.0, 0.85 * r + 0.15 * l))
                    }
                }

            case .aexciter(let amt, var prev):
                for i in samples.indices {
                    let hp = samples[i] - prev
                    prev = samples[i]
                    let harm = tanhf(hp * 2.0) * 0.1 * amt
                    samples[i] = max(-1.0, min(1.0, samples[i] + harm))
                }
                stages[idx] = .aexciter(amount: amt, prev: prev)

            case .stereowiden(let dry, let cf):
                if channels >= 2 {
                    for f in 0..<inputFrames {
                        let base = f * channels
                        let l = samples[base]
                        let r = samples[base + 1]
                        samples[base] = max(-1.0, min(1.0, dry * l - cf * r))
                        samples[base + 1] = max(-1.0, min(1.0, dry * r - cf * l))
                    }
                }

            case .crystalizer(let intensity, var prev):
                let k = intensity * 0.05
                for i in samples.indices {
                    let cur = samples[i]
                    samples[i] = max(-1.0, min(1.0, cur + (cur - prev) * k))
                    prev = cur
                }
                stages[idx] = .crystalizer(intensity: intensity, prev: prev)

            case .asoftclip(let param):
                for i in samples.indices {
                    samples[i] = tanhf(samples[i] * param) / max(0.01, tanhf(param))
                }

            case .areverse:
                if inputFrames > 1 {
                    for f in 0..<(inputFrames / 2) {
                        let opp = inputFrames - 1 - f
                        for c in 0..<channels {
                            samples.swapAt(f * channels + c, opp * channels + c)
                        }
                    }
                }

            case .acontrast(let contrast):
                let k = contrast / 100.0
                for i in samples.indices {
                    let s = samples[i]
                    samples[i] = max(-1.0, min(1.0, sinf(s * .pi * 0.5) * k + s * (1.0 - k)))
                }

            case .adynamicsmooth(var prev):
                for i in samples.indices {
                    let diff = samples[i] - prev
                    let maxStep: Float = 0.25
                    if abs(diff) > maxStep {
                        samples[i] = prev + (diff > 0 ? maxStep : -maxStep)
                    }
                    prev = samples[i]
                }
                stages[idx] = .adynamicsmooth(prev: prev)

            case .aclip(let lo, let hi):
                for i in samples.indices {
                    samples[i] = max(lo, min(hi, samples[i]))
                }

            case .adeclick(let thr):
                if samples.count >= 3 {
                    for i in 1..<(samples.count - 1) {
                        let avg = 0.5 * (samples[i - 1] + samples[i + 1])
                        if abs(samples[i] - avg) > thr {
                            samples[i] = avg
                        }
                    }
                }

            case .bs2b(let feed):
                if channels >= 2 {
                    for f in 0..<inputFrames {
                        let base = f * channels
                        let l = samples[base]
                        let r = samples[base + 1]
                        samples[base] = max(-1.0, min(1.0, l * (1.0 - feed) + r * feed))
                        samples[base + 1] = max(-1.0, min(1.0, r * (1.0 - feed) + l * feed))
                    }
                }

            case .adenorm(let level):
                let tiny = max(1e-18, level)
                for i in samples.indices {
                    samples[i] += (i & 1) == 0 ? tiny : -tiny
                }

            case .aderivative(var prev):
                for f in 0..<inputFrames {
                    for c in 0..<channels {
                        let i = f * channels + c
                        let cur = samples[i]
                        samples[i] = max(-1.0, min(1.0, cur - prev[c]))
                        prev[c] = cur
                    }
                }
                stages[idx] = .aderivative(prev: prev)

            case .aintegral(var acc):
                for f in 0..<inputFrames {
                    for c in 0..<channels {
                        let i = f * channels + c
                        acc[c] = max(-1.0, min(1.0, acc[c] * 0.999 + samples[i]))
                        samples[i] = acc[c]
                    }
                }
                stages[idx] = .aintegral(acc: acc)

            case .adelay(let delaySamples, var ring, var writeIdx):
                if delaySamples > 0 {
                    for i in samples.indices {
                        let delayed = ring[writeIdx]
                        ring[writeIdx] = samples[i]
                        samples[i] = delayed
                        writeIdx = (writeIdx + 1) % delaySamples
                    }
                }
                stages[idx] = .adelay(delaySamples: delaySamples, ring: ring, writeIdx: writeIdx)

            case .adrc(let transfer):
                for i in samples.indices {
                    let s = samples[i]
                    let sign: Float = s < 0 ? -1.0 : 1.0
                    samples[i] = sign * powf(abs(s), transfer)
                }

            case .adeclip(let thr):
                if samples.count >= 3 {
                    for i in 1..<(samples.count - 1) where abs(samples[i]) >= thr {
                        samples[i] = 0.5 * (samples[i - 1] + samples[i + 1])
                    }
                }

            case .apsyclip(let lin):
                for i in samples.indices {
                    samples[i] = tanhf(samples[i] * lin)
                }

            case .afreqshift(let hz, var phase):
                let step = 2.0 * .pi * hz / Double(max(1, sampleRate))
                for f in 0..<inputFrames {
                    let carrier = Float(cos(phase))
                    for c in 0..<channels {
                        samples[f * channels + c] *= carrier
                    }
                    phase += step
                }
                stages[idx] = .afreqshift(shiftHz: hz, phase: phase)

            case .adecorrelate(var prevRight):
                if channels >= 2 {
                    for f in 0..<inputFrames {
                        let rIdx = f * channels + 1
                        let cur = samples[rIdx]
                        samples[rIdx] = 0.5 * (cur - prevRight)
                        prevRight = cur
                    }
                }
                stages[idx] = .adecorrelate(prevRight: prevRight)

            case .aeval(let expr):
                for f in 0..<inputFrames {
                    let t = Double(processedFrames + f) / Double(max(1, sampleRate))
                    for c in 0..<channels {
                        let i = f * channels + c
                        let ctx = FilterExpr.Context(variables: ["x": Double(samples[i]), "t": t])
                        samples[i] = Float(max(-1.0, min(1.0, expr.evaluate(in: ctx))))
                    }
                }

            case .chorus(let depth, let speedHz, var phase, var ring, var writeIdx):
                let n = ring.count
                let step = 2.0 * .pi * speedHz / Double(max(1, sampleRate))
                for f in 0..<inputFrames {
                    let mod = Int((0.5 + 0.5 * sin(phase)) * Double(max(1, n / max(1, channels) - 1))) * channels
                    for c in 0..<channels {
                        let i = f * channels + c
                        let readIdx = (writeIdx - mod + n) % n
                        let delayed = ring[readIdx]
                        ring[writeIdx] = samples[i]
                        samples[i] = max(-1.0, min(1.0, samples[i] * (1.0 - depth * 0.5) + delayed * depth * 0.5))
                        writeIdx = (writeIdx + 1) % n
                    }
                    phase += step
                }
                stages[idx] = .chorus(depth: depth, speedHz: speedHz, phase: phase, ring: ring, writeIdx: writeIdx)

            case .compand:
                for i in samples.indices {
                    let s = samples[i]
                    let a = abs(s)
                    let mapped = a < 0.1 ? a * 1.5 : (0.15 + (a - 0.1) * 0.7)
                    samples[i] = (s < 0 ? -1.0 : 1.0) * min(1.0, mapped)
                }

            case .virtualbass(let strength, var lp):
                for i in samples.indices {
                    lp = lp + 0.015 * (samples[i] - lp)
                    let harmonic = tanhf(lp * 3.0) * 0.15 * strength
                    samples[i] = max(-1.0, min(1.0, samples[i] + harmonic))
                }
                stages[idx] = .virtualbass(strength: strength, lp: lp)

            case .dialoguenhance(let enhance):
                if channels >= 2 {
                    for f in 0..<inputFrames {
                        let base = f * channels
                        let mid = 0.5 * (samples[base] + samples[base + 1])
                        let boost = mid * 0.25 * enhance
                        samples[base] = max(-1.0, min(1.0, samples[base] + boost))
                        samples[base + 1] = max(-1.0, min(1.0, samples[base + 1] + boost))
                    }
                }

            case .silenceremove(let thr):
                for i in samples.indices where abs(samples[i]) < thr {
                    samples[i] = 0
                }

            case .ebur128(var count, var sumSq):
                var ms: Float = 0
                vDSP_measqv(samples, 1, &ms, vDSP_Length(samples.count))
                sumSq += Double(ms) * Double(samples.count)
                count += samples.count
                stages[idx] = .ebur128(sampleCount: count, sumSquares: sumSq)

            case .aphasemeter(var frames, var dot, var eL, var eR):
                if channels >= 2 {
                    let fCount = samples.count / channels
                    for f in 0..<fCount {
                        let l = Double(samples[f * channels])
                        let r = Double(samples[f * channels + 1])
                        dot += l * r
                        eL += l * l
                        eR += r * r
                    }
                    frames += fCount
                }
                stages[idx] = .aphasemeter(frames: frames, dot: dot, eL: eL, eR: eR)

            case .drmeter(var count, var sumSq, var peak):
                var chunkPeak: Float = 0
                var ms: Float = 0
                vDSP_maxmgv(samples, 1, &chunkPeak, vDSP_Length(samples.count))
                vDSP_measqv(samples, 1, &ms, vDSP_Length(samples.count))
                peak = max(peak, chunkPeak)
                sumSq += Double(ms) * Double(samples.count)
                count += samples.count
                stages[idx] = .drmeter(sampleCount: count, sumSquares: sumSq, peakLinear: peak)

            case .replaygain(let ref, var count, var sumSq):
                var ms: Float = 0
                vDSP_measqv(samples, 1, &ms, vDSP_Length(samples.count))
                sumSq += Double(ms) * Double(samples.count)
                count += samples.count
                stages[idx] = .replaygain(referenceLUFS: ref, sampleCount: count, sumSquares: sumSq)

            case .hdcd:
                let pcm16 = samples.map { Int16(clamping: Int((max(-1.0, min(1.0, $0)) * 32767.0).rounded())) }
                let expanded = V13AudioDSP.decodeHDCDPeakExtend(pcm16)
                let scale: Float = 1.0 / Float(1 << 19)
                for i in samples.indices {
                    samples[i] = max(-1.0, min(1.0, Float(expanded[i]) * scale))
                }

            case .afir(let taps):
                if samples.count >= taps.count {
                    let convolved = V13AudioDSP.convolveFIR(signal: samples, impulse: taps)
                    if convolved.count < samples.count {
                        samples = convolved + [Float](repeating: 0, count: samples.count - convolved.count)
                    } else {
                        samples = Array(convolved.prefix(samples.count))
                    }
                }

            case .surround:
                if channels == 2 {
                    samples = V13AudioDSP.upmixStereoTo51(samples)
                }

            case .channelmap(let mapping):
                samples = V14CreatorFilters.applyChannelMap(samples, channels: channels, mapping: mapping)

            case .superequalizer(let gains):
                samples = V14CreatorFilters.applySuperEqualizer(
                    samples, bandGainsLinear: gains, sampleRate: sampleRate, channels: channels)

            case .aspectralstats:
                let st = V14CreatorFilters.computeSpectralStats(
                    samples, sampleRate: sampleRate, channels: channels)
                DiagnosticContext.current.emit(
                    .info,
                    String(
                        format:
                            "[aspectralstats] centroid:%.2fHz flatness:%.5f rolloff:%.2fHz crest:%.3f entropy:%.4f flux:%.4f",
                        st.centroidHz, st.flatness, st.rolloffHz, st.crest, st.entropy, st.flux)
                )

            case .anlmdn(let s, let p, let r):
                samples = V14CreatorFilters.applyANLMDN(
                    samples, channels: channels, strength: s, patchRadius: p, searchRadius: r)

            case .firequalizer(let kernel):
                samples = V14CreatorFilters.applyFIREqualizer(samples, kernel: kernel, channels: channels)

            case .mcompand(let lo, let hi):
                samples = V14CreatorFilters.applyMultibandCompand(
                    samples, sampleRate: sampleRate, channels: channels,
                    lowCrossoverHz: lo, highCrossoverHz: hi)

            case .astats(var count, var minVal, var maxVal, var sumSq):
                var cMin: Float = 0
                var cMax: Float = 0
                var ms: Float = 0
                vDSP_minv(samples, 1, &cMin, vDSP_Length(samples.count))
                vDSP_maxv(samples, 1, &cMax, vDSP_Length(samples.count))
                vDSP_measqv(samples, 1, &ms, vDSP_Length(samples.count))
                minVal = min(minVal, cMin)
                maxVal = max(maxVal, cMax)
                sumSq += Double(ms) * Double(samples.count)
                count += samples.count
                stages[idx] = .astats(sampleCount: count, minVal: minVal, maxVal: maxVal, sumSquares: sumSq)

            case .ashowinfo(let chunks, let totalFrames):
                stages[idx] = .ashowinfo(chunks: chunks + 1, totalFrames: totalFrames + samples.count / channels)

            case .apad:
                break

            case .atrim(let startSample, let endSample, let seenFrames):
                let chunkFrames = samples.count / channels
                let chunkStart = seenFrames
                let chunkEnd = seenFrames + chunkFrames
                let keepStart = max(chunkStart, startSample)
                let keepEnd = endSample.map { min(chunkEnd, $0) } ?? chunkEnd
                if keepStart >= keepEnd {
                    samples = []
                } else if keepStart > chunkStart || keepEnd < chunkEnd {
                    let lo = (keepStart - chunkStart) * channels
                    let hi = (keepEnd - chunkStart) * channels
                    samples = Array(samples[lo..<hi])
                }
                stages[idx] = .atrim(startSample: startSample, endSample: endSample, seenFrames: chunkEnd)

            case .aloop(let loopCount):
                if loopCount > 0 {
                    let orig = samples
                    for _ in 0..<loopCount { samples.append(contentsOf: orig) }
                }

            case .adynamicequalizer(let df, let dq, let tf, let tq, let thr, let ratio):
                V16AudioAndVisualizers.applyDynamicEqualizer(
                    samples: &samples, sampleRate: sampleRate, channels: channels,
                    dfreq: df, dqfactor: dq, tfreq: tf, tqfactor: tq, threshold: thr, ratio: ratio)

            case .afftfilt(let re, let im, let ws):
                V16AudioAndVisualizers.applyAFFTFilter(
                    samples: &samples, sampleRate: sampleRate, channels: channels,
                    realExpr: re, imagExpr: im, windowSize: ws)

            case .afwtdn(let sig, let lvls):
                V16AudioAndVisualizers.applyWaveletAudioDenoise(
                    samples: &samples, channels: channels, sigma: sig, levels: lvls)

            case .aiir(let b, let a):
                V16AudioAndVisualizers.applyAIIR(samples: &samples, channels: channels, bCoeffs: b, aCoeffs: a)

            case .anequalizer(let bands):
                V16AudioAndVisualizers.applyANEqualizer(
                    samples: &samples, sampleRate: sampleRate, channels: channels, bands: bands)

            case .abench:
                DiagnosticContext.current.emit(
                    .info, "[abench] samples:\(samples.count) sr:\(Int(sampleRate)) ch:\(channels)")

            case .asendcmd(let scheduler):
                let t = Double(processedFrames) / sampleRate
                for cmd in scheduler.evaluate(at: t) {
                    DiagnosticContext.current.emit(
                        .info, "[asendcmd] t:\(String(format: "%.3f", t)) \(cmd.target) \(cmd.command) \(cmd.argument)")
                }

            case .arnndn(let state):
                V17RemainingFilters.applyARNNDN(&samples, channels: channels, state: state)

            case .passthrough:
                break
            }
        }

        processedFrames += inputFrames
    }

    // Overlap-Add (OLA) time stretching without pitch shift
    private func timeStretchOLAP(samples: [Float], factor: Double) -> (
        emitted: [Float], remainder: [Float]
    ) {
        let windowFrames = 1024
        let synthesisHop = windowFrames / 2
        let analysisHop = max(64, Int((Double(synthesisHop) * factor).rounded()))
        let totalFrames = samples.count / channels
        guard totalFrames >= windowFrames else {
            return ([], samples)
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
                    output[oBase + c] += samples[iBase + c] * w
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
        let remainingSamples = samples.count - consumedFrames * channels
        let nextRem = remainingSamples > 0 ? Array(samples.suffix(remainingSamples)) : []
        return (Array(output.prefix(emittedFrames * channels)), nextRem)
    }

    private func flushOLA(remainder: [Float], factor: Double) -> [Float] {
        guard !remainder.isEmpty else { return [] }
        let remFrames = remainder.count / channels
        let windowFrames = 1024
        if remFrames >= windowFrames {
            let (emitted, tail) = timeStretchOLAP(samples: remainder, factor: factor)
            return emitted + flushOLA(remainder: tail, factor: factor)
        }
        let targetFrames = max(1, Int((Double(remFrames) / factor).rounded()))
        var out = [Float](repeating: 0, count: targetFrames * channels)
        for f in 0..<targetFrames {
            let srcPos = min(Double(remFrames - 1), Double(f) * factor)
            let f0 = Int(srcPos)
            let f1 = min(remFrames - 1, f0 + 1)
            let frac = Float(srcPos - Double(f0))
            for c in 0..<channels {
                let s0 = remainder[f0 * channels + c]
                let s1 = remainder[f1 * channels + c]
                out[f * channels + c] = s0 + frac * (s1 - s0)
            }
        }
        return out
    }

    private enum BiquadKind {
        case highpass, lowpass, bandpass, bandreject, allpass, peaking, lowshelf, highshelf
    }

    private func makeBiquad(kind: BiquadKind, freq: Double, q: Double, gainDB: Double) -> vDSP.Biquad<
        Float
    >? {
        let omega = 2.0 * .pi * min(freq, sampleRate * 0.49) / sampleRate
        let sinW = sin(omega)
        let cosW = cos(omega)
        let alpha = sinW / (2.0 * q)

        var b0 = 1.0
        var b1 = 0.0
        var b2 = 0.0
        var a0 = 1.0
        var a1 = 0.0
        var a2 = 0.0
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
        case .bandreject:
            b0 = 1.0
            b1 = -2.0 * cosW
            b2 = 1.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW
            a2 = 1.0 - alpha
        case .allpass:
            b0 = 1.0 - alpha
            b1 = -2.0 * cosW
            b2 = 1.0 + alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW
            a2 = 1.0 - alpha
        case .peaking:
            let amp = pow(10.0, gainDB / 40.0)
            b0 = 1.0 + alpha * amp
            b1 = -2.0 * cosW
            b2 = 1.0 - alpha * amp
            a0 = 1.0 + alpha / amp
            a1 = -2.0 * cosW
            a2 = 1.0 - alpha / amp
        case .lowshelf:
            let amp = pow(10.0, gainDB / 40.0)
            let twoSqrtAAlpha = 2.0 * sqrt(amp) * alpha
            b0 = amp * ((amp + 1.0) - (amp - 1.0) * cosW + twoSqrtAAlpha)
            b1 = 2.0 * amp * ((amp - 1.0) - (amp + 1.0) * cosW)
            b2 = amp * ((amp + 1.0) - (amp - 1.0) * cosW - twoSqrtAAlpha)
            a0 = (amp + 1.0) + (amp - 1.0) * cosW + twoSqrtAAlpha
            a1 = -2.0 * ((amp - 1.0) + (amp + 1.0) * cosW)
            a2 = (amp + 1.0) + (amp - 1.0) * cosW - twoSqrtAAlpha
        case .highshelf:
            let amp = pow(10.0, gainDB / 40.0)
            let twoSqrtAAlpha = 2.0 * sqrt(amp) * alpha
            b0 = amp * ((amp + 1.0) + (amp - 1.0) * cosW + twoSqrtAAlpha)
            b1 = -2.0 * amp * ((amp - 1.0) + (amp + 1.0) * cosW)
            b2 = amp * ((amp + 1.0) + (amp - 1.0) * cosW - twoSqrtAAlpha)
            a0 = (amp + 1.0) - (amp - 1.0) * cosW + twoSqrtAAlpha
            a1 = 2.0 * ((amp - 1.0) - (amp + 1.0) * cosW)
            a2 = (amp + 1.0) - (amp - 1.0) * cosW - twoSqrtAAlpha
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
