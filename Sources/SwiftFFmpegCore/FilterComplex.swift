import AVFoundation
import Accelerate
import CoreMedia
import CoreVideo
import Foundation
import System

public struct FilterComplexGraph: Sendable {
    public enum MixDuration: Sendable {
        case longest
        case shortest
        case first
    }

    public enum NodeOp: Sendable {
        case videoFilter([VideoFilter])
        case audioFilter([AudioFilter])
        case overlay(xExpr: FilterExpr, yExpr: FilterExpr, enableExpr: FilterExpr?, shortest: Bool)
        case hstack(inputs: Int, shortest: Bool)
        case vstack(inputs: Int, shortest: Bool)
        case concat(inputs: Int, hasVideo: Bool, hasAudio: Bool)
        case amix(inputs: Int, duration: MixDuration)
        case amerge(inputs: Int)
        case channelsplit
        case psnr
        case ssim
        case msad
        case corr
        case blend(mode: String)
        case xfade(transition: String, duration: Double, offset: Double)
        case alphamerge
        case stereo3d
        case amultiply
        case acrossfade(durationSeconds: Double)
        case apsnr
        case asdr
        case asisdr
        case axcorrelate
        case showwaves(width: Int, height: Int, fps: Double)
        case xstack(inputs: Int, gridCols: Int, gridRows: Int)
        case xpsnr
        case sidechaincompress(threshold: Float, ratio: Float, attackMs: Double, releaseMs: Double, makeup: Float)
        case sidechaingate(threshold: Float, ratio: Float, attackMs: Double, releaseMs: Double)
        case anlms(order: Int, mu: Float, eps: Float)
        case showspectrum(width: Int, height: Int, fps: Double)
        case showspectrumpic(width: Int, height: Int)
        case showwavespic(width: Int, height: Int)
        case showvolume(width: Int, height: Int, fps: Double)
        // v1.6 Multi-Stream, Audio Visualizer, Adaptive Audio & Graph Routing Ops
        case v16Visualizer(kind: V16AudioAndVisualizers.VisualizerKind, width: Int, height: Int, fps: Double)
        case anlmf(order: Int, mu: Float, eps: Float)
        case arls(order: Int, lambda: Double, delta: Double)
        case aap(order: Int, projection: Int, mu: Float, eps: Float)
        case acrossover(splits: [Double])
        case headphone
        case join(inputs: Int)
        case ainterleave(inputs: Int)
        case asplit(outputs: Int)
        case aselect(expr: FilterExpr)
        case asegment
        case astreamselect(inputs: Int, map: Int)
        case haldclut
        case lut2(expr: FilterExpr)
        case multiply(scale: Double, offset: Double)
        case maskedthreshold(threshold: Int)
        case midequalizer
        case hysteresis(threshold: UInt8)
        case convolve
        case deconvolve
        case xcorrelate
        case varblur(minR: Int, maxR: Int)
        case morpho(mode: String)
        case framepack(format: String)
        case freezeframes(first: Int, last: Int, replace: Int)
        case gainmap
        case identity
        case vif
        case ssim360
        case libvmaf(options: V18VMAFFilter.Options)
        case maskedmerge
        case maskedclamp(undershoot: Int, overshoot: Int)
        case maskedmin
        case maskedmax
        case displace(edge: String)
        case remap
        case colormap
        case mix(inputs: Int, weights: [Double])
        case xmedian(inputs: Int, percentile: Double)
        case guided(radius: Int, eps: Double)
        case limitdiff(threshold: Double)
        case mergeplanes(inputs: Int)
        case interleave(inputs: Int)
        case bm3d(sigma: Double)
        case fieldmatch
        case decimate(cycle: Int)
        case signature
        case split(outputs: Int)
        case select(expr: FilterExpr)
        case segment
        case scale2ref
        case feedback
        case streamselect(inputs: Int, map: Int)
        case spectrumsynth
    }

    public struct Node: Sendable {
        public let inputPads: [String]
        public let op: NodeOp
        public let outputPads: [String]
    }

    public let nodes: [Node]

    public static func parse(_ graph: String) throws -> FilterComplexGraph {
        let chains = FilterGraphTokenizer.splitTopLevel(graph, delimiter: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !chains.isEmpty else {
            throw FFmpegError.invalidArguments("Empty -filter_complex expression")
        }

        var nodes: [Node] = []
        var autoPadCounter = 0

        for chain in chains {
            var remaining = chain
            var chainInputs: [String] = []
            while remaining.hasPrefix("["), let close = remaining.firstIndex(of: "]") {
                let pad = String(remaining[remaining.index(after: remaining.startIndex)..<close])
                    .trimmingCharacters(in: .whitespaces)
                chainInputs.append(pad)
                remaining = String(remaining[remaining.index(after: close)...])
                    .trimmingCharacters(in: .whitespaces)
            }

            var chainOutputs: [String] = []
            while remaining.hasSuffix("]") {
                // Ensure the trailing '[' matches a pad label rather than inside quotes/parens
                guard let open = remaining.lastIndex(of: "[") else { break }
                let between = String(
                    remaining[remaining.index(after: open)..<remaining.index(before: remaining.endIndex)])
                if between.contains("]") || between.contains("=") { break }
                chainOutputs.insert(between.trimmingCharacters(in: .whitespaces), at: 0)
                remaining = String(remaining[..<open]).trimmingCharacters(in: .whitespaces)
            }

            let filterItems = FilterGraphTokenizer.splitTopLevel(remaining, delimiter: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !filterItems.isEmpty else {
                throw FFmpegError.unsupportedFilter("Empty chain '\(chain)'")
            }

            var prevPad: String?
            for (idx, item) in filterItems.enumerated() {
                let isFirst = (idx == 0)
                let isLast = (idx == filterItems.count - 1)
                let inPads = isFirst ? chainInputs : (prevPad.map { [$0] } ?? [])
                let outPads: [String]
                if isLast {
                    outPads = chainOutputs
                } else {
                    autoPadCounter += 1
                    let gen = "__fc_tmp_\(autoPadCounter)"
                    outPads = [gen]
                    prevPad = gen
                }

                let op = try parseSingleOp(item)
                nodes.append(Node(inputPads: inPads, op: op, outputPads: outPads))
            }
        }

        return FilterComplexGraph(nodes: nodes)
    }

    private static func parseSingleOp(_ item: String) throws -> NodeOp {
        let (name, argStr) = FilterGraphTokenizer.splitFilterSpec(item)
        let (positional, kv) = FilterGraphTokenizer.parseArgs(argStr)

        switch name {
        case "overlay":
            let xRaw = kv["x"] ?? (positional.count > 0 ? positional[0] : "0")
            let yRaw = kv["y"] ?? (positional.count > 1 ? positional[1] : "0")
            let enableRaw = kv["enable"]
            let shortest = (kv["shortest"] == "1" || kv["shortest"] == "true")
            return .overlay(
                xExpr: try FilterExpr.parse(xRaw),
                yExpr: try FilterExpr.parse(yRaw),
                enableExpr: try enableRaw.map(FilterExpr.parse),
                shortest: shortest
            )

        case "hstack":
            let n = kv["inputs"].flatMap(Int.init) ?? 2
            let shortest = (kv["shortest"] == "1" || kv["shortest"] == "true")
            return .hstack(inputs: max(2, n), shortest: shortest)

        case "vstack":
            let n = kv["inputs"].flatMap(Int.init) ?? 2
            let shortest = (kv["shortest"] == "1" || kv["shortest"] == "true")
            return .vstack(inputs: max(2, n), shortest: shortest)

        case "concat":
            let n = kv["n"].flatMap(Int.init) ?? 2
            let v = (kv["v"].flatMap(Int.init) ?? 1) > 0
            let a = (kv["a"].flatMap(Int.init) ?? 0) > 0
            return .concat(inputs: max(2, n), hasVideo: v, hasAudio: a)

        case "amix":
            let n = kv["inputs"].flatMap(Int.init) ?? 2
            let dur: MixDuration =
                switch kv["duration"]?.lowercased() {
                case "shortest": .shortest
                case "first": .first
                default: .longest
                }
            return .amix(inputs: max(2, n), duration: dur)

        case "amerge":
            let n = kv["inputs"].flatMap(Int.init) ?? 2
            return .amerge(inputs: max(2, n))

        case "channelsplit":
            return .channelsplit

        case "psnr":
            return .psnr

        case "ssim":
            return .ssim

        case "msad":
            return .msad

        case "corr":
            return .corr

        case "blend":
            let mode = kv["all_mode"] ?? kv["mode"] ?? positional.first ?? "average"
            return .blend(mode: mode)

        case "xfade":
            let transition = kv["transition"] ?? "fade"
            let duration = max(0.01, Double(kv["duration"] ?? "1.0") ?? 1.0)
            let offset = max(0.0, Double(kv["offset"] ?? "0.0") ?? 0.0)
            return .xfade(transition: transition, duration: duration, offset: offset)

        case "alphamerge":
            return .alphamerge

        case "stereo3d":
            return .stereo3d

        case "amultiply":
            return .amultiply

        case "acrossfade":
            let dur = max(0.01, Double(kv["d"] ?? kv["duration"] ?? "1.0") ?? 1.0)
            return .acrossfade(durationSeconds: dur)

        case "apsnr":
            return .apsnr

        case "asdr":
            return .asdr

        case "asisdr":
            return .asisdr

        case "axcorrelate":
            return .axcorrelate

        case "showwaves":
            var w = 600
            var h = 240
            if let sizeStr = kv["s"] ?? kv["size"],
                let dims = try? VideoDimensions(parsing: sizeStr)
            {
                w = dims.width
                h = dims.height
            }
            let fps = max(1.0, Double(kv["r"] ?? kv["rate"] ?? "25") ?? 25.0)
            return .showwaves(width: w, height: h, fps: fps)

        case "xstack":
            let n = max(2, kv["inputs"].flatMap(Int.init) ?? 2)
            var cols = Int(ceil(sqrt(Double(n))))
            var rows = Int(ceil(Double(n) / Double(max(1, cols))))
            if let gridStr = kv["grid"] {
                let parts = gridStr.lowercased().split(separator: "x")
                if parts.count >= 2, let c = Int(parts[0]), let r = Int(parts[1]), c > 0, r > 0 {
                    cols = c
                    rows = r
                }
            }
            return .xstack(inputs: n, gridCols: cols, gridRows: rows)

        case "xpsnr":
            return .xpsnr

        case "sidechaincompress":
            let thr = Float(max(1e-4, min(1.0, Double(kv["threshold"] ?? "0.125") ?? 0.125)))
            let ratio = Float(max(1.0, min(20.0, Double(kv["ratio"] ?? "4.0") ?? 4.0)))
            let atk = max(0.01, Double(kv["attack"] ?? "20.0") ?? 20.0)
            let rel = max(0.01, Double(kv["release"] ?? "250.0") ?? 250.0)
            let makeup = Float(max(0.1, min(64.0, Double(kv["makeup"] ?? "1.0") ?? 1.0)))
            return .sidechaincompress(
                threshold: thr, ratio: ratio, attackMs: atk, releaseMs: rel, makeup: makeup)

        case "sidechaingate":
            let thr = Float(max(1e-4, min(1.0, Double(kv["threshold"] ?? "0.125") ?? 0.125)))
            let ratio = Float(max(1.0, min(20.0, Double(kv["ratio"] ?? "2.0") ?? 2.0)))
            let atk = max(0.01, Double(kv["attack"] ?? "20.0") ?? 20.0)
            let rel = max(0.01, Double(kv["release"] ?? "250.0") ?? 250.0)
            return .sidechaingate(threshold: thr, ratio: ratio, attackMs: atk, releaseMs: rel)

        case "anlms":
            let order = max(2, min(256, Int(kv["order"] ?? "32") ?? 32))
            let mu = Float(max(0.001, min(2.0, Double(kv["mu"] ?? "0.25") ?? 0.25)))
            let eps = Float(max(1e-7, Double(kv["eps"] ?? "0.0001") ?? 1e-4))
            return .anlms(order: order, mu: mu, eps: eps)

        case "showspectrum":
            var w = 640
            var h = 512
            if let sizeStr = kv["s"] ?? kv["size"], let dims = try? VideoDimensions(parsing: sizeStr) {
                w = dims.width
                h = dims.height
            }
            let fps = max(1.0, Double(kv["fps"] ?? kv["r"] ?? "25") ?? 25.0)
            return .showspectrum(width: w, height: h, fps: fps)

        case "showspectrumpic":
            var w = 640
            var h = 512
            if let sizeStr = kv["s"] ?? kv["size"], let dims = try? VideoDimensions(parsing: sizeStr) {
                w = dims.width
                h = dims.height
            }
            return .showspectrumpic(width: w, height: h)

        case "showwavespic":
            var w = 600
            var h = 240
            if let sizeStr = kv["s"] ?? kv["size"], let dims = try? VideoDimensions(parsing: sizeStr) {
                w = dims.width
                h = dims.height
            }
            return .showwavespic(width: w, height: h)

        case "showvolume":
            let w = max(32, Int(kv["w"] ?? "400") ?? 400)
            let h = max(16, Int(kv["h"] ?? "40") ?? 40)
            let fps = max(1.0, Double(kv["r"] ?? kv["rate"] ?? "25") ?? 25.0)
            return .showvolume(width: w, height: h, fps: fps)

        // v1.6 Audio-to-Video Visualizers
        case "avectorscope":
            var w = 256
            var h = 256
            if let s = kv["s"] ?? kv["size"], let d = try? VideoDimensions(parsing: s) {
                w = d.width
                h = d.height
            }
            let fps = max(1.0, Double(kv["r"] ?? kv["rate"] ?? "25") ?? 25.0)
            let mode = kv["m"] ?? kv["mode"] ?? "lissajous"
            let zoom = Double(kv["zoom"] ?? "1.0") ?? 1.0
            return .v16Visualizer(kind: .avectorscope(mode: mode, zoom: zoom), width: w, height: h, fps: fps)

        case "showfreqs":
            var w = 256
            var h = 128
            if let s = kv["s"] ?? kv["size"], let d = try? VideoDimensions(parsing: s) {
                w = d.width
                h = d.height
            }
            let fps = max(1.0, Double(kv["r"] ?? kv["rate"] ?? "25") ?? 25.0)
            let mode = kv["mode"] ?? "bar"
            return .v16Visualizer(kind: .showfreqs(mode: mode), width: w, height: h, fps: fps)

        case "showcqt":
            var w = 256
            var h = 128
            if let s = kv["s"] ?? kv["size"], let d = try? VideoDimensions(parsing: s) {
                w = d.width
                h = d.height
            }
            let fps = max(1.0, Double(kv["r"] ?? kv["rate"] ?? "25") ?? 25.0)
            let base = Double(kv["basefreq"] ?? "65.4") ?? 65.4
            let end = Double(kv["endfreq"] ?? "8372.0") ?? 8372.0
            return .v16Visualizer(kind: .showcqt(baseFreq: base, endFreq: end), width: w, height: h, fps: fps)

        case "showcwt", "ahistogram", "abitscope", "showspatial", "a3dscope", "adrawgraph", "agraphmonitor":
            var w = 128
            var h = 64
            if let s = kv["s"] ?? kv["size"], let d = try? VideoDimensions(parsing: s) {
                w = d.width
                h = d.height
            }
            let fps = max(1.0, Double(kv["r"] ?? kv["rate"] ?? "25") ?? 25.0)
            let kind: V16AudioAndVisualizers.VisualizerKind =
                switch name {
                case "showcwt": .showcwt
                case "ahistogram": .ahistogram
                case "abitscope": .abitscope
                case "showspatial": .showspatial
                case "a3dscope": .a3dscope
                case "adrawgraph": .adrawgraph
                default: .agraphmonitor
                }
            return .v16Visualizer(kind: kind, width: w, height: h, fps: fps)

        // v1.6 Adaptive & Multi-Stream Audio
        case "anlmf":
            let order = max(2, min(128, Int(kv["order"] ?? "32") ?? 32))
            let mu = Float(max(0.001, min(1.0, Double(kv["mu"] ?? "0.05") ?? 0.05)))
            let eps = Float(max(1e-7, Double(kv["eps"] ?? "0.0001") ?? 1e-4))
            return .anlmf(order: order, mu: mu, eps: eps)

        case "arls":
            let order = max(2, min(32, Int(kv["order"] ?? "16") ?? 16))
            let lam = max(0.8, min(1.0, Double(kv["lambda"] ?? "0.995") ?? 0.995))
            let delta = max(1e-4, Double(kv["delta"] ?? "1.0") ?? 1.0)
            return .arls(order: order, lambda: lam, delta: delta)

        case "aap":
            let order = max(2, min(64, Int(kv["order"] ?? "16") ?? 16))
            let proj = max(1, min(4, Int(kv["projection"] ?? "2") ?? 2))
            let mu = Float(max(0.001, min(1.0, Double(kv["mu"] ?? "0.1") ?? 0.1)))
            let eps = Float(max(1e-7, Double(kv["eps"] ?? "0.0001") ?? 1e-4))
            return .aap(order: order, projection: proj, mu: mu, eps: eps)

        case "acrossover":
            let raw = kv["split"] ?? positional.first ?? "500"
            let splits = raw.split(whereSeparator: { $0 == " " || $0 == "|" }).compactMap { Double($0) }
            return .acrossover(splits: splits.isEmpty ? [500.0] : splits)

        case "headphone": return .headphone
        case "join":
            return .join(inputs: max(1, Int(kv["inputs"] ?? "2") ?? 2))
        case "ainterleave":
            return .ainterleave(inputs: max(1, Int(kv["nb_inputs"] ?? kv["n"] ?? "2") ?? 2))
        case "asplit":
            return .asplit(outputs: max(1, Int(kv["outputs"] ?? positional.first ?? "2") ?? 2))
        case "aselect":
            let raw = kv["expr"] ?? kv["e"] ?? positional.first ?? "1"
            return .aselect(expr: try FilterExpr.parse(raw))
        case "asegment": return .asegment
        case "astreamselect":
            let n = max(1, Int(kv["inputs"] ?? "2") ?? 2)
            let m = max(0, Int(kv["map"] ?? "0") ?? 0)
            return .astreamselect(inputs: n, map: m)

        // v1.6 Dual, Triple & N-Stream Video Filters
        case "haldclut": return .haldclut
        case "lut2":
            let raw = kv["c0"] ?? positional.first ?? "(x+y)/2"
            return .lut2(expr: try FilterExpr.parse(raw))
        case "multiply":
            let sc = Double(kv["scale"] ?? "1.0") ?? 1.0
            let off = Double(kv["offset"] ?? "0.5") ?? 0.5
            return .multiply(scale: sc, offset: off)
        case "maskedthreshold":
            return .maskedthreshold(threshold: max(0, Int(kv["threshold"] ?? "1") ?? 1))
        case "midequalizer": return .midequalizer
        case "hysteresis":
            return .hysteresis(threshold: UInt8(max(0, min(255, Int(kv["threshold"] ?? "128") ?? 128))))
        case "convolve": return .convolve
        case "deconvolve": return .deconvolve
        case "xcorrelate": return .xcorrelate
        case "varblur":
            let minR = max(0, Int(kv["min_r"] ?? "0") ?? 0)
            let maxR = max(minR, Int(kv["max_r"] ?? "4") ?? 4)
            return .varblur(minR: minR, maxR: maxR)
        case "morpho":
            return .morpho(mode: kv["mode"] ?? positional.first ?? "erode")
        case "framepack":
            return .framepack(format: kv["format"] ?? positional.first ?? "sbs")
        case "freezeframes":
            let f = Int(kv["first"] ?? "0") ?? 0
            let l = Int(kv["last"] ?? "0") ?? 0
            let r = Int(kv["replace"] ?? "0") ?? 0
            return .freezeframes(first: f, last: l, replace: r)
        case "gainmap": return .gainmap
        case "identity": return .identity
        case "vif": return .vif
        case "ssim360": return .ssim360
        case "libvmaf": return .libvmaf(options: V18VMAFFilter.Options.parse(argStr))
        case "maskedmerge": return .maskedmerge
        case "maskedclamp":
            let u = max(0, Int(kv["undershoot"] ?? "0") ?? 0)
            let o = max(0, Int(kv["overshoot"] ?? "0") ?? 0)
            return .maskedclamp(undershoot: u, overshoot: o)
        case "maskedmin": return .maskedmin
        case "maskedmax": return .maskedmax
        case "displace":
            return .displace(edge: kv["edge"] ?? "smear")
        case "remap": return .remap
        case "colormap": return .colormap
        case "mix":
            let n = max(2, Int(kv["inputs"] ?? "2") ?? 2)
            let ws = (kv["weights"] ?? "").split(separator: " ").compactMap { Double($0) }
            return .mix(inputs: n, weights: ws)
        case "xmedian":
            let n = max(2, Int(kv["inputs"] ?? "3") ?? 3)
            let p = max(0.0, min(1.0, Double(kv["percentile"] ?? "0.5") ?? 0.5))
            return .xmedian(inputs: n, percentile: p)
        case "guided":
            let r = max(1, min(6, Int(kv["radius"] ?? "3") ?? 3))
            let e = max(1e-5, Double(kv["eps"] ?? "0.01") ?? 0.01)
            return .guided(radius: r, eps: e)
        case "limitdiff":
            return .limitdiff(threshold: max(0.0, Double(kv["threshold"] ?? "4.0") ?? 4.0))
        case "mergeplanes":
            return .mergeplanes(inputs: max(1, Int(kv["inputs"] ?? "3") ?? 3))
        case "interleave":
            return .interleave(inputs: max(2, Int(kv["nb_inputs"] ?? kv["n"] ?? "2") ?? 2))
        case "bm3d":
            return .bm3d(sigma: max(0.5, Double(kv["sigma"] ?? "3.0") ?? 3.0))
        case "fieldmatch": return .fieldmatch
        case "decimate":
            return .decimate(cycle: max(2, Int(kv["cycle"] ?? "5") ?? 5))
        case "signature": return .signature
        case "split":
            return .split(outputs: max(1, Int(kv["outputs"] ?? positional.first ?? "2") ?? 2))
        case "select":
            let raw = kv["expr"] ?? kv["e"] ?? positional.first ?? "1"
            return .select(expr: try FilterExpr.parse(raw))
        case "segment": return .segment
        case "scale2ref": return .scale2ref
        case "feedback": return .feedback
        case "streamselect":
            let n = max(1, Int(kv["inputs"] ?? "2") ?? 2)
            let m = max(0, Int(kv["map"] ?? "0") ?? 0)
            return .streamselect(inputs: n, map: m)
        case "spectrumsynth": return .spectrumsynth

        default:
            if let vf = try? VideoFilter.parseChain(item), !vf.isEmpty {
                return .videoFilter(vf)
            }
            if let af = try? AudioFilter.parseChain(item), !af.isEmpty {
                return .audioFilter(af)
            }
            throw FFmpegError.unsupportedFilter("filter_complex '\(name)'")
        }
    }
}

public enum FilterComplexPipeline {
    public static func run(job: TranscodeJob) async throws {
        guard let graphSpec = job.filterComplex else {
            throw FFmpegError.invalidArguments("Missing -filter_complex expression")
        }
        let graph = try FilterComplexGraph.parse(graphSpec)

        let normalizedScope = try await TranscodePipeline.NormalizedJobScope.prepare(inputs: job.inputs)
        defer { normalizedScope.cleanup() }
        var normJob = job
        normJob.inputs = normalizedScope.inputs

        try await executeGraph(graph, job: normJob)
    }

    // MARK: - Streaming Video Puller

    private protocol VideoFramePuller: AnyObject {
        var width: Int { get }
        var height: Int { get }
        var fps: Double { get }
        var isSingleStaticImage: Bool { get }
        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )?
        func verifyCompleted() throws
    }

    private final class LavfiVideoPuller: VideoFramePuller {
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage = false
        private let src: LavfiSourceKind
        private let totalFrames: Int
        private var index = 0
        private var rgbaBytes = [UInt8]()

        init(
            src: LavfiSourceKind, dims: VideoDimensions, fps: Double, duration: Double, maxFrames: Int?
        ) {
            self.src = src
            self.width = dims.width
            self.height = dims.height
            self.fps = fps
            self.totalFrames = min(maxFrames ?? Int.max, max(1, Int((fps * duration).rounded())))
        }

        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )? {
            guard index < totalFrames else { return nil }
            LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: index, into: &rgbaBytes)
            let bgra = vImage.PixelBuffer<vImage.Interleaved8x4>(width: width, height: height)
            rgbaBytes.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress else { return }
                let view = vImage.PixelBuffer<vImage.Interleaved8x4>(
                    data: UnsafeMutableRawPointer(mutating: ptr),
                    width: width,
                    height: height,
                    byteCountPerRow: width * 4,
                    pixelFormat: vImage.Interleaved8x4.self
                )
                view.permuteChannels(to: (2, 1, 0, 3), destination: bgra)
            }
            let pts = Double(index) / fps
            index += 1
            return (bgra, pts)
        }

        func verifyCompleted() throws {}
    }

    private final class StaticImagePuller: VideoFramePuller {
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage: Bool
        private let frames: [vImage.PixelBuffer<vImage.Interleaved8x4>]
        private let maxTotalFrames: Int?
        private var index = 0

        init(
            frames: [vImage.PixelBuffer<vImage.Interleaved8x4>], fps: Double, duration: Double?,
            loop: Int?
        ) {
            self.frames = frames
            self.fps = fps
            self.width = frames.first?.width ?? 2
            self.height = frames.first?.height ?? 2
            self.isSingleStaticImage = (frames.count == 1)
            if let duration {
                self.maxTotalFrames = max(1, Int((duration * fps).rounded()))
            } else if let loop, loop > 0 {
                self.maxTotalFrames = frames.count * (loop + 1)
            } else if loop == -1 {
                self.maxTotalFrames = nil
            } else {
                self.maxTotalFrames = frames.count
            }
        }

        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )? {
            guard !frames.isEmpty else { return nil }
            if let maxTotal = maxTotalFrames, index >= maxTotal {
                return nil
            }
            let frame = frames[index % frames.count]
            let pts = Double(index) / fps
            index += 1
            return (frame, pts)
        }

        func verifyCompleted() throws {}
    }

    private final class AssetVideoPuller: VideoFramePuller {
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage = false

        private let asset: AVURLAsset
        private let track: AVAssetTrack
        private let input: InputSpec
        private let timeRange: CMTimeRange?
        private let processor = VideoFilterProcessor(filters: [])
        private var currentReader: AVAssetReader?
        private var currentProvider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?
        private var ring: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)] = []
        private let maxBufferCapacity = 8
        private var loopsCompleted = 0
        private var loopTimeOffset = 0.0
        private var lastFramePTS = 0.0
        private var finished = false

        static func open(input: InputSpec, streamIndex: Int) async throws -> AssetVideoPuller {
            let asset = AVURLAsset(
                url: RemuxPipeline.makeAssetURL(from: input.path),
                options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            )
            let tracks = try await asset.load(.tracks)
            let vTracks = tracks.filter { $0.mediaType == .video }
            guard streamIndex < vTracks.count else {
                throw FFmpegError.noMatchingStream("v:\(streamIndex)")
            }
            let track = vTracks[streamIndex]
            let (naturalSize, nominalFPS) = try await track.load(.naturalSize, .nominalFrameRate)
            let timeRange = try await RemuxPipeline.resolveTimeRange(
                asset: asset,
                start: input.startTimeSeconds,
                duration: input.durationSeconds,
                to: nil
            )
            let fps = input.frameRate ?? (nominalFPS > 0 ? Double(nominalFPS) : 30.0)
            let puller = AssetVideoPuller(
                asset: asset,
                track: track,
                input: input,
                timeRange: timeRange,
                width: max(1, Int(naturalSize.width.rounded())),
                height: max(1, Int(naturalSize.height.rounded())),
                fps: fps
            )
            try puller.startReader()
            return puller
        }

        private init(
            asset: AVURLAsset,
            track: AVAssetTrack,
            input: InputSpec,
            timeRange: CMTimeRange?,
            width: Int,
            height: Int,
            fps: Double
        ) {
            self.asset = asset
            self.track = track
            self.input = input
            self.timeRange = timeRange
            self.width = width
            self.height = height
            self.fps = fps
        }

        private func startReader() throws {
            let reader = try AVAssetReader(asset: asset)
            if let timeRange {
                reader.timeRange = timeRange
            }
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ])
            currentProvider = reader.outputProvider(for: output)
            try reader.start()
            currentReader = reader
        }

        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )? {
            if !ring.isEmpty {
                return ring.removeFirst()
            }
            while !finished {
                guard let provider = currentProvider else {
                    finished = true
                    return nil
                }
                while ring.count < maxBufferCapacity {
                    guard let sample = try await provider.next() else {
                        if let reader = currentReader {
                            try AssetReaderGuard.verifyCompleted(reader, context: "filter_complex video input")
                        }
                        let maxLoops = input.streamLoop ?? 0
                        if maxLoops == -1 || loopsCompleted < maxLoops {
                            loopsCompleted += 1
                            loopTimeOffset = lastFramePTS + (1.0 / max(1.0, fps))
                            try startReader()
                            break
                        } else {
                            finished = true
                            break
                        }
                    }
                    let rawSec = sample.presentationTimeStamp.seconds
                    let baseSec = (input.startTimeSeconds ?? 0.0)
                    let pts = max(0.0, (rawSec.isFinite ? rawSec : 0.0) - baseSec) + loopTimeOffset
                    lastFramePTS = max(lastFramePTS, pts)
                    sample.withUnsafeSampleBuffer { cmBuf in
                        guard let pb = CMSampleBufferGetImageBuffer(cmBuf) else { return }
                        ring.append((processor.processBGRA(pb, timeSeconds: pts), pts))
                    }
                    if !ring.isEmpty && ring.count >= 1 {
                        return ring.removeFirst()
                    }
                }
                if !ring.isEmpty {
                    return ring.removeFirst()
                }
            }
            return nil
        }

        func verifyCompleted() throws {
            if let reader = currentReader, reader.status == .failed {
                throw reader.error ?? FFmpegError.mediaFailure("filter_complex video reader failed.")
            }
        }
    }

    private final class FilteredVideoPuller: VideoFramePuller {
        private let upstream: VideoFramePuller
        private let processor: VideoFilterProcessor
        private var frameIndex = 0
        let width: Int
        let height: Int
        let fps: Double
        var isSingleStaticImage: Bool { upstream.isSingleStaticImage }

        init(upstream: VideoFramePuller, filters: [VideoFilter]) {
            self.upstream = upstream
            let proc = VideoFilterProcessor(filters: filters)
            self.processor = proc
            let dims = (try? VideoDimensions(width: upstream.width, height: upstream.height))
            let out = dims.map { proc.outputDimensions(for: $0) }
            self.width = out?.width ?? upstream.width
            self.height = out?.height ?? upstream.height
            self.fps = proc.targetFPS(defaultFPS: upstream.fps) ?? upstream.fps
        }

        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )? {
            guard let (buf, rawPTS) = try await upstream.nextFrame() else { return nil }
            let pts = rawPTS * processor.ptsFactor
            let proc = processor.processBuffer(buf, timeSeconds: pts, frameIndex: frameIndex)
            frameIndex += 1
            return (proc, pts)
        }

        func verifyCompleted() throws {
            try upstream.verifyCompleted()
        }
    }

    private final class OverlayPuller: VideoFramePuller {
        private let base: VideoFramePuller
        private let top: VideoFramePuller
        private let xExpr: FilterExpr
        private let yExpr: FilterExpr
        private let enableExpr: FilterExpr?
        private let shortest: Bool
        private var topEnded = false
        private var lastTopFrame: vImage.PixelBuffer<vImage.Interleaved8x4>?
        private var frameIndex = 0

        var width: Int { base.width }
        var height: Int { base.height }
        var fps: Double { base.fps }
        let isSingleStaticImage = false

        init(
            base: VideoFramePuller, top: VideoFramePuller, xExpr: FilterExpr, yExpr: FilterExpr,
            enableExpr: FilterExpr?, shortest: Bool
        ) {
            self.base = base
            self.top = top
            self.xExpr = xExpr
            self.yExpr = yExpr
            self.enableExpr = enableExpr
            self.shortest = shortest
        }

        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )? {
            guard let (baseFrame, basePTS) = try await base.nextFrame() else { return nil }

            let topFrame: vImage.PixelBuffer<vImage.Interleaved8x4>?
            if !topEnded, let pulledTop = try await top.nextFrame() {
                lastTopFrame = pulledTop.buffer
                topFrame = pulledTop.buffer
            } else {
                topEnded = true
                if shortest && !top.isSingleStaticImage {
                    return nil
                }
                topFrame = lastTopFrame
            }

            guard let overlayFrame = topFrame else {
                frameIndex += 1
                return (baseFrame, basePTS)
            }

            let ctx = FilterExpr.Context.overlay(
                mainWidth: baseFrame.width,
                mainHeight: baseFrame.height,
                overlayWidth: overlayFrame.width,
                overlayHeight: overlayFrame.height,
                timeSeconds: basePTS,
                frameIndex: frameIndex
            )
            frameIndex += 1

            if let enableExpr {
                let en = enableExpr.evaluate(in: ctx)
                if !en.isFinite || en == 0.0 {
                    return (baseFrame, basePTS)
                }
            }

            let ox = Int(xExpr.evaluate(in: ctx).rounded())
            let oy = Int(yExpr.evaluate(in: ctx).rounded())
            let dest = compositeStraightAlphaROI(base: baseFrame, overlay: overlayFrame, x: ox, y: oy)
            return (dest, basePTS)
        }

        func verifyCompleted() throws {
            try base.verifyCompleted()
            try top.verifyCompleted()
        }
    }

    private final class StackPuller: VideoFramePuller {
        private let upstreams: [VideoFramePuller]
        private let horizontal: Bool
        private let shortest: Bool
        private var lastFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>?]
        private var endedStreams: [Bool]

        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage = false

        init(upstreams: [VideoFramePuller], horizontal: Bool, shortest: Bool) {
            self.upstreams = upstreams
            self.horizontal = horizontal
            self.shortest = shortest
            self.lastFrames = Array(repeating: nil, count: upstreams.count)
            self.endedStreams = Array(repeating: false, count: upstreams.count)
            self.width =
                horizontal ? upstreams.reduce(0) { $0 + $1.width } : (upstreams.first?.width ?? 2)
            self.height =
                horizontal ? (upstreams.first?.height ?? 2) : upstreams.reduce(0) { $0 + $1.height }
            self.fps = upstreams.first?.fps ?? 25.0
        }

        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )? {
            var currentFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
            currentFrames.reserveCapacity(upstreams.count)
            var outPTS = 0.0
            var anyActiveNonStatic = false

            for i in upstreams.indices {
                if !endedStreams[i], let (buf, pts) = try await upstreams[i].nextFrame() {
                    lastFrames[i] = buf
                    currentFrames.append(buf)
                    if i == 0 { outPTS = pts }
                    if !upstreams[i].isSingleStaticImage { anyActiveNonStatic = true }
                } else {
                    endedStreams[i] = true
                    if shortest || endedStreams.allSatisfy({ $0 }) || !anyActiveNonStatic {
                        return nil
                    }
                    guard let fallback = lastFrames[i] else { return nil }
                    currentFrames.append(fallback)
                }
            }
            if shortest && endedStreams.contains(true) {
                return nil
            }

            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: width, height: height)
            dest.withUnsafeVImageBuffer { dstBuf in
                guard let dBase = dstBuf.data else { return }
                var cursorX = 0
                var cursorY = 0
                for src in currentFrames {
                    src.withUnsafeVImageBuffer { srcBuf in
                        guard let sBase = srcBuf.data else { return }
                        let copyW = min(src.width, width - cursorX) * 4
                        let copyH = min(src.height, height - cursorY)
                        for row in 0..<copyH {
                            memcpy(
                                dBase.advanced(by: (cursorY + row) * dstBuf.rowBytes + cursorX * 4),
                                sBase.advanced(by: row * srcBuf.rowBytes),
                                copyW
                            )
                        }
                    }
                    if horizontal { cursorX += src.width } else { cursorY += src.height }
                }
            }
            return (dest, outPTS)
        }

        func verifyCompleted() throws {
            for u in upstreams { try u.verifyCompleted() }
        }
    }

    private final class DualVideoOpPuller: VideoFramePuller {
        enum Op {
            case psnr
            case ssim
            case msad
            case corr
            case blend(mode: String)
            case xfade(transition: String, duration: Double, offset: Double)
            case alphamerge
            case stereo3d
            case xpsnr
        }

        private let first: VideoFramePuller
        private let second: VideoFramePuller?
        private let op: Op
        private var frameIndex = 0

        var width: Int {
            if case .stereo3d = op, second == nil { return max(2, first.width / 2) }
            return first.width
        }
        var height: Int { first.height }
        var fps: Double { first.fps }
        let isSingleStaticImage = false

        init(first: VideoFramePuller, second: VideoFramePuller?, op: Op) {
            self.first = first
            self.second = second
            self.op = op
        }

        func nextFrame() async throws -> (buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double)? {
            guard let (fA, pts) = try await first.nextFrame() else { return nil }
            let idx = frameIndex
            frameIndex += 1

            if case .stereo3d = op, second == nil {
                // Split side-by-side stereo frame into left/right halves and render anaglyph
                let halfW = max(2, fA.width / 2)
                let h = fA.height
                let fullRGBA = VideoFilterProcessor.extractPackedRGBA(from: fA)
                var left = [UInt8](repeating: 0, count: halfW * h * 4)
                var right = [UInt8](repeating: 0, count: halfW * h * 4)
                for y in 0..<h {
                    for x in 0..<halfW {
                        let sL = (y * fA.width + x) * 4
                        let sR = (y * fA.width + halfW + x) * 4
                        let d = (y * halfW + x) * 4
                        for c in 0..<4 {
                            left[d + c] = fullRGBA[sL + c]
                            right[d + c] = fullRGBA[sR + c]
                        }
                    }
                }
                let anaglyph = V13VideoFilters.renderAnaglyphStereo3D(leftRGBA: left, rightRGBA: right)
                return (VideoFilterProcessor.makeBGRAFromPackedRGBA(anaglyph, width: halfW, height: h), pts)
            }

            guard let second, let (fB, _) = try await second.nextFrame() else {
                return (fA, pts)
            }
            let rgbaA = VideoFilterProcessor.extractPackedRGBA(from: fA)
            let rgbaB = VideoFilterProcessor.extractPackedRGBA(from: fB)

            switch op {
            case .psnr:
                let v = V12Filters.computePSNR(frameA: rgbaA, frameB: rgbaB)
                DiagnosticContext.current.emit(.info, String(format: "[psnr] n:%d psnr:%.4f dB", idx, v))
                return (fA, pts)
            case .ssim:
                let v = V12Filters.computeSSIM(frameA: rgbaA, frameB: rgbaB)
                DiagnosticContext.current.emit(.info, String(format: "[ssim] n:%d ssim:%.6f", idx, v))
                return (fA, pts)
            case .msad:
                let v = V13VideoFilters.computeMSAD(rgbaA, rgbaB)
                DiagnosticContext.current.emit(.info, String(format: "[msad] n:%d msad:%.4f", idx, v))
                return (fA, pts)
            case .corr:
                let v = V13VideoFilters.computePearsonCorrelation(rgbaA, rgbaB)
                DiagnosticContext.current.emit(.info, String(format: "[corr] n:%d corr:%.6f", idx, v))
                return (fA, pts)
            case .blend(let mode):
                let out = V13VideoFilters.blendFrames(frameA: rgbaA, frameB: rgbaB, mode: mode)
                return (VideoFilterProcessor.makeBGRAFromPackedRGBA(out, width: fA.width, height: fA.height), pts)
            case .xfade(let transition, let duration, let offset):
                let progress = max(0.0, min(1.0, (pts - offset) / max(1e-6, duration)))
                let out = V13VideoFilters.xfadeFrames(
                    frameA: rgbaA, frameB: rgbaB, width: fA.width, height: fA.height,
                    progress: progress, transition: transition)
                return (VideoFilterProcessor.makeBGRAFromPackedRGBA(out, width: fA.width, height: fA.height), pts)
            case .alphamerge:
                let out = V13VideoFilters.mergeAlpha(rgb: rgbaA, alphaGray: rgbaB)
                return (VideoFilterProcessor.makeBGRAFromPackedRGBA(out, width: fA.width, height: fA.height), pts)
            case .stereo3d:
                let out = V13VideoFilters.renderAnaglyphStereo3D(leftRGBA: rgbaA, rightRGBA: rgbaB)
                return (VideoFilterProcessor.makeBGRAFromPackedRGBA(out, width: fA.width, height: fA.height), pts)
            case .xpsnr:
                let v = V14CreatorFilters.computeXPSNR(fA, fB)
                DiagnosticContext.current.emit(.info, String(format: "[xpsnr] n:%d xpsnr:%.4f dB", idx, v))
                return (fA, pts)
            }
        }

        func verifyCompleted() throws {
            try first.verifyCompleted()
            try second?.verifyCompleted()
        }
    }

    private final class ShowWavesVideoPuller: VideoFramePuller {
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage = false
        private let samples: [Float]
        private let samplesPerFrame: Int
        private let totalFrames: Int
        private var index = 0

        init(samples: [Float], sampleRate: Int, channels: Int, width: Int, height: Int, fps: Double) {
            self.samples = samples
            self.width = width
            self.height = height
            self.fps = fps
            self.samplesPerFrame = max(1, Int((Double(sampleRate) / fps).rounded()) * max(1, channels))
            self.totalFrames = max(1, (samples.count + samplesPerFrame - 1) / samplesPerFrame)
        }

        func nextFrame() async throws -> (buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double)? {
            guard index < totalFrames else { return nil }
            let start = index * samplesPerFrame
            let end = min(samples.count, start + samplesPerFrame)
            let slice = start < end ? Array(samples[start..<end]) : [Float](repeating: 0, count: 16)
            let rgba = V13VideoFilters.renderAudioWaveformRGBA(samples: slice, width: width, height: height)
            let pts = Double(index) / fps
            index += 1
            return (VideoFilterProcessor.makeBGRAFromPackedRGBA(rgba, width: width, height: height), pts)
        }

        func verifyCompleted() throws {}
    }

    private final class XStackPuller: VideoFramePuller {
        private let upstreams: [VideoFramePuller]
        private let cols: Int
        private let rows: Int
        private let cellW: Int
        private let cellH: Int
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage = false

        init(upstreams: [VideoFramePuller], cols: Int, rows: Int) {
            self.upstreams = upstreams
            self.cols = max(1, cols)
            self.rows = max(1, rows)
            self.cellW = upstreams.map(\.width).max() ?? 16
            self.cellH = upstreams.map(\.height).max() ?? 16
            self.width = self.cellW * self.cols
            self.height = self.cellH * self.rows
            self.fps = upstreams.first?.fps ?? 25.0
        }

        func nextFrame() async throws -> (buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double)? {
            var pulled: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)] = []
            for up in upstreams {
                guard let f = try await up.nextFrame() else { return nil }
                pulled.append(f)
            }
            guard let firstPTS = pulled.first?.1 else { return nil }
            var canvas = [UInt8](repeating: 0, count: width * height * 4)
            for i in stride(from: 3, to: canvas.count, by: 4) { canvas[i] = 255 }
            for (idx, item) in pulled.enumerated() where idx < cols * rows {
                let cx = idx % cols
                let cy = idx / cols
                let src = V14CreatorFilters.extractPackedBGRA(item.0)
                let copyW = min(cellW, item.0.width)
                let copyH = min(cellH, item.0.height)
                for y in 0..<copyH {
                    let sOff = y * item.0.width * 4
                    let dOff = ((cy * cellH + y) * width + cx * cellW) * 4
                    for b in 0..<(copyW * 4) { canvas[dOff + b] = src[sOff + b] }
                }
            }
            return (V14CreatorFilters.makePixelBufferBGRA(canvas, width: width, height: height), firstPTS)
        }

        func verifyCompleted() throws {
            for up in upstreams { try up.verifyCompleted() }
        }
    }

    private final class AudioVisualizerPuller: VideoFramePuller {
        enum Kind {
            case showspectrum
            case showspectrumpic
            case showwavespic
            case showvolume
        }
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage: Bool
        private let kind: Kind
        private let samples: [Float]
        private let channels: Int
        private let samplesPerFrame: Int
        private let totalFrames: Int
        private var index = 0

        init(kind: Kind, samples: [Float], sampleRate: Int, channels: Int, width: Int, height: Int, fps: Double) {
            self.kind = kind
            self.samples = samples
            self.channels = max(1, channels)
            self.width = width
            self.height = height
            self.fps = fps
            self.isSingleStaticImage = (kind == .showspectrumpic || kind == .showwavespic)
            self.samplesPerFrame = max(1, Int((Double(sampleRate) / max(1.0, fps)).rounded()) * self.channels)
            self.totalFrames =
                self.isSingleStaticImage
                ? 1 : max(1, (samples.count + self.samplesPerFrame - 1) / self.samplesPerFrame)
        }

        func nextFrame() async throws -> (buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double)? {
            guard index < totalFrames else { return nil }
            let pts = Double(index) / max(1.0, fps)
            let buf: vImage.PixelBuffer<vImage.Interleaved8x4>
            switch kind {
            case .showspectrumpic:
                buf = V14CreatorFilters.renderSpectrogramFrame(
                    samples: samples, channels: channels, width: width, height: height)
            case .showwavespic:
                buf = V14CreatorFilters.renderWavesPicFrame(
                    samples: samples, channels: channels, width: width, height: height)
            case .showspectrum:
                let start = index * samplesPerFrame
                let end = min(samples.count, start + max(samplesPerFrame, 2048 * channels))
                let slice = start < end ? Array(samples[start..<end]) : [Float](repeating: 0, count: 64)
                buf = V14CreatorFilters.renderSpectrogramFrame(
                    samples: slice, channels: channels, width: width, height: height)
            case .showvolume:
                let start = index * samplesPerFrame
                let end = min(samples.count, start + samplesPerFrame)
                let slice = start < end ? Array(samples[start..<end]) : [Float](repeating: 0, count: channels)
                buf = V14CreatorFilters.renderVolumeMeterFrame(
                    chunkSamples: slice, channels: channels, width: width, height: height)
            }
            index += 1
            return (buf, pts)
        }

        func verifyCompleted() throws {}
    }

    private final class V16AudioVisualizerPuller: VideoFramePuller {
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage = false
        private let kind: V16AudioAndVisualizers.VisualizerKind
        private let samples: [Float]
        private let sampleRate: Int
        private let channels: Int
        private let totalFrames: Int
        private var index = 0

        init(
            kind: V16AudioAndVisualizers.VisualizerKind,
            samples: [Float],
            sampleRate: Int,
            channels: Int,
            width: Int,
            height: Int,
            fps: Double
        ) {
            self.kind = kind
            self.samples = samples
            self.sampleRate = max(1, sampleRate)
            self.channels = max(1, channels)
            self.width = width
            self.height = height
            self.fps = max(1.0, fps)
            let dur = Double(samples.count / max(1, channels)) / Double(max(1, sampleRate))
            self.totalFrames = max(1, Int((dur * self.fps).rounded()))
        }

        func nextFrame() async throws -> (buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double)? {
            guard index < totalFrames else { return nil }
            let pts = Double(index) / fps
            let buf = V16AudioAndVisualizers.renderVisualizerFrame(
                kind: kind, samples: samples, sampleRate: sampleRate, channels: channels,
                frameIndex: index, fps: fps, width: width, height: height)
            index += 1
            return (buf, pts)
        }

        func verifyCompleted() throws {}
    }

    private final class GenericMultiVideoPuller: VideoFramePuller {
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage = false
        private let upstreams: [VideoFramePuller]
        private let combine:
            ([vImage.PixelBuffer<vImage.Interleaved8x4>], Int) -> vImage.PixelBuffer<vImage.Interleaved8x4>
        private var frameIndex = 0
        private var lastFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>?]

        init(
            upstreams: [VideoFramePuller],
            outWidth: Int? = nil,
            outHeight: Int? = nil,
            combine:
                @escaping ([vImage.PixelBuffer<vImage.Interleaved8x4>], Int) ->
                vImage.PixelBuffer<
                    vImage.Interleaved8x4
                >
        ) {
            self.upstreams = upstreams
            self.width = outWidth ?? (upstreams.first?.width ?? 16)
            self.height = outHeight ?? (upstreams.first?.height ?? 16)
            self.fps = upstreams.first?.fps ?? 25.0
            self.combine = combine
            self.lastFrames = Array(repeating: nil, count: upstreams.count)
        }

        func nextFrame() async throws -> (buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double)? {
            guard let firstUp = upstreams.first, let (f0, pts0) = try await firstUp.nextFrame() else {
                return nil
            }
            lastFrames[0] = f0
            var frames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = [f0]
            for i in 1..<upstreams.count {
                if let (fi, _) = try await upstreams[i].nextFrame() {
                    lastFrames[i] = fi
                    frames.append(fi)
                } else if let prev = lastFrames[i] {
                    frames.append(prev)
                } else {
                    frames.append(f0)
                }
            }
            let out = combine(frames, frameIndex)
            frameIndex += 1
            return (out, pts0)
        }

        func verifyCompleted() throws {
            for up in upstreams { try up.verifyCompleted() }
        }
    }

    private final class BufferedVideoListPuller: VideoFramePuller {
        let width: Int
        let height: Int
        let fps: Double
        let isSingleStaticImage: Bool
        private let frames: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)]
        private var index = 0

        init(frames: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)], width: Int, height: Int, fps: Double) {
            self.frames = frames
            self.width = width
            self.height = height
            self.fps = fps
            self.isSingleStaticImage = frames.count == 1
        }

        func nextFrame() async throws -> (buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double)? {
            guard index < frames.count else { return nil }
            let item = frames[index]
            index += 1
            return item
        }

        func verifyCompleted() throws {}
    }

    private final class ConcatVideoPuller: VideoFramePuller {
        private let upstreams: [VideoFramePuller]
        private var currentIndex = 0
        private var ptsOffset = 0.0
        private var lastEndPTS = 0.0

        var width: Int { upstreams.first?.width ?? 2 }
        var height: Int { upstreams.first?.height ?? 2 }
        var fps: Double { upstreams.first?.fps ?? 25.0 }
        let isSingleStaticImage = false

        init(upstreams: [VideoFramePuller]) {
            self.upstreams = upstreams
        }

        func nextFrame() async throws -> (
            buffer: vImage.PixelBuffer<vImage.Interleaved8x4>, pts: Double
        )? {
            while currentIndex < upstreams.count {
                if let (buf, pts) = try await upstreams[currentIndex].nextFrame() {
                    let absPTS = ptsOffset + pts
                    lastEndPTS = absPTS + (1.0 / max(1.0, upstreams[currentIndex].fps))
                    return (buf, absPTS)
                } else {
                    ptsOffset = lastEndPTS
                    currentIndex += 1
                }
            }
            return nil
        }

        func verifyCompleted() throws {
            for u in upstreams { try u.verifyCompleted() }
        }
    }

    // MARK: - DAG Execution

    private static func executeGraph(_ graph: FilterComplexGraph, job: TranscodeJob) async throws {
        var videoPads: [String: VideoFramePuller] = [:]
        var audioPads: [String: [Float]] = [:]
        let targetRate = job.sampleRate ?? 48_000
        let targetChannels = job.channels ?? 2

        func resolveVideoPad(_ pad: String) async throws -> VideoFramePuller {
            if let existing = videoPads[pad] { return existing }
            let inputIdx = parseInputIndex(from: pad)
            guard inputIdx < job.inputs.count else {
                throw FFmpegError.noMatchingStream(pad)
            }
            let streamIdx = parseStreamSubIndex(from: pad)
            let puller = try await openVideoPuller(
                for: job.inputs[inputIdx], streamIndex: streamIdx, maxFrames: nil)
            videoPads[pad] = puller
            return puller
        }

        func resolveAudioPad(_ pad: String) async throws -> [Float] {
            if let existing = audioPads[pad] { return existing }
            let inputIdx = parseInputIndex(from: pad)
            guard inputIdx < job.inputs.count else {
                throw FFmpegError.noMatchingStream(pad)
            }
            let samples = try await AudioPipeline.decodeInputToFloatSamples(
                input: job.inputs[inputIdx],
                sampleRate: targetRate,
                channels: targetChannels
            )
            audioPads[pad] = samples
            return samples
        }

        var lastVideoPad: String?
        var lastAudioPad: String?
        var autoOutIdx = 0

        for node in graph.nodes {
            let outPadName: String
            if let explicit = node.outputPads.first {
                outPadName = explicit
            } else {
                autoOutIdx += 1
                outPadName = "__out_\(autoOutIdx)"
            }

            switch node.op {
            case .videoFilter(let filters):
                let inPad = node.inputPads.first ?? "0:v"
                let upstream = try await resolveVideoPad(inPad)
                videoPads[outPadName] = FilteredVideoPuller(upstream: upstream, filters: filters)
                lastVideoPad = outPadName

            case .audioFilter(let filters):
                let inPad = node.inputPads.first ?? "0:a"
                var samples = try await resolveAudioPad(inPad)
                let dsp = AudioDSPProcessor(
                    filters: filters, sampleRate: Double(targetRate), channels: targetChannels)
                if !dsp.isIdentity {
                    dsp.process(&samples)
                    samples.append(contentsOf: dsp.flush())
                }
                audioPads[outPadName] = samples
                lastAudioPad = outPadName

            case .overlay(let xExpr, let yExpr, let enableExpr, let shortest):
                let basePad = node.inputPads.count > 0 ? node.inputPads[0] : "0:v"
                let topPad = node.inputPads.count > 1 ? node.inputPads[1] : "1:v"
                let base = try await resolveVideoPad(basePad)
                let top = try await resolveVideoPad(topPad)
                videoPads[outPadName] = OverlayPuller(
                    base: base,
                    top: top,
                    xExpr: xExpr,
                    yExpr: yExpr,
                    enableExpr: enableExpr,
                    shortest: shortest || job.shortest
                )
                lastVideoPad = outPadName

            case .hstack(let count, let shortest):
                let pads = node.inputPads.isEmpty ? (0..<count).map { "\($0):v" } : node.inputPads
                var pullers: [VideoFramePuller] = []
                for p in pads.prefix(count) {
                    pullers.append(try await resolveVideoPad(p))
                }
                guard pullers.count == count else {
                    throw FFmpegError.invalidArguments("hstack requires \(count) inputs")
                }
                videoPads[outPadName] = StackPuller(
                    upstreams: pullers, horizontal: true, shortest: shortest || job.shortest)
                lastVideoPad = outPadName

            case .vstack(let count, let shortest):
                let pads = node.inputPads.isEmpty ? (0..<count).map { "\($0):v" } : node.inputPads
                var pullers: [VideoFramePuller] = []
                for p in pads.prefix(count) {
                    pullers.append(try await resolveVideoPad(p))
                }
                guard pullers.count == count else {
                    throw FFmpegError.invalidArguments("vstack requires \(count) inputs")
                }
                videoPads[outPadName] = StackPuller(
                    upstreams: pullers, horizontal: false, shortest: shortest || job.shortest)
                lastVideoPad = outPadName

            case .concat(let count, let hasVideo, let hasAudio):
                if hasVideo && hasAudio && node.outputPads.count >= 2 {
                    let vOut = node.outputPads[0]
                    let aOut = node.outputPads[1]
                    var vPullers: [VideoFramePuller] = []
                    var aCombined: [Float] = []
                    for i in 0..<count {
                        let vPad = (2 * i < node.inputPads.count) ? node.inputPads[2 * i] : "\(i):v"
                        let aPad = (2 * i + 1 < node.inputPads.count) ? node.inputPads[2 * i + 1] : "\(i):a"
                        vPullers.append(try await resolveVideoPad(vPad))
                        aCombined.append(contentsOf: try await resolveAudioPad(aPad))
                    }
                    videoPads[vOut] = ConcatVideoPuller(upstreams: vPullers)
                    audioPads[aOut] = aCombined
                    lastVideoPad = vOut
                    lastAudioPad = aOut
                } else if hasVideo {
                    let pads = node.inputPads.filter { !$0.contains(":a") }
                    var pullers: [VideoFramePuller] = []
                    for i in 0..<count {
                        let pad = i < pads.count ? pads[i] : "\(i):v"
                        pullers.append(try await resolveVideoPad(pad))
                    }
                    videoPads[outPadName] = ConcatVideoPuller(upstreams: pullers)
                    lastVideoPad = outPadName
                    if hasAudio {
                        var aCombined: [Float] = []
                        for i in 0..<count {
                            aCombined.append(contentsOf: try await resolveAudioPad("\(i):a"))
                        }
                        audioPads["__concat_a_\(outPadName)"] = aCombined
                        lastAudioPad = "__concat_a_\(outPadName)"
                    }
                } else if hasAudio {
                    var combined: [Float] = []
                    for i in 0..<count {
                        let pad = i < node.inputPads.count ? node.inputPads[i] : "\(i):a"
                        combined.append(contentsOf: try await resolveAudioPad(pad))
                    }
                    audioPads[outPadName] = combined
                    lastAudioPad = outPadName
                }

            case .amix(let count, let durationMode):
                let pads = node.inputPads.isEmpty ? (0..<count).map { "\($0):a" } : node.inputPads
                var tracks: [[Float]] = []
                for p in pads.prefix(count) {
                    tracks.append(try await resolveAudioPad(p))
                }
                guard tracks.count == count else {
                    throw FFmpegError.invalidArguments("amix requires \(count) inputs")
                }
                let targetLen: Int =
                    switch durationMode {
                    case .longest: tracks.map(\.count).max() ?? 0
                    case .shortest: tracks.map(\.count).min() ?? 0
                    case .first: tracks.first?.count ?? 0
                    }
                var mixed = [Float](repeating: 0, count: targetLen)
                let scale = 1.0 / Float(count)
                for samples in tracks {
                    let limit = min(targetLen, samples.count)
                    for i in 0..<limit {
                        mixed[i] += samples[i] * scale
                    }
                }
                audioPads[outPadName] = mixed
                lastAudioPad = outPadName

            case .amerge(let count):
                let pads = node.inputPads.isEmpty ? (0..<count).map { "\($0):a" } : node.inputPads
                var tracks: [[Float]] = []
                for p in pads.prefix(count) {
                    tracks.append(try await resolveAudioPad(p))
                }
                guard tracks.count == count else {
                    throw FFmpegError.invalidArguments("amerge requires \(count) inputs")
                }
                let minFrames = tracks.map { $0.count / max(1, targetChannels) }.min() ?? 0
                var merged = [Float](repeating: 0, count: minFrames * targetChannels)
                for f in 0..<minFrames {
                    for c in 0..<targetChannels {
                        let srcTrack = tracks[c % tracks.count]
                        merged[f * targetChannels + c] = srcTrack[f * targetChannels + (c % targetChannels)]
                    }
                }
                audioPads[outPadName] = merged
                lastAudioPad = outPadName

            case .channelsplit:
                let inPad = node.inputPads.first ?? "0:a"
                let src = try await resolveAudioPad(inPad)
                let frames = src.count / max(1, targetChannels)
                var left = [Float](repeating: 0, count: frames * targetChannels)
                var right = [Float](repeating: 0, count: frames * targetChannels)
                for f in 0..<frames {
                    let lVal = src[f * targetChannels]
                    let rVal = targetChannels > 1 ? src[f * targetChannels + 1] : lVal
                    for c in 0..<targetChannels {
                        left[f * targetChannels + c] = lVal
                        right[f * targetChannels + c] = rVal
                    }
                }
                let leftPad = node.outputPads.count > 0 ? node.outputPads[0] : outPadName
                let rightPad = node.outputPads.count > 1 ? node.outputPads[1] : "\(outPadName)_right"
                audioPads[leftPad] = left
                audioPads[rightPad] = right
                lastAudioPad = leftPad

            case .psnr, .ssim, .msad, .corr, .blend, .xfade, .alphamerge, .stereo3d:
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:v"
                let first = try await resolveVideoPad(padA)
                let second: VideoFramePuller?
                if case .stereo3d = node.op, node.inputPads.count < 2, job.inputs.count < 2 {
                    second = nil
                } else {
                    let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:v"
                    second = try await resolveVideoPad(padB)
                }
                let dualOp: DualVideoOpPuller.Op =
                    switch node.op {
                    case .psnr: .psnr
                    case .ssim: .ssim
                    case .msad: .msad
                    case .corr: .corr
                    case .blend(let mode): .blend(mode: mode)
                    case .xfade(let transition, let duration, let offset):
                        .xfade(transition: transition, duration: duration, offset: offset)
                    case .alphamerge: .alphamerge
                    default: .stereo3d
                    }
                videoPads[outPadName] = DualVideoOpPuller(first: first, second: second, op: dualOp)
                lastVideoPad = outPadName

            case .amultiply:
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:a"
                let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:a"
                let a = try await resolveAudioPad(padA)
                let b = try await resolveAudioPad(padB)
                audioPads[outPadName] = V13AudioDSP.multiplyAudio(a, b)
                lastAudioPad = outPadName

            case .acrossfade(let durationSeconds):
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:a"
                let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:a"
                let a = try await resolveAudioPad(padA)
                let b = try await resolveAudioPad(padB)
                let overlap = max(1, Int((durationSeconds * Double(targetRate)).rounded())) * targetChannels
                audioPads[outPadName] = V13AudioDSP.crossfadeAudio(a, b, overlapSamples: overlap)
                lastAudioPad = outPadName

            case .apsnr, .asdr, .asisdr, .axcorrelate:
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:a"
                let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:a"
                let a = try await resolveAudioPad(padA)
                let b = try await resolveAudioPad(padB)
                switch node.op {
                case .apsnr:
                    let v = V13AudioDSP.computeAudioPSNR(a, b)
                    DiagnosticContext.current.emit(.info, String(format: "[apsnr] psnr:%.4f dB", v))
                case .asdr:
                    let v = V13AudioDSP.computeAudioSDR(a, b)
                    DiagnosticContext.current.emit(.info, String(format: "[asdr] sdr:%.4f dB", v))
                case .asisdr:
                    let v = V13AudioDSP.computeAudioSISDR(a, b)
                    DiagnosticContext.current.emit(.info, String(format: "[asisdr] sisdr:%.4f dB", v))
                default:
                    let v = V13AudioDSP.computeCrossCorrelation(a, b)
                    DiagnosticContext.current.emit(.info, String(format: "[axcorrelate] corr:%.6f", v))
                }
                audioPads[outPadName] = a
                lastAudioPad = outPadName

            case .showwaves(let w, let h, let fps):
                let inPad = node.inputPads.first ?? "0:a"
                let samples = try await resolveAudioPad(inPad)
                videoPads[outPadName] = ShowWavesVideoPuller(
                    samples: samples, sampleRate: targetRate, channels: targetChannels,
                    width: w, height: h, fps: fps)
                lastVideoPad = outPadName

            case .xstack(let n, let cols, let rows):
                var ups: [VideoFramePuller] = []
                for idx in 0..<n {
                    let pad = idx < node.inputPads.count ? node.inputPads[idx] : "\(idx):v"
                    ups.append(try await resolveVideoPad(pad))
                }
                videoPads[outPadName] = XStackPuller(upstreams: ups, cols: cols, rows: rows)
                lastVideoPad = outPadName

            case .xpsnr:
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:v"
                let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:v"
                let upA = try await resolveVideoPad(padA)
                let upB = try await resolveVideoPad(padB)
                videoPads[outPadName] = DualVideoOpPuller(first: upA, second: upB, op: .xpsnr)
                lastVideoPad = outPadName

            case .sidechaincompress(let thr, let ratio, let atk, let rel, let makeup):
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:a"
                let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:a"
                let main = try await resolveAudioPad(padA)
                let sc = try await resolveAudioPad(padB)
                audioPads[outPadName] = V14CreatorFilters.applySidechainCompress(
                    main: main, sidechain: sc, sampleRate: Double(targetRate), channels: targetChannels,
                    threshold: thr, ratio: ratio, attackMs: atk, releaseMs: rel, makeup: makeup)
                lastAudioPad = outPadName

            case .sidechaingate(let thr, let ratio, let atk, let rel):
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:a"
                let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:a"
                let main = try await resolveAudioPad(padA)
                let sc = try await resolveAudioPad(padB)
                audioPads[outPadName] = V14CreatorFilters.applySidechainGate(
                    main: main, sidechain: sc, sampleRate: Double(targetRate), channels: targetChannels,
                    threshold: thr, ratio: ratio, attackMs: atk, releaseMs: rel)
                lastAudioPad = outPadName

            case .anlms(let order, let mu, let eps):
                let padA = node.inputPads.count > 0 ? node.inputPads[0] : "0:a"
                let padB = node.inputPads.count > 1 ? node.inputPads[1] : "1:a"
                let primary = try await resolveAudioPad(padA)
                let ref = try await resolveAudioPad(padB)
                audioPads[outPadName] = V14CreatorFilters.applyANLMS(
                    primary: primary, reference: ref, order: order, mu: mu, eps: eps)
                lastAudioPad = outPadName

            case .showspectrum(let w, let h, let fps):
                let inPad = node.inputPads.first ?? "0:a"
                let samples = try await resolveAudioPad(inPad)
                videoPads[outPadName] = AudioVisualizerPuller(
                    kind: .showspectrum, samples: samples, sampleRate: targetRate, channels: targetChannels,
                    width: w, height: h, fps: fps)
                lastVideoPad = outPadName

            case .showspectrumpic(let w, let h):
                let inPad = node.inputPads.first ?? "0:a"
                let samples = try await resolveAudioPad(inPad)
                videoPads[outPadName] = AudioVisualizerPuller(
                    kind: .showspectrumpic, samples: samples, sampleRate: targetRate, channels: targetChannels,
                    width: w, height: h, fps: 1.0)
                lastVideoPad = outPadName

            case .showwavespic(let w, let h):
                let inPad = node.inputPads.first ?? "0:a"
                let samples = try await resolveAudioPad(inPad)
                videoPads[outPadName] = AudioVisualizerPuller(
                    kind: .showwavespic, samples: samples, sampleRate: targetRate, channels: targetChannels,
                    width: w, height: h, fps: 1.0)
                lastVideoPad = outPadName

            case .showvolume(let w, let h, let fps):
                let inPad = node.inputPads.first ?? "0:a"
                let samples = try await resolveAudioPad(inPad)
                videoPads[outPadName] = AudioVisualizerPuller(
                    kind: .showvolume, samples: samples, sampleRate: targetRate, channels: targetChannels,
                    width: w, height: h, fps: fps)
                lastVideoPad = outPadName

            case .v16Visualizer(let kind, let w, let h, let fps):
                let inPad = node.inputPads.first ?? "0:a"
                let samples = try await resolveAudioPad(inPad)
                videoPads[outPadName] = V16AudioVisualizerPuller(
                    kind: kind, samples: samples, sampleRate: targetRate, channels: targetChannels,
                    width: w, height: h, fps: fps)
                lastVideoPad = outPadName

            case .anlmf(let order, let mu, let eps):
                let a = try await resolveAudioPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:a")
                let b = try await resolveAudioPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:a")
                audioPads[outPadName] = V16AudioAndVisualizers.applyANLMF(
                    primary: a, reference: b, order: order, mu: mu, eps: eps)
                lastAudioPad = outPadName

            case .arls(let order, let lam, let delta):
                let a = try await resolveAudioPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:a")
                let b = try await resolveAudioPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:a")
                audioPads[outPadName] = V16AudioAndVisualizers.applyARLS(
                    primary: a, reference: b, order: order, lambda: lam, delta: delta)
                lastAudioPad = outPadName

            case .aap(let order, let proj, let mu, let eps):
                let a = try await resolveAudioPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:a")
                let b = try await resolveAudioPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:a")
                audioPads[outPadName] = V16AudioAndVisualizers.applyAAP(
                    primary: a, reference: b, order: order, projection: proj, mu: mu, eps: eps)
                lastAudioPad = outPadName

            case .acrossover(let splits):
                let src = try await resolveAudioPad(node.inputPads.first ?? "0:a")
                let bands = V16AudioAndVisualizers.applyCrossover(
                    samples: src, sampleRate: Double(targetRate), channels: targetChannels, splitFrequencies: splits)
                for (bIdx, band) in bands.enumerated() {
                    let pad = bIdx < node.outputPads.count ? node.outputPads[bIdx] : "\(outPadName)_\(bIdx)"
                    audioPads[pad] = band
                }
                lastAudioPad = node.outputPads.first ?? "\(outPadName)_0"

            case .headphone:
                let main = try await resolveAudioPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:a")
                var hrtfs: [[Float]] = []
                for idx in 1..<max(2, node.inputPads.count) {
                    let pad = idx < node.inputPads.count ? node.inputPads[idx] : "1:a"
                    if let ir = try? await resolveAudioPad(pad) { hrtfs.append(ir) }
                }
                audioPads[outPadName] = V16AudioAndVisualizers.applyHeadphoneHRTF(
                    main: main, hrtfStreams: hrtfs, channels: targetChannels)
                lastAudioPad = outPadName

            case .join(let n), .ainterleave(let n):
                var tracks: [[Float]] = []
                let count = max(1, node.inputPads.isEmpty ? n : node.inputPads.count)
                for i in 0..<count {
                    let pad = i < node.inputPads.count ? node.inputPads[i] : "\(i):a"
                    tracks.append(try await resolveAudioPad(pad))
                }
                let maxLen = tracks.map(\.count).max() ?? 0
                var merged = [Float](repeating: 0, count: maxLen)
                if case .join = node.op {
                    let frames = maxLen / max(1, targetChannels)
                    for f in 0..<frames {
                        for c in 0..<targetChannels {
                            let tr = tracks[c % tracks.count]
                            let idx = f * targetChannels + (c % targetChannels)
                            merged[f * targetChannels + c] = idx < tr.count ? tr[idx] : 0
                        }
                    }
                } else {
                    merged = tracks.flatMap { $0 }
                }
                audioPads[outPadName] = merged
                lastAudioPad = outPadName

            case .asplit(let outputs):
                let src = try await resolveAudioPad(node.inputPads.first ?? "0:a")
                let count = max(outputs, node.outputPads.count)
                for i in 0..<count {
                    let pad = i < node.outputPads.count ? node.outputPads[i] : "\(outPadName)_\(i)"
                    audioPads[pad] = src
                }
                lastAudioPad = node.outputPads.first ?? "\(outPadName)_0"

            case .aselect(let expr):
                let src = try await resolveAudioPad(node.inputPads.first ?? "0:a")
                let frames = src.count / max(1, targetChannels)
                var kept: [Float] = []
                for f in 0..<frames {
                    let t = Double(f) / Double(max(1, targetRate))
                    let ctx = FilterExpr.Context(variables: ["n": Double(f), "t": t, "pts": Double(f)])
                    if expr.evaluate(in: ctx) != 0 {
                        let base = f * targetChannels
                        for c in 0..<targetChannels { kept.append(src[base + c]) }
                    }
                }
                audioPads[outPadName] = kept.isEmpty ? src : kept
                lastAudioPad = outPadName

            case .asegment:
                let src = try await resolveAudioPad(node.inputPads.first ?? "0:a")
                let mid = (src.count / max(1, targetChannels) / 2) * targetChannels
                let p0 = node.outputPads.count > 0 ? node.outputPads[0] : outPadName
                let p1 = node.outputPads.count > 1 ? node.outputPads[1] : "\(outPadName)_1"
                audioPads[p0] = Array(src.prefix(mid))
                audioPads[p1] = Array(src.dropFirst(mid))
                lastAudioPad = p0

            case .astreamselect(let n, let mapIdx):
                let count = max(1, node.inputPads.isEmpty ? n : node.inputPads.count)
                let chosen = min(count - 1, max(0, mapIdx))
                let pad = chosen < node.inputPads.count ? node.inputPads[chosen] : "\(chosen):a"
                audioPads[outPadName] = try await resolveAudioPad(pad)
                lastAudioPad = outPadName

            case .haldclut, .lut2, .multiply, .maskedthreshold, .midequalizer, .hysteresis,
                .convolve, .deconvolve, .xcorrelate, .varblur, .morpho, .framepack,
                .freezeframes, .gainmap, .identity, .vif, .ssim360, .libvmaf:
                let upA = try await resolveVideoPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:v")
                let upB = try await resolveVideoPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:v")
                var outW: Int? = nil
                var outH: Int? = nil
                if case .framepack(let fmt) = node.op {
                    if fmt.lowercased() == "tab" {
                        outW = upA.width
                        outH = upA.height * 2
                    } else {
                        outW = upA.width * 2
                        outH = upA.height
                    }
                }
                let capturedOp = node.op
                let vmafState: V18VMAFFilter.EvaluatorState? =
                    if case .libvmaf(let opts) = node.op { V18VMAFFilter.EvaluatorState(options: opts) } else { nil }
                videoPads[outPadName] = GenericMultiVideoPuller(
                    upstreams: [upA, upB], outWidth: outW, outHeight: outH
                ) { frames, fIdx in
                    let a = frames[0]
                    let b = frames[1]
                    switch capturedOp {
                    case .haldclut: return V16MultiStreamFilters.applyHaldCLUT(base: a, clut: b)
                    case .lut2(let expr): return V16MultiStreamFilters.applyLUT2(first: a, second: b, expr: expr)
                    case .multiply(let sc, let off):
                        return V16MultiStreamFilters.applyMultiply(first: a, second: b, scale: sc, offset: off)
                    case .maskedthreshold(let thr):
                        return V16MultiStreamFilters.applyMaskedThreshold(source: a, reference: b, threshold: thr)
                    case .midequalizer: return V16MultiStreamFilters.applyMidEqualizer(first: a, second: b)
                    case .hysteresis(let thr):
                        return V16MultiStreamFilters.applyHysteresis(base: a, alt: b, threshold: thr)
                    case .convolve: return V16MultiStreamFilters.applyDual2DFFT(first: a, second: b, mode: "convolve")
                    case .deconvolve:
                        return V16MultiStreamFilters.applyDual2DFFT(first: a, second: b, mode: "deconvolve")
                    case .xcorrelate:
                        return V16MultiStreamFilters.applyDual2DFFT(first: a, second: b, mode: "xcorrelate")
                    case .varblur(let lo, let hi):
                        return V16MultiStreamFilters.applyVarBlur(source: a, radiusMap: b, minR: lo, maxR: hi)
                    case .morpho(let m):
                        return V16MultiStreamFilters.applyMorpho(source: a, structure: b, mode: m)
                    case .framepack(let fmt):
                        return V16MultiStreamFilters.applyFramePack(left: a, right: b, format: fmt)
                    case .freezeframes(let first, let last, _):
                        return (fIdx >= first && fIdx <= last) ? b : a
                    case .gainmap: return V16MultiStreamFilters.applyGainMap(base: a, alternate: b)
                    case .identity:
                        let score = V16MultiStreamFilters.computeIdentity(first: a, second: b)
                        DiagnosticContext.current.emit(
                            .info, String(format: "[identity] frame:%d score:%.6f", fIdx, score))
                        return a
                    case .vif:
                        let score = V16MultiStreamFilters.computeVIF(reference: a, distorted: b)
                        DiagnosticContext.current.emit(.info, String(format: "[vif] frame:%d score:%.6f", fIdx, score))
                        return a
                    case .ssim360:
                        let score = V16MultiStreamFilters.computeSSIM360(first: a, second: b)
                        DiagnosticContext.current.emit(
                            .info, String(format: "[ssim360] frame:%d ssim:%.6f", fIdx, score))
                        return a
                    case .libvmaf:
                        if let st = vmafState {
                            let m = st.evaluate(distorted: a, reference: b, frameIndex: fIdx)
                            st.flushLogIfNeeded()
                            DiagnosticContext.current.emit(
                                .info,
                                String(
                                    format: "[libvmaf] frame:%d vmaf:%.4f adm2:%.4f vif0:%.4f motion2:%.4f",
                                    fIdx, m.vmaf, m.adm2, m.vifScale0, m.motion2))
                        }
                        return a
                    default: return a
                    }
                }
                lastVideoPad = outPadName

            case .maskedmerge, .maskedclamp, .maskedmin, .maskedmax, .displace, .remap, .colormap:
                let up0 = try await resolveVideoPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:v")
                let up1 = try await resolveVideoPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:v")
                let up2 = try await resolveVideoPad(node.inputPads.count > 2 ? node.inputPads[2] : "2:v")
                let capturedOp = node.op
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: [up0, up1, up2]) { frames, _ in
                    switch capturedOp {
                    case .maskedmerge:
                        return V16MultiStreamFilters.applyMaskedMerge(
                            base: frames[0], overlay: frames[1], mask: frames[2])
                    case .maskedclamp(let u, let o):
                        return V16MultiStreamFilters.applyMaskedClamp(
                            base: frames[0], dark: frames[1], bright: frames[2], undershoot: u, overshoot: o)
                    case .maskedmin:
                        return V16MultiStreamFilters.applyMaskedMinMax(
                            source: frames[0], f1: frames[1], f2: frames[2], pickMax: false)
                    case .maskedmax:
                        return V16MultiStreamFilters.applyMaskedMinMax(
                            source: frames[0], f1: frames[1], f2: frames[2], pickMax: true)
                    case .displace(let edge):
                        return V16MultiStreamFilters.applyDisplace(
                            source: frames[0], xMap: frames[1], yMap: frames[2], edgeMode: edge)
                    case .remap:
                        return V16MultiStreamFilters.applyRemap(source: frames[0], xMap: frames[1], yMap: frames[2])
                    default:
                        return V16MultiStreamFilters.applyColorMap(
                            source: frames[0], srcPalette: frames[1], dstPalette: frames[2])
                    }
                }
                lastVideoPad = outPadName

            case .mix(let n, let weights):
                let count = max(2, node.inputPads.isEmpty ? n : node.inputPads.count)
                var ups: [VideoFramePuller] = []
                for i in 0..<count {
                    ups.append(try await resolveVideoPad(i < node.inputPads.count ? node.inputPads[i] : "\(i):v"))
                }
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: ups) { frames, _ in
                    V16MultiStreamFilters.applyMix(frames: frames, weights: weights)
                }
                lastVideoPad = outPadName

            case .xmedian(let n, let p):
                let count = max(2, node.inputPads.isEmpty ? n : node.inputPads.count)
                var ups: [VideoFramePuller] = []
                for i in 0..<count {
                    ups.append(try await resolveVideoPad(i < node.inputPads.count ? node.inputPads[i] : "\(i):v"))
                }
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: ups) { frames, _ in
                    V16MultiStreamFilters.applyXMedian(frames: frames, percentile: p)
                }
                lastVideoPad = outPadName

            case .guided(let r, let e):
                let up0 = try await resolveVideoPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:v")
                var ups: [VideoFramePuller] = [up0]
                if node.inputPads.count > 1 {
                    ups.append(try await resolveVideoPad(node.inputPads[1]))
                }
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: ups) { frames, _ in
                    V16MultiStreamFilters.applyGuidedFilter(
                        source: frames[0], guide: frames.count > 1 ? frames[1] : nil, radius: r, eps: e)
                }
                lastVideoPad = outPadName

            case .limitdiff(let thr):
                let up0 = try await resolveVideoPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:v")
                let up1 = try await resolveVideoPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:v")
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: [up0, up1]) { frames, _ in
                    V16MultiStreamFilters.applyLimitDiff(source: frames[0], reference: frames[1], threshold: thr)
                }
                lastVideoPad = outPadName

            case .mergeplanes(let n):
                let count = max(1, node.inputPads.isEmpty ? n : node.inputPads.count)
                var ups: [VideoFramePuller] = []
                for i in 0..<count {
                    ups.append(try await resolveVideoPad(i < node.inputPads.count ? node.inputPads[i] : "\(i):v"))
                }
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: ups) { frames, _ in
                    V16MultiStreamFilters.applyMergePlanes(frames: frames)
                }
                lastVideoPad = outPadName

            case .interleave(let n):
                let count = max(2, node.inputPads.isEmpty ? n : node.inputPads.count)
                var ups: [VideoFramePuller] = []
                for i in 0..<count {
                    ups.append(try await resolveVideoPad(i < node.inputPads.count ? node.inputPads[i] : "\(i):v"))
                }
                videoPads[outPadName] = ConcatVideoPuller(upstreams: ups)
                lastVideoPad = outPadName

            case .bm3d(let sigma):
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: [up0]) { frames, _ in
                    V16MultiStreamFilters.applyBM3D(source: frames[0], sigma: sigma)
                }
                lastVideoPad = outPadName

            case .fieldmatch:
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: [up0]) { frames, _ in
                    V16BroadcastVideoFilters.applyESTDIF(frames[0])
                }
                lastVideoPad = outPadName

            case .decimate(let cycle):
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                var kept: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)] = []
                var idx = 0
                while let frame = try await up0.nextFrame() {
                    if idx % cycle != cycle - 1 { kept.append(frame) }
                    idx += 1
                }
                videoPads[outPadName] = BufferedVideoListPuller(
                    frames: kept, width: up0.width, height: up0.height, fps: up0.fps)
                lastVideoPad = outPadName

            case .signature:
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                videoPads[outPadName] = GenericMultiVideoPuller(upstreams: [up0]) { frames, fIdx in
                    _ = V16MultiStreamFilters.computeVideoSignature(frames[0], frameIndex: fIdx)
                    return frames[0]
                }
                lastVideoPad = outPadName

            case .split(let outputs):
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                var allFrames: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)] = []
                while let f = try await up0.nextFrame() { allFrames.append(f) }
                let count = max(outputs, node.outputPads.count)
                for i in 0..<count {
                    let pad = i < node.outputPads.count ? node.outputPads[i] : "\(outPadName)_\(i)"
                    videoPads[pad] = BufferedVideoListPuller(
                        frames: allFrames, width: up0.width, height: up0.height, fps: up0.fps)
                }
                lastVideoPad = node.outputPads.first ?? "\(outPadName)_0"

            case .select(let expr):
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                var kept: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)] = []
                var idx = 0
                while let (buf, pts) = try await up0.nextFrame() {
                    let ctx = FilterExpr.Context(variables: ["n": Double(idx), "t": pts, "pts": pts])
                    if expr.evaluate(in: ctx) != 0 { kept.append((buf, pts)) }
                    idx += 1
                }
                videoPads[outPadName] = BufferedVideoListPuller(
                    frames: kept, width: up0.width, height: up0.height, fps: up0.fps)
                lastVideoPad = outPadName

            case .segment:
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                var allFrames: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)] = []
                while let f = try await up0.nextFrame() { allFrames.append(f) }
                let mid = allFrames.count / 2
                let p0 = node.outputPads.count > 0 ? node.outputPads[0] : outPadName
                let p1 = node.outputPads.count > 1 ? node.outputPads[1] : "\(outPadName)_1"
                videoPads[p0] = BufferedVideoListPuller(
                    frames: Array(allFrames.prefix(max(1, mid))), width: up0.width, height: up0.height, fps: up0.fps)
                videoPads[p1] = BufferedVideoListPuller(
                    frames: Array(allFrames.dropFirst(mid)), width: up0.width, height: up0.height, fps: up0.fps)
                lastVideoPad = p0

            case .scale2ref:
                let mainUp = try await resolveVideoPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:v")
                let refUp = try await resolveVideoPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:v")
                let refW = refUp.width
                let refH = refUp.height
                var refFrames: [(vImage.PixelBuffer<vImage.Interleaved8x4>, Double)] = []
                while let f = try await refUp.nextFrame() { refFrames.append(f) }
                let scaledMain = GenericMultiVideoPuller(upstreams: [mainUp], outWidth: refW, outHeight: refH) {
                    frames, _ in
                    let dst = vImage.PixelBuffer<vImage.Interleaved8x4>(width: refW, height: refH)
                    frames[0].scale(destination: dst)
                    return dst
                }
                let p0 = node.outputPads.count > 0 ? node.outputPads[0] : outPadName
                let p1 = node.outputPads.count > 1 ? node.outputPads[1] : "\(outPadName)_ref"
                videoPads[p0] = scaledMain
                videoPads[p1] = BufferedVideoListPuller(
                    frames: refFrames, width: refW, height: refH, fps: refUp.fps)
                lastVideoPad = p0

            case .feedback:
                let up0 = try await resolveVideoPad(node.inputPads.first ?? "0:v")
                let p0 = node.outputPads.count > 0 ? node.outputPads[0] : outPadName
                videoPads[p0] = up0
                lastVideoPad = p0

            case .streamselect(let n, let mapIdx):
                let count = max(1, node.inputPads.isEmpty ? n : node.inputPads.count)
                let chosen = min(count - 1, max(0, mapIdx))
                let pad = chosen < node.inputPads.count ? node.inputPads[chosen] : "\(chosen):v"
                videoPads[outPadName] = try await resolveVideoPad(pad)
                lastVideoPad = outPadName

            case .spectrumsynth:
                let magUp = try await resolveVideoPad(node.inputPads.count > 0 ? node.inputPads[0] : "0:v")
                let phaseUp = try await resolveVideoPad(node.inputPads.count > 1 ? node.inputPads[1] : "1:v")
                var magFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
                var phaseFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
                while let (m, _) = try await magUp.nextFrame() { magFrames.append(m) }
                while let (p, _) = try await phaseUp.nextFrame() { phaseFrames.append(p) }
                let mono = V16MultiStreamFilters.synthesizeSpectrumToAudio(
                    magnitudeFrames: magFrames, phaseFrames: phaseFrames, sampleRate: targetRate)
                var interleaved = [Float](repeating: 0, count: mono.count * targetChannels)
                for f in 0..<mono.count {
                    for c in 0..<targetChannels { interleaved[f * targetChannels + c] = mono[f] }
                }
                audioPads[outPadName] = interleaved
                lastAudioPad = outPadName
            }
        }

        var selectedVideo: VideoFramePuller?
        var selectedAudio: [Float]?

        if !job.maps.isEmpty {
            for m in job.maps {
                let clean = m.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                if let v = videoPads[clean] {
                    selectedVideo = v
                } else if let a = audioPads[clean] {
                    selectedAudio = a
                }
            }
        }
        if selectedVideo == nil, let lv = lastVideoPad, !job.disableVideo {
            selectedVideo = videoPads[lv]
        }
        if selectedAudio == nil, let la = lastAudioPad, !job.disableAudio {
            selectedAudio = audioPads[la]
        }

        if let postAF = job.audioFilterGraph, var audio = selectedAudio {
            let filters = try AudioFilter.parseChain(postAF)
            let dsp = AudioDSPProcessor(
                filters: filters, sampleRate: Double(targetRate), channels: targetChannels)
            if !dsp.isIdentity {
                dsp.process(&audio)
                audio.append(contentsOf: dsp.flush())
                selectedAudio = audio
            }
        }

        if let videoPuller = selectedVideo {
            try await writeOutput(
                video: videoPuller,
                audio: selectedAudio,
                sampleRate: targetRate,
                channels: targetChannels,
                job: job
            )
            try videoPuller.verifyCompleted()
        } else if let audio = selectedAudio {
            try await writeAudioOnly(
                samples: audio, sampleRate: targetRate, channels: targetChannels, job: job)
        } else {
            throw FFmpegError.mediaFailure("filter_complex produced no output streams.")
        }
    }

    // MARK: - Output Writers

    private static func writeOutput(
        video: VideoFramePuller,
        audio: [Float]?,
        sampleRate: Int,
        channels: Int,
        job: TranscodeJob
    ) async throws {
        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()
        let extraFilters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(
            filters: extraFilters, explicitOutputSize: job.outputDimensions)
        let fps = job.outputFrameRate ?? processor.targetFPS(defaultFPS: video.fps) ?? video.fps

        // Image / GIF output
        if ImageFormatPipeline.imageExtensions.contains(outExt) {
            if outExt == "gif" && !job.outputPath.contains("%") {
                var frames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
                var idx = 0
                while let (buf, pts) = try await video.nextFrame() {
                    if let maxF = job.maxVideoFrames, idx >= maxF { break }
                    frames.append(processor.processBuffer(buf, timeSeconds: pts, frameIndex: idx))
                    idx += 1
                }
                let data = try ImageFormatPipeline.encodeAnimatedGIF(framesBGRA: frames, fps: fps)
                try await writeDataStaged(data, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
            if job.outputPath.contains("%") {
                var idx = 0
                while let (buf, pts) = try await video.nextFrame() {
                    if let maxF = job.maxVideoFrames, idx >= maxF { break }
                    let proc = processor.processBuffer(buf, timeSeconds: pts, frameIndex: idx)
                    let data = try processor.encodeImage(from: proc, formatExtension: outExt)
                    let path = formatSequencePath(pattern: job.outputPath, index: idx + 1)
                    try await writeDataStaged(data, to: path, overwrite: job.overwriteExisting)
                    idx += 1
                }
                return
            }
            guard let (first, pts) = try await video.nextFrame() else {
                throw FFmpegError.mediaFailure("No video frames produced by -filter_complex.")
            }
            let proc = processor.processBuffer(first, timeSeconds: pts, frameIndex: 0)
            let data = try processor.encodeImage(from: proc, formatExtension: outExt)
            try await writeDataStaged(data, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        // Rawvideo output
        if outExt == "rawvideo" {
            let outFormat = job.outputPixelFormat ?? .rgba
            let inDims = try VideoDimensions(width: video.width, height: video.height)
            let targetDims = processor.outputDimensions(for: inDims)
            let (fd, shouldClose) = try OutputStaging.openWritableDescriptor(
                path: job.outputPath, overwrite: job.overwriteExisting)
            defer { if shouldClose { try? fd.close() } }

            var bgraBytes = [UInt8](repeating: 0, count: targetDims.width * targetDims.height * 4)
            var outBytes = [UInt8](
                repeating: 0,
                count: outFormat.frameByteCount(width: targetDims.width, height: targetDims.height))
            var idx = 0
            while let (buf, pts) = try await video.nextFrame() {
                if let maxF = job.maxVideoFrames, idx >= maxF { break }
                let proc = processor.processBuffer(buf, timeSeconds: pts, frameIndex: idx)
                copyBGRAPixelBuffer(
                    proc, into: &bgraBytes, width: targetDims.width, height: targetDims.height)
                try RawPixelPipeline.convertFrame(
                    src: bgraBytes.span, srcFormat: .bgra, srcDims: targetDims,
                    dst: &outBytes, dstFormat: outFormat, dstDims: targetDims
                )
                try RawPixelPipeline.writeAll(outBytes.span.bytes, to: fd)
                idx += 1
            }
            return
        }

        // Non-AVFoundation target container staging (.mkv, .webm, .ts, .m2ts, .m3u8, .hls)
        if ["mkv", "webm", "ts", "m2ts", "mpegts", "m3u8", "hls"].contains(outExt) {
            let tempDir = FileManager.default.temporaryDirectory
                .appending(component: "swift-ffmpeg-fc-" + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let stagedMOV = tempDir.appending(component: "staged.mov")
            try await writeContainerMOVorMP4(
                video: video,
                processor: processor,
                fps: fps,
                audio: audio,
                sampleRate: sampleRate,
                channels: channels,
                destination: stagedMOV,
                fileType: .mov,
                overwrite: true,
                job: job
            )
            var muxJob = job
            muxJob.inputs = [InputSpec(path: stagedMOV.path(percentEncoded: false))]
            muxJob.videoCodec = "copy"
            muxJob.audioCodec = "copy"
            muxJob.videoFilterGraph = nil
            muxJob.audioFilterGraph = nil
            muxJob.filterComplex = nil
            if outExt == "mkv" || outExt == "webm" {
                try await MatroskaContainer.muxFromAsset(job: muxJob)
            } else if outExt == "m3u8" || outExt == "hls" {
                try await MpegTSContainer.muxHLS(job: muxJob)
            } else {
                try await MpegTSContainer.muxFromAsset(job: muxJob)
            }
            return
        }

        guard
            let destination = try OutputStaging.prepareDestination(
                path: job.outputPath, overwrite: job.overwriteExisting, allowPipe: false)
        else {
            throw FFmpegError.outputCancelledExisting(job.outputPath)
        }
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        try await writeContainerMOVorMP4(
            video: video,
            processor: processor,
            fps: fps,
            audio: audio,
            sampleRate: sampleRate,
            channels: channels,
            destination: destination,
            fileType: fileType,
            overwrite: job.overwriteExisting,
            job: job
        )
    }

    private static func writeContainerMOVorMP4(
        video: VideoFramePuller,
        processor: VideoFilterProcessor,
        fps: Double,
        audio: [Float]?,
        sampleRate: Int,
        channels: Int,
        destination: URL,
        fileType: AVFileType,
        overwrite: Bool?,
        job: TranscodeJob
    ) async throws {
        let inDims = try VideoDimensions(width: video.width, height: video.height)
        let outDims = processor.outputDimensions(for: inDims)
        let codecType = try MediaWriterConfig.resolveAVVideoCodecType(job.videoCodec ?? "h264")
        let videoSettings = MediaWriterConfig.buildVideoOutputSettings(
            codecType: codecType,
            width: outDims.width,
            height: outDims.height,
            bitrate: job.videoBitrate,
            quality: job.videoQuality,
            profile: job.videoProfile,
            level: job.videoLevel,
            preset: job.preset
        )

        let audioCodec = job.audioCodec ?? ((fileType == .mov) ? "aac" : "aac")
        let encodeRate =
            (audioCodec.lowercased() == "opus")
            ? AudioPipeline.snapOpusSampleRate(sampleRate) : sampleRate
        let audioSamples: [Float]? =
            if let rawAudio = audio, encodeRate != sampleRate {
                try AudioPipeline.resampleFloatSamples(
                    rawAudio,
                    fromRate: sampleRate,
                    fromChannels: channels,
                    toRate: encodeRate,
                    toChannels: channels
                )
            } else {
                audio
            }

        try await OutputStaging.stageAndPublish(to: destination, overwrite: overwrite) { staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            writer.shouldOptimizeForNetworkUse = job.optimizeForNetworkUse && !job.fragmentedMP4
            if job.fragmentedMP4 {
                writer.movieFragmentInterval = CMTime(seconds: 2.0, preferredTimescale: 600)
            }
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)

            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            let attrs = MediaWriterConfig.buildPixelBufferAttributes(
                width: outDims.width, height: outDims.height, allowIOSurface: true)
            let vReceiver = writer.inputPixelBufferReceiver(for: vInput, pixelBufferAttributes: attrs)

            var aReceiver: AVAssetWriterInput.SampleBufferReceiver?
            if audioSamples != nil {
                let aSettings = try AudioPipeline.audioOutputSettings(
                    codecName: audioCodec,
                    sampleRate: encodeRate,
                    channels: channels,
                    bitrate: job.audioBitrate
                )
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
                aReceiver = writer.inputReceiver(for: aInput)
            }

            try writer.start()
            writer.startSession(atSourceTime: .zero)

            let timescale: Int32 = 60_000
            let step = Int64((Double(timescale) / max(1.0, fps)).rounded())
            var videoFramesWritten = 0
            while let (buf, rawPTS) = try await video.nextFrame() {
                if let maxF = job.maxVideoFrames, videoFramesWritten >= maxF { break }
                let proc = processor.processBuffer(buf, timeSeconds: rawPTS, frameIndex: videoFramesWritten)
                let mutablePB = try MediaWriterConfig.buildMutablePixelBuffer(
                    width: outDims.width, height: outDims.height)
                mutablePB.withUnsafeBuffer { dstBuf in
                    processor.render(proc, into: dstBuf)
                }
                let ro = CVReadOnlyPixelBuffer(mutablePB)
                let outPTS = CMTime(value: Int64(videoFramesWritten) * step, timescale: timescale)
                try await vReceiver.append(ro, with: outPTS)
                videoFramesWritten += 1
            }
            vReceiver.finish()

            if let aReceiver, let aData = audioSamples, !aData.isEmpty {
                let maxAudioByShortest: Int? =
                    job.shortest
                    ? Int(((Double(videoFramesWritten) / max(1.0, fps)) * Double(encodeRate)).rounded())
                    : nil
                let totalFrames = min(aData.count / max(1, channels), maxAudioByShortest ?? Int.max)
                try await appendFloatAudio(
                    samples: aData,
                    totalFrames: totalFrames,
                    sampleRate: encodeRate,
                    channels: channels,
                    to: aReceiver
                )
                aReceiver.finish()
            } else {
                aReceiver?.finish()
            }

            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed in filter_complex.")
            }
        }
    }

    private static func writeAudioOnly(
        samples: [Float],
        sampleRate: Int,
        channels: Int,
        job: TranscodeJob
    ) async throws {
        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()
        if let fmt = AudioSampleFormat(ffmpegFormat: outExt) {
            let (fd, shouldClose) = try OutputStaging.openWritableDescriptor(
                path: job.outputPath, overwrite: job.overwriteExisting)
            defer { if shouldClose { try? fd.close() } }
            var scratch = AudioPipeline.PCMWriteScratch()
            try samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                try AudioPipeline.writeConvertedFloatSamples(
                    floatPtr: base,
                    sampleCount: buf.count,
                    volumeGain: 1.0,
                    targetFormat: fmt,
                    scratch: &scratch,
                    outputFD: fd
                )
            }
        } else {
            let totalFrames = samples.count / max(1, channels)
            var offset = 0
            try await TranscodePipeline.writeFloatAudioContainer(
                totalFrames: totalFrames,
                sampleRate: sampleRate,
                channels: channels,
                destination: URL(filePath: job.outputPath),
                formatExtension: outExt,
                job: job
            ) { frameCount in
                let sampleCount = frameCount * channels
                let end = min(samples.count, offset + sampleCount)
                let slice = Array(samples[offset..<end])
                offset = end
                return slice
            }
        }
    }

    // MARK: - Helpers

    private static func openVideoPuller(
        for input: InputSpec,
        streamIndex: Int,
        maxFrames: Int?
    ) async throws -> VideoFramePuller {
        if input.format == "lavfi" {
            let src = try LavfiSourceKind.parse(input.path)
            switch src {
            case .testsrc(let dims, let fps, let dur),
                .testsrc2(let dims, let fps, let dur),
                .smptebars(let dims, let fps, let dur),
                .rgbtestsrc(let dims, let fps, let dur),
                .color(_, let dims, let fps, let dur),
                .pattern(_, let dims, let fps, let dur), .coreimagesrc(_, let dims, let fps, let dur):
                let actualDur = input.durationSeconds ?? dur
                let loopedDur =
                    (input.streamLoop ?? 0) > 0 ? actualDur * Double((input.streamLoop ?? 0) + 1) : actualDur
                return LavfiVideoPuller(
                    src: src, dims: dims, fps: input.frameRate ?? fps, duration: loopedDur,
                    maxFrames: maxFrames)
            default:
                throw FFmpegError.mediaFailure("lavfi source '\(input.path)' is not a video source.")
            }
        }

        let ext = (input.format ?? URL(filePath: input.path).pathExtension).lowercased()
        if input.format == "image2" || ImageFormatPipeline.imageExtensions.contains(ext) {
            let urls = ImageFormatPipeline.resolveSequenceInputs(
                pattern: input.path, startNumber: input.startNumber)
            guard !urls.isEmpty else {
                throw FFmpegError.inputNotFound(input.path)
            }
            var frames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
            for url in urls {
                frames.append(contentsOf: try ImageFormatPipeline.decodeImageFramesBGRA(url: url))
            }
            return StaticImagePuller(
                frames: frames,
                fps: input.frameRate ?? 25.0,
                duration: input.durationSeconds,
                loop: input.streamLoop
            )
        }

        return try await AssetVideoPuller.open(input: input, streamIndex: streamIndex)
    }

    /// Vectorized Porter-Duff `source-over` compositing on straight BGRA pixel buffers with clipped ROI bounds.
    private static func compositeStraightAlphaROI(
        base: vImage.PixelBuffer<vImage.Interleaved8x4>,
        overlay: vImage.PixelBuffer<vImage.Interleaved8x4>,
        x: Int,
        y: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: base.width, height: base.height)
        base.copy(to: dest)

        let srcX0 = max(0, -x)
        let srcY0 = max(0, -y)
        let dstX0 = max(0, x)
        let dstY0 = max(0, y)
        let roiW = min(base.width - dstX0, overlay.width - srcX0)
        let roiH = min(base.height - dstY0, overlay.height - srcY0)
        guard roiW > 0, roiH > 0 else { return dest }

        let premulTop = vImage.PixelBuffer<vImage.Interleaved8x4>(width: roiW, height: roiH)
        let premulDst = vImage.PixelBuffer<vImage.Interleaved8x4>(width: roiW, height: roiH)
        let blended = vImage.PixelBuffer<vImage.Interleaved8x4>(width: roiW, height: roiH)
        let unpremul = vImage.PixelBuffer<vImage.Interleaved8x4>(width: roiW, height: roiH)

        overlay.withUnsafeVImageBuffer { ovBuf in
            dest.withUnsafeVImageBuffer { dstBuf in
                guard let oBase = ovBuf.data, let dBase = dstBuf.data else { return }
                var ovROI = vImage_Buffer(
                    data: oBase.advanced(by: srcY0 * ovBuf.rowBytes + srcX0 * 4),
                    height: vImagePixelCount(roiH),
                    width: vImagePixelCount(roiW),
                    rowBytes: ovBuf.rowBytes
                )
                var dstROI = vImage_Buffer(
                    data: dBase.advanced(by: dstY0 * dstBuf.rowBytes + dstX0 * 4),
                    height: vImagePixelCount(roiH),
                    width: vImagePixelCount(roiW),
                    rowBytes: dstBuf.rowBytes
                )

                premulTop.withUnsafeVImageBuffer { ptBuf in
                    premulDst.withUnsafeVImageBuffer { pdBuf in
                        blended.withUnsafeVImageBuffer { blBuf in
                            unpremul.withUnsafeVImageBuffer { upBuf in
                                var pTop = ptBuf
                                var pDst = pdBuf
                                var pBlend = blBuf
                                var uOut = upBuf
                                _ = vImagePremultiplyData_RGBA8888(&ovROI, &pTop, vImage_Flags(kvImageNoFlags))
                                _ = vImagePremultiplyData_RGBA8888(&dstROI, &pDst, vImage_Flags(kvImageNoFlags))
                                _ = vImagePremultipliedAlphaBlend_BGRA8888(
                                    &pTop, &pDst, &pBlend, vImage_Flags(kvImageNoFlags))
                                _ = vImageUnpremultiplyData_RGBA8888(&pBlend, &uOut, vImage_Flags(kvImageNoFlags))

                                guard let uBase = uOut.data else { return }
                                let copyBytes = roiW * 4
                                for row in 0..<roiH {
                                    memcpy(
                                        dBase.advanced(by: (dstY0 + row) * dstBuf.rowBytes + dstX0 * 4),
                                        uBase.advanced(by: row * uOut.rowBytes),
                                        copyBytes
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        return dest
    }

    private static func appendFloatAudio(
        samples: [Float],
        totalFrames: Int,
        sampleRate: Int,
        channels: Int,
        to receiver: AVAssetWriterInput.SampleBufferReceiver
    ) async throws {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard let desc else { return }

        var written = 0
        while written < totalFrames {
            let chunkFrames = min(4096, totalFrames - written)
            let start = written * channels
            let end = min(samples.count, start + chunkFrames * channels)
            guard end > start else { break }
            let slice = Array(samples[start..<end])
            let actualFrames = slice.count / max(1, channels)
            if let sb = TranscodePipeline.makeFloatPCMSampleBuffer(
                samples: slice,
                frameCount: actualFrames,
                startFrame: written,
                sampleRate: sampleRate,
                channels: channels,
                formatDescription: desc
            ) {
                try await receiver.append(sb)
            }
            written += actualFrames
        }
    }

    private static func parseInputIndex(from pad: String) -> Int {
        let first = pad.split(separator: ":").first.map(String.init) ?? pad
        return Int(first) ?? 0
    }

    private static func parseStreamSubIndex(from pad: String) -> Int {
        let parts = pad.split(separator: ":")
        if parts.count >= 3, let idx = Int(parts[2]) { return idx }
        return 0
    }

    private static func writeDataStaged(_ data: Data, to path: String, overwrite: Bool?) async throws {
        guard
            let dest = try OutputStaging.prepareDestination(
                path: path, overwrite: overwrite, allowPipe: true)
        else {
            FileHandle.standardOutput.write(data)
            return
        }
        try await OutputStaging.stageAndPublish(to: dest, overwrite: overwrite) { staged in
            try data.write(to: staged, options: .atomic)
        }
    }

    private static func copyBGRAPixelBuffer(
        _ buffer: vImage.PixelBuffer<vImage.Interleaved8x4>,
        into dst: inout [UInt8],
        width: Int,
        height: Int
    ) {
        let rowBytes = width * 4
        buffer.withUnsafeVImageBuffer { srcBuf in
            dst.withUnsafeMutableBytes { dstRaw in
                guard let sBase = srcBuf.data, let dBase = dstRaw.baseAddress else { return }
                for y in 0..<height {
                    memcpy(
                        dBase.advanced(by: y * rowBytes), sBase.advanced(by: y * srcBuf.rowBytes), rowBytes)
                }
            }
        }
    }
}
