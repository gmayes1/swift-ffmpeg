import Accelerate
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum VideoFilter: Sendable {
    case null
    case scale(widthExpr: FilterExpr, heightExpr: FilterExpr)
    case crop(widthExpr: FilterExpr, heightExpr: FilterExpr, xExpr: FilterExpr?, yExpr: FilterExpr?)
    case pad(
        widthExpr: FilterExpr, heightExpr: FilterExpr, xExpr: FilterExpr?, yExpr: FilterExpr?,
        rgba: (UInt8, UInt8, UInt8, UInt8))
    case hflip
    case vflip
    case transpose(mode: Int)
    case rotate(angleExpr: FilterExpr, rgba: (UInt8, UInt8, UInt8, UInt8))
    case eq(brightness: Double, contrast: Double, saturation: Double, gamma: Double)
    case colorchannelmixer(matrix: [Double])
    case hue(degrees: Double, saturation: Double, brightness: Double)
    case negate
    case unsharp(lx: Int, ly: Int, amount: Double)
    case gblur(sigma: Double)
    case boxblur(radius: Double)
    case drawbox(
        xExpr: FilterExpr, yExpr: FilterExpr, widthExpr: FilterExpr, heightExpr: FilterExpr,
        rgba: (UInt8, UInt8, UInt8, UInt8), thickness: Int)
    case fade(
        isFadeOut: Bool, startSeconds: Double, durationSeconds: Double,
        rgba: (UInt8, UInt8, UInt8, UInt8)?)
    case setpts(factor: Double)
    case yadif
    case vignette(angle: Double)
    case colorkey(rgba: (UInt8, UInt8, UInt8, UInt8), similarity: Double, blend: Double)
    case curves(preset: String)
    case lutrgb(rExpr: FilterExpr?, gExpr: FilterExpr?, bExpr: FilterExpr?)
    case edgedetect
    case drawtext(
        text: String, xExpr: FilterExpr, yExpr: FilterExpr, fontSize: Double, fontName: String,
        rgba: (UInt8, UInt8, UInt8, UInt8))
    case lenscorrection(k1: Double, k2: Double)
    case chromashift(cbh: Int, crh: Int)
    case colorbalance(rs: Double, gs: Double, bs: Double)
    case colorlevels(rimin: Double, rimax: Double, gimin: Double, gimax: Double, bimin: Double, bimax: Double)
    case histeq
    case avgblur(sizeX: Int)
    case extractplanes(plane: String)
    case fillborders(left: Int, right: Int, top: Int, bottom: Int)
    case deband(threshold: Double)
    case shuffleplanes(map0: Int, map1: Int, map2: Int, map3: Int)
    case erosion
    case dilation
    case sobel
    case noise(strength: Int)
    case prewitt
    case roberts
    case threshold(level: UInt8)
    case posterize(levels: Int)
    case solarize(threshold: UInt8)
    case kirsch
    case laplacian
    case emboss
    case despill(type: String)
    case monochrome(cb: Double, cr: Double)
    case exposure(ev: Double)
    case median
    case cas(strength: Double)
    case scharr
    case convolution(kernel: [Int16], divisor: Int32)
    case inflate
    case deflate
    case limiter(minVal: UInt8, maxVal: UInt8)
    case colorcontrast(rc: Double, gc: Double, bc: Double)
    case colorize(hue: Double, saturation: Double)
    case colortemperature(kelvin: Double)
    case vibrance(intensity: Double)
    case scroll(horizontal: Double, vertical: Double)
    case swapuv
    case drawgrid(width: Int, height: Int, thickness: Int, rgba: (UInt8, UInt8, UInt8, UInt8))
    case bilateral
    case hqdn3d
    case signalstats
    case cropdetect
    case blackdetect(threshold: Double)
    case blurdetect
    case copy
    case setdar
    case setsar
    case showinfo
    case bwdif
    case weave
    case separatefields
    case premultiply
    case unpremultiply
    case alphaextract
    case pseudocolor
    case chromahold(rgba: (UInt8, UInt8, UInt8, UInt8), similarity: Double)
    case dblur
    case colorcorrect(rl: Double, bl: Double, rh: Double, bh: Double)
    case geq(expr: FilterExpr)
    case lut(expr: FilterExpr)
    case coreimage(filterName: String)
    case tonemap(mode: String, peak: Float)
    case epx
    case pixelize(blockW: Int, blockH: Int)
    case lumakey(threshold: Double, tolerance: Double)
    case rgbashift(rh: Int, gh: Int, bh: Int)
    case normalize
    case grayworld
    case delogo(x: Int, y: Int, w: Int, h: Int)
    case metadataPassthrough(name: String)
    case format(RawPixelFormat)
    case fps(Double)

    public static func parseChain(_ graph: String?) throws -> [VideoFilter] {
        guard let graph, !graph.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        var result: [VideoFilter] = []
        for rawItem in FilterGraphTokenizer.splitTopLevel(graph, delimiter: ",") {
            let item = rawItem.trimmingCharacters(in: .whitespacesAndNewlines)
            if item.isEmpty { continue }
            let (name, argString) = FilterGraphTokenizer.splitFilterSpec(item)
            let (positional, kv) = FilterGraphTokenizer.parseArgs(argString)

            switch name {
            case "null":
                result.append(.null)
            case "hflip":
                result.append(.hflip)
            case "vflip":
                result.append(.vflip)
            case "negate":
                result.append(.negate)
            case "yadif":
                result.append(.yadif)

            case "transpose":
                let valStr = kv["dir"] ?? positional.first ?? (argString.isEmpty ? "1" : argString)
                let mode = Int(valStr) ?? -1
                guard (0...3).contains(mode) else {
                    throw FFmpegError.unsupportedFilter("transpose=\(argString)")
                }
                result.append(.transpose(mode: mode))

            case "scale":
                let wRaw = kv["w"] ?? kv["width"] ?? (positional.count > 0 ? positional[0] : nil)
                let hRaw = kv["h"] ?? kv["height"] ?? (positional.count > 1 ? positional[1] : nil)
                guard let wStr = wRaw, let hStr = hRaw else {
                    throw FFmpegError.unsupportedFilter("scale=\(argString)")
                }
                let wExpr = try FilterExpr.parse(wStr)
                let hExpr = try FilterExpr.parse(hStr)
                if wExpr.isConstant && hExpr.isConstant {
                    let w = Int(wExpr.evaluate(in: .init()).rounded())
                    let h = Int(hExpr.evaluate(in: .init()).rounded())
                    guard w > 0 || w == -1 || w == -2,
                        h > 0 || h == -1 || h == -2,
                        !(w < 0 && h < 0)
                    else {
                        throw FFmpegError.unsupportedFilter("scale=\(argString)")
                    }
                }
                result.append(.scale(widthExpr: wExpr, heightExpr: hExpr))

            case "crop":
                let wRaw =
                    kv["w"] ?? kv["out_w"] ?? kv["ow"] ?? (positional.count > 0 ? positional[0] : nil)
                let hRaw =
                    kv["h"] ?? kv["out_h"] ?? kv["oh"] ?? (positional.count > 1 ? positional[1] : nil)
                guard let wStr = wRaw, let hStr = hRaw else {
                    throw FFmpegError.unsupportedFilter("crop=\(argString)")
                }
                let wExpr = try FilterExpr.parse(wStr)
                let hExpr = try FilterExpr.parse(hStr)
                if wExpr.isConstant && wExpr.evaluate(in: .init()) <= 0 {
                    throw FFmpegError.unsupportedFilter("crop=\(argString)")
                }
                if hExpr.isConstant && hExpr.evaluate(in: .init()) <= 0 {
                    throw FFmpegError.unsupportedFilter("crop=\(argString)")
                }
                let xRaw = kv["x"] ?? (positional.count > 2 ? positional[2] : nil)
                let yRaw = kv["y"] ?? (positional.count > 3 ? positional[3] : nil)
                let xExpr = try xRaw.map(FilterExpr.parse)
                let yExpr = try yRaw.map(FilterExpr.parse)
                result.append(.crop(widthExpr: wExpr, heightExpr: hExpr, xExpr: xExpr, yExpr: yExpr))

            case "pad":
                let wRaw =
                    kv["w"] ?? kv["width"] ?? kv["ow"] ?? (positional.count > 0 ? positional[0] : nil)
                let hRaw =
                    kv["h"] ?? kv["height"] ?? kv["oh"] ?? (positional.count > 1 ? positional[1] : nil)
                guard let wStr = wRaw, let hStr = hRaw else {
                    throw FFmpegError.unsupportedFilter("pad=\(argString)")
                }
                let wExpr = try FilterExpr.parse(wStr)
                let hExpr = try FilterExpr.parse(hStr)
                let xRaw = kv["x"] ?? (positional.count > 2 ? positional[2] : nil)
                let yRaw = kv["y"] ?? (positional.count > 3 ? positional[3] : nil)
                let xExpr = try xRaw.map(FilterExpr.parse)
                let yExpr = try yRaw.map(FilterExpr.parse)
                let colorRaw = kv["color"] ?? kv["c"] ?? (positional.count > 4 ? positional[4] : "black")
                result.append(
                    .pad(
                        widthExpr: wExpr,
                        heightExpr: hExpr,
                        xExpr: xExpr,
                        yExpr: yExpr,
                        rgba: parseColorRGBA(colorRaw)
                    ))

            case "rotate":
                let angleRaw = kv["angle"] ?? kv["a"] ?? positional.first ?? "0"
                let angleExpr = try FilterExpr.parse(angleRaw)
                let fill = kv["fillcolor"] ?? kv["c"] ?? "black"
                result.append(.rotate(angleExpr: angleExpr, rgba: parseColorRGBA(fill)))

            case "eq":
                var brightness = 0.0
                var contrast = 1.0
                var saturation = 1.0
                var gamma = 1.0
                for (k, v) in kv {
                    guard let val = Double(v) else {
                        throw FFmpegError.unsupportedFilter("eq=\(argString)")
                    }
                    switch k {
                    case "brightness": brightness = max(-1.0, min(1.0, val))
                    case "contrast": contrast = max(-1000.0, min(1000.0, val))
                    case "saturation": saturation = max(0.0, min(3.0, val))
                    case "gamma": gamma = max(0.1, min(10.0, val))
                    default: throw FFmpegError.unsupportedFilter("eq parameter '\(k)'")
                    }
                }
                result.append(
                    .eq(brightness: brightness, contrast: contrast, saturation: saturation, gamma: gamma))

            case "sepia":
                result.append(
                    .colorchannelmixer(matrix: [
                        0.393, 0.769, 0.189, 0.0,
                        0.349, 0.686, 0.168, 0.0,
                        0.272, 0.534, 0.131, 0.0,
                        0.0, 0.0, 0.0, 1.0,
                    ]))

            case "colorchannelmixer":
                let keys = [
                    "rr", "rg", "rb", "ra",
                    "gr", "gg", "gb", "ga",
                    "br", "bg", "bb", "ba",
                    "ar", "ag", "ab", "aa",
                ]
                var mat: [Double] = [
                    1, 0, 0, 0,
                    0, 1, 0, 0,
                    0, 0, 1, 0,
                    0, 0, 0, 1,
                ]
                for (k, v) in kv {
                    guard let idx = keys.firstIndex(of: k), let val = Double(v) else {
                        throw FFmpegError.unsupportedFilter("colorchannelmixer=\(argString)")
                    }
                    mat[idx] = max(-2.0, min(2.0, val))
                }
                result.append(.colorchannelmixer(matrix: mat))

            case "hue":
                let hDeg = kv["h"].flatMap(Double.init) ?? 0.0
                let sat = kv["s"].flatMap(Double.init) ?? 1.0
                let br = kv["b"].flatMap(Double.init) ?? 0.0
                result.append(.hue(degrees: hDeg, saturation: sat, brightness: br))

            case "unsharp":
                let lxRaw = kv["luma_msize_x"] ?? kv["lx"] ?? (positional.count > 0 ? positional[0] : nil)
                let lyRaw = kv["luma_msize_y"] ?? kv["ly"] ?? (positional.count > 1 ? positional[1] : nil)
                let laRaw = kv["luma_amount"] ?? kv["la"] ?? (positional.count > 2 ? positional[2] : nil)
                let lxVal = lxRaw.flatMap(Int.init) ?? 5
                let lyVal = lyRaw.flatMap(Int.init) ?? lxVal
                let amt = laRaw.flatMap(Double.init) ?? 1.0
                let oddX = max(3, min(13, lxVal | 1))
                let oddY = max(3, min(13, lyVal | 1))
                result.append(.unsharp(lx: oddX, ly: oddY, amount: max(-2.0, min(5.0, amt))))

            case "gblur":
                let sigma = kv["sigma"].flatMap(Double.init) ?? positional.first.flatMap(Double.init) ?? 1.0
                result.append(.gblur(sigma: max(0.0, sigma)))

            case "boxblur":
                let rStr = kv["luma_radius"] ?? kv["lr"] ?? positional.first ?? "2"
                let radius = Double(rStr) ?? 2.0
                result.append(.boxblur(radius: max(1.0, radius)))

            case "drawbox":
                let xRaw = kv["x"] ?? (positional.count > 0 ? positional[0] : "0")
                let yRaw = kv["y"] ?? (positional.count > 1 ? positional[1] : "0")
                let wRaw = kv["w"] ?? kv["width"] ?? (positional.count > 2 ? positional[2] : "32")
                let hRaw = kv["h"] ?? kv["height"] ?? (positional.count > 3 ? positional[3] : "32")
                let colorRaw = kv["color"] ?? kv["c"] ?? (positional.count > 4 ? positional[4] : "black")
                let thickRaw = kv["t"] ?? kv["thickness"] ?? (positional.count > 5 ? positional[5] : "3")
                let thickLower = thickRaw.lowercased()
                let thickness =
                    (thickLower == "fill" || thickLower == "max")
                    ? -1
                    : max(1, Int(thickRaw) ?? 3)
                result.append(
                    .drawbox(
                        xExpr: try FilterExpr.parse(xRaw),
                        yExpr: try FilterExpr.parse(yRaw),
                        widthExpr: try FilterExpr.parse(wRaw),
                        heightExpr: try FilterExpr.parse(hRaw),
                        rgba: parseColorRGBA(colorRaw),
                        thickness: thickness
                    ))

            case "fade":
                let type = (kv["t"] ?? kv["type"] ?? "in").lowercased()
                let st = (kv["st"] ?? kv["start_time"]).flatMap(Double.init) ?? 0.0
                let dur = (kv["d"] ?? kv["duration"]).flatMap(Double.init) ?? 1.0
                let fadeRGBA = (kv["color"] ?? kv["c"]).map(parseColorRGBA)
                result.append(
                    .fade(
                        isFadeOut: type == "out",
                        startSeconds: st,
                        durationSeconds: max(0.001, dur),
                        rgba: fadeRGBA
                    ))

            case "setpts":
                let exprText = FilterGraphTokenizer.stripOuterQuotes(
                    argString.trimmingCharacters(in: .whitespaces))
                if exprText.uppercased().contains("PTS-STARTPTS") {
                    result.append(.setpts(factor: 1.0))
                } else if !exprText.isEmpty {
                    let parsed = try FilterExpr.parse(exprText)
                    let val = parsed.evaluate(
                        in: .videoFilter(
                            inWidth: 1, inHeight: 1, timeSeconds: 1.0, pts: 1.0, startPTS: 0.0, timebase: 1.0))
                    guard val.isFinite && val > 0 else {
                        throw FFmpegError.unsupportedFilter("setpts=\(argString)")
                    }
                    result.append(.setpts(factor: max(0.05, val)))
                } else {
                    result.append(.setpts(factor: 1.0))
                }

            case "format":
                let fmtRaw = kv["pix_fmts"] ?? positional.first ?? argString
                guard let pf = RawPixelFormat(ffmpegName: fmtRaw.trimmingCharacters(in: .whitespaces))
                else {
                    throw FFmpegError.unsupportedFilter("format=\(argString)")
                }
                result.append(.format(pf))

            case "fps":
                let valStr = kv["fps"] ?? positional.first ?? argString
                guard let rate = CLIParser.parseFrameRate(valStr), rate > 0 else {
                    throw FFmpegError.unsupportedFilter("fps=\(argString)")
                }
                result.append(.fps(rate))

            case "vignette":
                let angleRaw = kv["angle"] ?? kv["a"] ?? positional.first ?? "PI/5"
                let angleVal = (try? FilterExprEvaluator.evaluate(angleRaw, in: .init())) ?? (Double.pi / 5.0)
                result.append(.vignette(angle: max(0.05, min(Double.pi / 2.0, angleVal))))

            case "colorkey", "chromakey":
                let colorRaw = kv["color"] ?? kv["c"] ?? positional.first ?? "green"
                let sim =
                    (kv["similarity"] ?? (positional.count > 1 ? positional[1] : nil)).flatMap(Double.init) ?? 0.05
                let blend = (kv["blend"] ?? (positional.count > 2 ? positional[2] : nil)).flatMap(Double.init) ?? 0.0
                result.append(
                    .colorkey(
                        rgba: parseColorRGBA(colorRaw),
                        similarity: max(0.001, min(1.0, sim)),
                        blend: max(0.0, min(1.0, blend))
                    ))

            case "curves":
                let preset = (kv["preset"] ?? kv["p"] ?? positional.first ?? "vintage").lowercased()
                result.append(.curves(preset: preset))

            case "lutrgb":
                let rExpr = try kv["r"].map(FilterExpr.parse)
                let gExpr = try kv["g"].map(FilterExpr.parse)
                let bExpr = try kv["b"].map(FilterExpr.parse)
                result.append(.lutrgb(rExpr: rExpr, gExpr: gExpr, bExpr: bExpr))

            case "edgedetect":
                result.append(.edgedetect)

            case "drawtext":
                let text = kv["text"] ?? positional.first ?? ""
                let xRaw = kv["x"] ?? "10"
                let yRaw = kv["y"] ?? "10"
                let fontSize = (kv["fontsize"] ?? kv["size"]).flatMap(Double.init) ?? 24.0
                let fontName = kv["font"] ?? "Helvetica"
                let colorRaw = kv["fontcolor"] ?? kv["color"] ?? "white"
                result.append(
                    .drawtext(
                        text: text,
                        xExpr: try FilterExpr.parse(xRaw),
                        yExpr: try FilterExpr.parse(yRaw),
                        fontSize: max(6.0, min(256.0, fontSize)),
                        fontName: fontName,
                        rgba: parseColorRGBA(colorRaw)
                    )
                )

            case "lenscorrection":
                let k1 = kv["k1"].flatMap(Double.init) ?? 0.0
                let k2 = kv["k2"].flatMap(Double.init) ?? 0.0
                result.append(.lenscorrection(k1: max(-1.0, min(1.0, k1)), k2: max(-1.0, min(1.0, k2))))

            case "chromashift":
                let cbh = kv["cbh"].flatMap(Int.init) ?? 2
                let crh = kv["crh"].flatMap(Int.init) ?? -2
                result.append(.chromashift(cbh: max(-64, min(64, cbh)), crh: max(-64, min(64, crh))))

            case "colorbalance":
                let rs = Double(kv["rs"] ?? kv["rm"] ?? "0") ?? 0
                let gs = Double(kv["gs"] ?? kv["gm"] ?? "0") ?? 0
                let bs = Double(kv["bs"] ?? kv["bm"] ?? "0") ?? 0
                result.append(.colorbalance(rs: rs, gs: gs, bs: bs))

            case "colorlevels":
                let rimin = Double(kv["rimin"] ?? "0") ?? 0
                let rimax = Double(kv["rimax"] ?? "1") ?? 1
                let gimin = Double(kv["gimin"] ?? "0") ?? 0
                let gimax = Double(kv["gimax"] ?? "1") ?? 1
                let bimin = Double(kv["bimin"] ?? "0") ?? 0
                let bimax = Double(kv["bimax"] ?? "1") ?? 1
                result.append(
                    .colorlevels(
                        rimin: rimin, rimax: max(rimin + 0.01, rimax),
                        gimin: gimin, gimax: max(gimin + 0.01, gimax),
                        bimin: bimin, bimax: max(bimin + 0.01, bimax)))

            case "histeq":
                result.append(.histeq)

            case "avgblur":
                let sx = max(1, min(15, Int(kv["sizeX"] ?? kv["sizex"] ?? positional.first ?? "1") ?? 1))
                result.append(.avgblur(sizeX: sx))

            case "extractplanes":
                let plane = (kv["planes"] ?? positional.first ?? "y").lowercased()
                result.append(.extractplanes(plane: plane))

            case "fillborders":
                let l = max(0, Int(kv["left"] ?? "0") ?? 0)
                let r = max(0, Int(kv["right"] ?? "0") ?? 0)
                let t = max(0, Int(kv["top"] ?? "0") ?? 0)
                let b = max(0, Int(kv["bottom"] ?? "0") ?? 0)
                result.append(.fillborders(left: l, right: r, top: t, bottom: b))

            case "deband":
                let thr = max(0.001, min(0.5, Double(kv["1thr"] ?? kv["thr"] ?? "0.02") ?? 0.02))
                result.append(.deband(threshold: thr))

            case "shuffleplanes":
                let m0 = max(0, min(3, Int(kv["map0"] ?? (positional.count > 0 ? positional[0] : "0")) ?? 0))
                let m1 = max(0, min(3, Int(kv["map1"] ?? (positional.count > 1 ? positional[1] : "1")) ?? 1))
                let m2 = max(0, min(3, Int(kv["map2"] ?? (positional.count > 2 ? positional[2] : "2")) ?? 2))
                let m3 = max(0, min(3, Int(kv["map3"] ?? (positional.count > 3 ? positional[3] : "3")) ?? 3))
                result.append(.shuffleplanes(map0: m0, map1: m1, map2: m2, map3: m3))

            case "erosion":
                result.append(.erosion)

            case "dilation":
                result.append(.dilation)

            case "sobel":
                result.append(.sobel)

            case "noise":
                let s = max(0, min(100, Int(kv["alls"] ?? kv["c0s"] ?? positional.first ?? "10") ?? 10))
                result.append(.noise(strength: s))

            case "prewitt":
                result.append(.prewitt)

            case "roberts":
                result.append(.roberts)

            case "threshold":
                let lvl = UInt8(max(0, min(255, Int(kv["level"] ?? positional.first ?? "128") ?? 128)))
                result.append(.threshold(level: lvl))

            case "posterize":
                let lvls = max(2, min(64, Int(kv["levels"] ?? positional.first ?? "4") ?? 4))
                result.append(.posterize(levels: lvls))

            case "solarize":
                let thr = UInt8(max(0, min(255, Int(kv["threshold"] ?? positional.first ?? "128") ?? 128)))
                result.append(.solarize(threshold: thr))

            case "kirsch":
                result.append(.kirsch)

            case "laplacian":
                result.append(.laplacian)

            case "emboss":
                result.append(.emboss)

            case "despill":
                let t = (kv["type"] ?? positional.first ?? "green").lowercased()
                result.append(.despill(type: t))

            case "monochrome":
                let cb = Double(kv["cb"] ?? "0") ?? 0
                let cr = Double(kv["cr"] ?? "0") ?? 0
                result.append(.monochrome(cb: cb, cr: cr))

            case "exposure":
                let ev = max(-3.0, min(3.0, Double(kv["exposure"] ?? positional.first ?? "0") ?? 0))
                result.append(.exposure(ev: ev))

            case "median":
                result.append(.median)

            case "cas":
                let s = max(0.0, min(1.0, Double(kv["strength"] ?? positional.first ?? "0.5") ?? 0.5))
                result.append(.cas(strength: s))

            case "scharr":
                result.append(.scharr)

            case "convolution":
                let raw = kv["0m"] ?? positional.first ?? "0 -1 0 -1 5 -1 0 -1 0"
                let vals = raw.split(separator: " ").compactMap { Int16($0) }
                let kernel = vals.count == 9 ? vals : [0, -1, 0, -1, 5, -1, 0, -1, 0]
                let sum = kernel.reduce(Int32(0)) { $0 + Int32($1) }
                result.append(.convolution(kernel: kernel, divisor: sum == 0 ? 1 : sum))

            case "inflate":
                result.append(.inflate)

            case "deflate":
                result.append(.deflate)

            case "limiter":
                let lo = UInt8(max(0, min(255, Int(kv["min"] ?? "0") ?? 0)))
                let hi = UInt8(max(Int(lo), min(255, Int(kv["max"] ?? "255") ?? 255)))
                result.append(.limiter(minVal: lo, maxVal: hi))

            case "colorcontrast":
                let rc = Double(kv["rc"] ?? "0") ?? 0
                let gc = Double(kv["gc"] ?? "0") ?? 0
                let bc = Double(kv["bc"] ?? "0") ?? 0
                result.append(.colorcontrast(rc: rc, gc: gc, bc: bc))

            case "colorize":
                let h = Double(kv["hue"] ?? "0") ?? 0
                let s = max(0.0, min(1.0, Double(kv["saturation"] ?? "0.5") ?? 0.5))
                result.append(.colorize(hue: h, saturation: s))

            case "colortemperature":
                let k = max(1000.0, min(40000.0, Double(kv["temperature"] ?? positional.first ?? "6500") ?? 6500))
                result.append(.colortemperature(kelvin: k))

            case "vibrance":
                let i = max(-2.0, min(2.0, Double(kv["intensity"] ?? positional.first ?? "0.3") ?? 0.3))
                result.append(.vibrance(intensity: i))

            case "scroll":
                let h = Double(kv["h"] ?? kv["horizontal"] ?? "0") ?? 0
                let v = Double(kv["v"] ?? kv["vertical"] ?? "0") ?? 0
                result.append(.scroll(horizontal: h, vertical: v))

            case "swapuv":
                result.append(.swapuv)

            case "drawgrid":
                let gw = max(2, Int(kv["w"] ?? kv["width"] ?? "32") ?? 32)
                let gh = max(2, Int(kv["h"] ?? kv["height"] ?? "32") ?? 32)
                let t = max(1, Int(kv["t"] ?? kv["thickness"] ?? "1") ?? 1)
                let col = parseColorRGBA(kv["c"] ?? kv["color"] ?? "white")
                result.append(.drawgrid(width: gw, height: gh, thickness: t, rgba: col))

            case "bilateral":
                result.append(.bilateral)

            case "hqdn3d":
                result.append(.hqdn3d)

            case "signalstats":
                result.append(.signalstats)

            case "cropdetect":
                result.append(.cropdetect)

            case "blackdetect":
                let thr = Double(kv["pix_th"] ?? "0.10") ?? 0.10
                result.append(.blackdetect(threshold: thr))

            case "blurdetect":
                result.append(.blurdetect)

            case "copy":
                result.append(.copy)

            case "setdar":
                result.append(.setdar)

            case "setsar":
                result.append(.setsar)

            case "showinfo":
                result.append(.showinfo)

            case "bwdif":
                result.append(.bwdif)

            case "weave":
                result.append(.weave)

            case "separatefields":
                result.append(.separatefields)

            case "premultiply":
                result.append(.premultiply)

            case "unpremultiply":
                result.append(.unpremultiply)

            case "alphaextract":
                result.append(.alphaextract)

            case "pseudocolor":
                result.append(.pseudocolor)

            case "chromahold":
                let col = parseColorRGBA(kv["color"] ?? "green")
                let sim = max(0.01, min(1.0, Double(kv["similarity"] ?? "0.15") ?? 0.15))
                result.append(.chromahold(rgba: col, similarity: sim))

            case "dblur":
                result.append(.dblur)

            case "colorcorrect":
                let rl = Double(kv["rl"] ?? "0") ?? 0
                let bl = Double(kv["bl"] ?? "0") ?? 0
                let rh = Double(kv["rh"] ?? "0") ?? 0
                let bh = Double(kv["bh"] ?? "0") ?? 0
                result.append(.colorcorrect(rl: rl, bl: bl, rh: rh, bh: bh))

            case "geq":
                let expr = try FilterExpr.parse(kv["lum"] ?? kv["r"] ?? positional.first ?? "val")
                result.append(.geq(expr: expr))

            case "lut", "lutyuv":
                let expr = try FilterExpr.parse(kv["c0"] ?? kv["y"] ?? positional.first ?? "val")
                result.append(.lut(expr: expr))

            case "coreimage":
                let fname = kv["filter"] ?? positional.first ?? "CISepiaTone"
                result.append(.coreimage(filterName: fname))

            case "tonemap":
                let mode = kv["tonemap"] ?? positional.first ?? "hable"
                let peak = Float(Double(kv["peak"] ?? "1.0") ?? 1.0)
                result.append(.tonemap(mode: mode, peak: peak))

            case "epx":
                result.append(.epx)

            case "pixelize":
                let bw = max(1, min(128, Int(kv["w"] ?? kv["width"] ?? "16") ?? 16))
                let bh = max(1, min(128, Int(kv["h"] ?? kv["height"] ?? "\(bw)") ?? bw))
                result.append(.pixelize(blockW: bw, blockH: bh))

            case "lumakey":
                let thr = max(0.0, min(1.0, Double(kv["threshold"] ?? "0.0") ?? 0.0))
                let tol = max(0.0, min(1.0, Double(kv["tolerance"] ?? "0.05") ?? 0.05))
                result.append(.lumakey(threshold: thr, tolerance: tol))

            case "rgbashift":
                let rh = max(-64, min(64, Int(kv["rh"] ?? "0") ?? 0))
                let gh = max(-64, min(64, Int(kv["gh"] ?? "0") ?? 0))
                let bh = max(-64, min(64, Int(kv["bh"] ?? "0") ?? 0))
                result.append(.rgbashift(rh: rh, gh: gh, bh: bh))

            case "normalize":
                result.append(.normalize)

            case "grayworld":
                result.append(.grayworld)

            case "delogo":
                let dx = max(0, Int(kv["x"] ?? "0") ?? 0)
                let dy = max(0, Int(kv["y"] ?? "0") ?? 0)
                let dw = max(1, Int(kv["w"] ?? "8") ?? 8)
                let dh = max(1, Int(kv["h"] ?? "8") ?? 8)
                result.append(.delogo(x: dx, y: dy, w: dw, h: dh))

            case "selectivecolor", "bitplanenoise", "maskfun", "chromanr", "atadenoise",
                "nlmeans", "smartblur", "yaepblur", "estdif", "w3fdif", "fieldorder",
                "tinterlace", "setrange", "trim", "loop", "fifo", "settb",
                "freezedetect", "blackframe", "idet", "lut3d", "dctdnoiz", "vaguedenoiser",
                "sab", "amplify", "tmix", "tblend", "lagfun", "shuffleframes", "reverse":
                result.append(.metadataPassthrough(name: name))

            default:
                throw FFmpegError.unsupportedFilter(item)
            }
        }
        return result
    }
}

public struct VideoFilterProcessor: Sendable {
    public let filters: [VideoFilter]
    public let explicitOutputSize: VideoDimensions?

    public init(filters: [VideoFilter], explicitOutputSize: VideoDimensions? = nil) {
        self.filters = filters
        self.explicitOutputSize = explicitOutputSize
    }

    public var isIdentity: Bool {
        explicitOutputSize == nil
            && filters.allSatisfy {
                if case .null = $0 { return true }
                return false
            }
    }

    public var ptsFactor: Double {
        var factor = 1.0
        for filter in filters {
            if case .setpts(let f) = filter { factor *= f }
        }
        return factor
    }

    public func targetFPS(defaultFPS: Double?) -> Double? {
        for filter in filters.reversed() {
            if case .fps(let rate) = filter {
                return rate
            }
        }
        return defaultFPS
    }

    public func outputDimensions(for inputSize: VideoDimensions) -> VideoDimensions {
        var w = inputSize.width
        var h = inputSize.height
        for filter in filters {
            let ctx = FilterExpr.Context.videoFilter(inWidth: w, inHeight: h)
            switch filter {
            case .scale(let wExpr, let hExpr):
                let targetW = Int(wExpr.evaluate(in: ctx).rounded())
                let targetH = Int(hExpr.evaluate(in: ctx).rounded())
                (w, h) = resolveScaleDimensions(inW: w, inH: h, targetW: targetW, targetH: targetH)
            case .crop(let wExpr, let hExpr, _, _):
                let cropW = max(1, Int(wExpr.evaluate(in: ctx).rounded()))
                let cropH = max(1, Int(hExpr.evaluate(in: ctx).rounded()))
                w = min(w, cropW)
                h = min(h, cropH)
            case .pad(let wExpr, let hExpr, _, _, _):
                let padW = max(1, Int(wExpr.evaluate(in: ctx).rounded()))
                let padH = max(1, Int(hExpr.evaluate(in: ctx).rounded()))
                w = max(w, padW)
                h = max(h, padH)
            case .transpose:
                swap(&w, &h)
            default:
                break
            }
        }
        if let explicitOutputSize {
            return explicitOutputSize
        }
        return (try? VideoDimensions(width: max(1, w), height: max(1, h))) ?? inputSize
    }

    /// Processes a BGRA8888 `CVPixelBuffer` purely in-process using Accelerate `vImage.PixelBuffer`.
    public func processBGRA(
        _ source: CVPixelBuffer,
        timeSeconds: Double = 0.0,
        frameIndex: Int = 0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }

        let w = CVPixelBufferGetWidth(source)
        let h = CVPixelBufferGetHeight(source)
        let bpr = CVPixelBufferGetBytesPerRow(source)
        let current = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)

        if let base = CVPixelBufferGetBaseAddress(source) {
            let view = vImage.PixelBuffer<vImage.Interleaved8x4>(
                data: base,
                width: w,
                height: h,
                byteCountPerRow: bpr,
                pixelFormat: vImage.Interleaved8x4.self
            )
            view.copy(to: current)
        }
        return processBuffer(current, timeSeconds: timeSeconds, frameIndex: frameIndex)
    }

    public func processBuffer(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        timeSeconds: Double = 0.0,
        frameIndex: Int = 0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        var current = input
        for filter in filters {
            current = applySingle(filter, to: current, timeSeconds: timeSeconds, frameIndex: frameIndex)
        }

        if let explicitOutputSize,
            current.width != explicitOutputSize.width || current.height != explicitOutputSize.height
        {
            current = scaleStraightBGRA(
                current, toWidth: explicitOutputSize.width, height: explicitOutputSize.height)
        }
        return current
    }

    public func render(
        _ source: vImage.PixelBuffer<vImage.Interleaved8x4>, into destination: CVPixelBuffer
    ) {
        CVPixelBufferLockBaseAddress(destination, [])
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        guard let base = CVPixelBufferGetBaseAddress(destination) else { return }
        let dstView = vImage.PixelBuffer<vImage.Interleaved8x4>(
            data: base,
            width: CVPixelBufferGetWidth(destination),
            height: CVPixelBufferGetHeight(destination),
            byteCountPerRow: CVPixelBufferGetBytesPerRow(destination),
            pixelFormat: vImage.Interleaved8x4.self
        )
        if source.width == dstView.width && source.height == dstView.height {
            source.copy(to: dstView)
        } else {
            let scaled = scaleStraightBGRA(source, toWidth: dstView.width, height: dstView.height)
            scaled.copy(to: dstView)
        }
    }

    public func apply(
        from source: CVPixelBuffer, to destination: CVPixelBuffer, timeSeconds: Double = 0.0,
        frameIndex: Int = 0
    ) {
        let processed = processBGRA(source, timeSeconds: timeSeconds, frameIndex: frameIndex)
        render(processed, into: destination)
    }

    public func apply(
        from source: CVReadOnlyPixelBuffer, to destination: borrowing CVMutablePixelBuffer,
        timeSeconds: Double = 0.0, frameIndex: Int = 0
    ) {
        source.withUnsafeBuffer { srcBuf in
            let processed = processBGRA(srcBuf, timeSeconds: timeSeconds, frameIndex: frameIndex)
            destination.withUnsafeBuffer { dstBuf in
                render(processed, into: dstBuf)
            }
        }
    }

    public func encodeImage(
        from bgraBuffer: vImage.PixelBuffer<vImage.Interleaved8x4>,
        formatExtension: String
    ) throws -> Data {
        let rgba = vImage.PixelBuffer<vImage.Interleaved8x4>(
            width: bgraBuffer.width, height: bgraBuffer.height)
        bgraBuffer.permuteChannels(to: (2, 1, 0, 3), destination: rgba)

        if ["ppm", "pgm", "pam"].contains(formatExtension.lowercased()) {
            return try NetpbmImage.encode(rgba: rgba, format: formatExtension.lowercased())
        }

        let extLower = formatExtension.lowercased()
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let cgImage: CGImage
        if extLower == "jpg" || extLower == "jpeg" || extLower == "bmp" {
            // Strip alpha for opaque container exports
            guard
                let cgFormat = vImage_CGImageFormat(
                    bitsPerComponent: 8,
                    bitsPerPixel: 32,
                    colorSpace: colorSpace,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
                ),
                let img = rgba.makeCGImage(cgImageFormat: cgFormat)
            else {
                throw FFmpegError.mediaFailure("Failed to construct CGImage for image export.")
            }
            cgImage = img
        } else {
            guard
                let cgFormat = vImage_CGImageFormat(
                    bitsPerComponent: 8,
                    bitsPerPixel: 32,
                    colorSpace: colorSpace,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
                ),
                let img = rgba.makeCGImage(cgImageFormat: cgFormat)
            else {
                throw FFmpegError.mediaFailure("Failed to construct CGImage for image export.")
            }
            cgImage = img
        }

        let utType: UTType =
            switch extLower {
            case "jpg", "jpeg": .jpeg
            case "tiff", "tif": .tiff
            case "heic": .heic
            case "bmp": .bmp
            case "gif": .gif
            case "webp": .webP
            default: .png
            }

        let outputData = NSMutableData()
        guard
            let dest = CGImageDestinationCreateWithData(outputData, utType.identifier as CFString, 1, nil)
        else {
            throw FFmpegError.unsupportedFormat(formatExtension)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw FFmpegError.mediaFailure("ImageIO failed to finalize \(formatExtension) image.")
        }
        return outputData as Data
    }

    private func applySingle(
        _ filter: VideoFilter,
        to input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        timeSeconds: Double,
        frameIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let inW = input.width
        let inH = input.height
        let baseCtx = FilterExpr.Context.videoFilter(
            inWidth: inW,
            inHeight: inH,
            timeSeconds: timeSeconds,
            frameIndex: frameIndex
        )

        switch filter {
        case .null, .fps, .setpts:
            return input

        case .format(let targetFmt):
            return convertThroughPixelFormat(input, targetFormat: targetFmt)

        case .scale(let wExpr, let hExpr):
            let targetW = Int(wExpr.evaluate(in: baseCtx).rounded())
            let targetH = Int(hExpr.evaluate(in: baseCtx).rounded())
            let (outW, outH) = resolveScaleDimensions(
                inW: inW, inH: inH, targetW: targetW, targetH: targetH)
            return scaleStraightBGRA(input, toWidth: outW, height: outH)

        case .crop(let wExpr, let hExpr, let xExpr, let yExpr):
            let evalW = max(1, Int(wExpr.evaluate(in: baseCtx).rounded()))
            let evalH = max(1, Int(hExpr.evaluate(in: baseCtx).rounded()))
            let actualW = min(evalW, inW)
            let actualH = min(evalH, inH)
            let outCtx = FilterExpr.Context.videoFilter(
                inWidth: inW, inHeight: inH,
                outWidth: actualW, outHeight: actualH,
                timeSeconds: timeSeconds, frameIndex: frameIndex
            )
            let evalX = xExpr.map { Int($0.evaluate(in: outCtx).rounded()) } ?? ((inW - actualW) / 2)
            let evalY = yExpr.map { Int($0.evaluate(in: outCtx).rounded()) } ?? ((inH - actualH) / 2)
            let x = max(0, min(evalX, inW - actualW))
            let y = max(0, min(evalY, inH - actualH))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: actualW, height: actualH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    let copyBytes = actualW * 4
                    for row in 0..<actualH {
                        let sOffset = (y + row) * srcBuf.rowBytes + x * 4
                        let dOffset = row * dstBuf.rowBytes
                        memcpy(dBase.advanced(by: dOffset), sBase.advanced(by: sOffset), copyBytes)
                    }
                }
            }
            return dest

        case .pad(let wExpr, let hExpr, let xExpr, let yExpr, let rgba):
            let padW = max(1, Int(wExpr.evaluate(in: baseCtx).rounded()))
            let padH = max(1, Int(hExpr.evaluate(in: baseCtx).rounded()))
            let outW = max(inW, padW)
            let outH = max(inH, padH)
            let outCtx = FilterExpr.Context.videoFilter(
                inWidth: inW, inHeight: inH,
                outWidth: outW, outHeight: outH,
                timeSeconds: timeSeconds, frameIndex: frameIndex
            )
            let evalX = xExpr.map { Int($0.evaluate(in: outCtx).rounded()) } ?? ((outW - inW) / 2)
            let evalY = yExpr.map { Int($0.evaluate(in: outCtx).rounded()) } ?? ((outH - inH) / 2)
            let x = max(0, min(evalX, outW - inW))
            let y = max(0, min(evalY, outH - inH))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: outW, height: outH)
            dest.withUnsafeVImageBuffer { dstBuf in
                guard let dBase = dstBuf.data else { return }
                for row in 0..<outH {
                    let rowPtr = dBase.advanced(by: row * dstBuf.rowBytes)
                    for col in 0..<outW {
                        let p = col * 4
                        rowPtr.storeBytes(of: rgba.2, toByteOffset: p + 0, as: UInt8.self)
                        rowPtr.storeBytes(of: rgba.1, toByteOffset: p + 1, as: UInt8.self)
                        rowPtr.storeBytes(of: rgba.0, toByteOffset: p + 2, as: UInt8.self)
                        rowPtr.storeBytes(of: rgba.3, toByteOffset: p + 3, as: UInt8.self)
                    }
                }
                input.withUnsafeVImageBuffer { srcBuf in
                    guard let sBase = srcBuf.data else { return }
                    let copyBytes = inW * 4
                    for row in 0..<inH {
                        memcpy(
                            dBase.advanced(by: (y + row) * dstBuf.rowBytes + x * 4),
                            sBase.advanced(by: row * srcBuf.rowBytes),
                            copyBytes
                        )
                    }
                }
            }
            return dest

        case .hflip:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.reflect(over: .horizontal, destination: dest)
            return dest

        case .vflip:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.reflect(over: .vertical, destination: dest)
            return dest

        case .transpose(let mode):
            let rotated = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inH, height: inW)
            switch mode {
            case 0:
                input.rotate(.counterClockwise90Degrees, destination: rotated)
                let flipped = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inH, height: inW)
                rotated.reflect(over: .vertical, destination: flipped)
                return flipped
            case 1:
                input.rotate(.clockwise90Degrees, destination: rotated)
                return rotated
            case 2:
                input.rotate(.counterClockwise90Degrees, destination: rotated)
                return rotated
            case 3:
                input.rotate(.clockwise90Degrees, destination: rotated)
                let flipped = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inH, height: inW)
                rotated.reflect(over: .vertical, destination: flipped)
                return flipped
            default:
                return input
            }

        case .rotate(let angleExpr, let rgba):
            let rawRadians = angleExpr.evaluate(in: baseCtx)
            let radians = rawRadians.isFinite ? rawRadians : 0.0
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            if Self.hasPartialAlpha(input) {
                let premul = Self.premultiply(input)
                let a = Int(rgba.3)
                let pFill: Pixel_8888 = (
                    UInt8((Int(rgba.2) * a + 127) / 255),
                    UInt8((Int(rgba.1) * a + 127) / 255),
                    UInt8((Int(rgba.0) * a + 127) / 255),
                    rgba.3
                )
                premul.rotate(.angleInRadians(Float(-radians)), backgroundColor: pFill, destination: dest)
                return Self.unpremultiply(dest)
            } else {
                let bgra: Pixel_8888 = (rgba.2, rgba.1, rgba.0, rgba.3)
                input.rotate(.angleInRadians(Float(-radians)), backgroundColor: bgra, destination: dest)
                return dest
            }

        case .negate:
            let divisor: Int32 = 1
            var matrix: [Int16] = [
                -1, 0, 0, 0,
                0, -1, 0, 0,
                0, 0, -1, 0,
                0, 0, 0, 1,
            ]
            var preBias: [Int16] = [0, 0, 0, 0]
            var postBias: [Int32] = [255, 255, 255, 0]
            return applyColorMatrix(
                to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case .eq(let brightness, let contrast, let saturation, let gamma):
            var current = input
            if abs(brightness) > 1e-6 || abs(contrast - 1.0) > 1e-6 || abs(saturation - 1.0) > 1e-6 {
                let c = Float(contrast)
                let s = Float(saturation)
                let bOffset = Float(brightness) * 255.0
                let rw: Float = 0.2126
                let gw: Float = 0.7152
                let bw: Float = 0.0722

                let sr = (1 - s) * rw
                let sg = (1 - s) * gw
                let sb = (1 - s) * bw

                let divisor: Int32 = 256
                let scale = Float(divisor)
                var matrix: [Int16] = [
                    Int16(((c * (sb + s)) * scale).rounded()), Int16(((c * sb) * scale).rounded()),
                    Int16(((c * sb) * scale).rounded()), 0,
                    Int16(((c * sg) * scale).rounded()), Int16(((c * (sg + s)) * scale).rounded()),
                    Int16(((c * sg) * scale).rounded()), 0,
                    Int16(((c * sr) * scale).rounded()), Int16(((c * sr) * scale).rounded()),
                    Int16(((c * (sr + s)) * scale).rounded()), 0,
                    0, 0, 0, Int16(divisor),
                ]
                var preBias: [Int16] = [-128, -128, -128, 0]
                let postOffset = Int32(((128.0 + bOffset) * scale).rounded())
                var postBias: [Int32] = [postOffset, postOffset, postOffset, 0]
                current = applyColorMatrix(
                    to: current, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)
            }
            if abs(gamma - 1.0) > 1e-4 {
                current = applyGammaLUT(to: current, gamma: gamma)
            }
            return current

        case .colorchannelmixer(let mat):
            // mat is row-major RGBA weights [rr, rg, rb, ra, gr, gg, gb, ga, br, bg, bb, ba, ar, ag, ab, aa]
            // vImageMatrixMultiply uses BGRA column-major 4x4 matrix
            let divisor: Int32 = 256
            let s = Double(divisor)
            let clamped: (Double) -> Int16 = { val in
                Int16(max(-32767, min(32767, Int((val * s).rounded()))))
            }
            // Memory channels: [0]=B, [1]=G, [2]=R, [3]=A
            // column j gives weights applied to input channel j to produce output [B, G, R, A]
            var matrix: [Int16] = [
                // Col 0 (B_in): [bb, gb, rb, ab]
                clamped(mat[10]), clamped(mat[6]), clamped(mat[2]), clamped(mat[14]),
                // Col 1 (G_in): [bg, gg, rg, ag]
                clamped(mat[9]), clamped(mat[5]), clamped(mat[1]), clamped(mat[13]),
                // Col 2 (R_in): [br, gr, rr, ar]
                clamped(mat[8]), clamped(mat[4]), clamped(mat[0]), clamped(mat[12]),
                // Col 3 (A_in): [ba, ga, ra, aa]
                clamped(mat[11]), clamped(mat[7]), clamped(mat[3]), clamped(mat[15]),
            ]
            var preBias: [Int16] = [0, 0, 0, 0]
            var postBias: [Int32] = [0, 0, 0, 0]
            return applyColorMatrix(
                to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case .hue(let degrees, let saturation, let brightness):
            let rad = degrees * .pi / 180.0
            let cosA = cos(rad)
            let sinA = sin(rad)
            let s = saturation
            let lumR = 0.213
            let lumG = 0.715
            let lumB = 0.072
            let r00 = (lumR + cosA * (1 - lumR) + sinA * (-lumR)) * s
            let r01 = (lumG + cosA * (-lumG) + sinA * (-lumG)) * s
            let r02 = (lumB + cosA * (-lumB) + sinA * (1 - lumB)) * s
            let r10 = (lumR + cosA * (-lumR) + sinA * (0.143)) * s
            let r11 = (lumG + cosA * (1 - lumG) + sinA * (0.140)) * s
            let r12 = (lumB + cosA * (-lumB) + sinA * (-0.283)) * s
            let r20 = (lumR + cosA * (-lumR) + sinA * (-(1 - lumR))) * s
            let r21 = (lumG + cosA * (-lumG) + sinA * (lumG)) * s
            let r22 = (lumB + cosA * (1 - lumB) + sinA * (lumB)) * s

            let divisor: Int32 = 256
            let scale = Double(divisor)
            var matrix: [Int16] = [
                Int16((r22 * scale).rounded()), Int16((r12 * scale).rounded()),
                Int16((r02 * scale).rounded()), 0,
                Int16((r21 * scale).rounded()), Int16((r11 * scale).rounded()),
                Int16((r01 * scale).rounded()), 0,
                Int16((r20 * scale).rounded()), Int16((r10 * scale).rounded()),
                Int16((r00 * scale).rounded()), 0,
                0, 0, 0, Int16(divisor),
            ]
            var preBias: [Int16] = [0, 0, 0, 0]
            let bOff = Int32((brightness * 255.0 * scale).rounded())
            var postBias: [Int32] = [bOff, bOff, bOff, 0]
            return applyColorMatrix(
                to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case .unsharp(let lx, let ly, let amount):
            if abs(amount) < 1e-6 { return input }
            let blurred = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.boxConvolve(
                kernelSize: vImage.Size(width: lx, height: ly), edgeMode: .extend, destination: blurred)
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                blurred.withUnsafeVImageBuffer { blurBuf in
                    dest.withUnsafeVImageBuffer { dstBuf in
                        guard let sBase = srcBuf.data, let bBase = blurBuf.data, let dBase = dstBuf.data else {
                            return
                        }
                        for row in 0..<inH {
                            let sRow = sBase.advanced(by: row * srcBuf.rowBytes)
                            let bRow = bBase.advanced(by: row * blurBuf.rowBytes)
                            let dRow = dBase.advanced(by: row * dstBuf.rowBytes)
                            for x in 0..<inW {
                                let off = x * 4
                                for c in 0..<3 {
                                    let sv = Int(sRow.load(fromByteOffset: off + c, as: UInt8.self))
                                    let bv = Int(bRow.load(fromByteOffset: off + c, as: UInt8.self))
                                    let val = sv + Int((amount * Double(sv - bv)).rounded())
                                    dRow.storeBytes(
                                        of: UInt8(max(0, min(255, val))), toByteOffset: off + c, as: UInt8.self)
                                }
                                let sa = sRow.load(fromByteOffset: off + 3, as: UInt8.self)
                                dRow.storeBytes(of: sa, toByteOffset: off + 3, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .gblur(let sigma):
            if sigma <= 0.01 { return input }
            let k = max(3, (Int((sigma * 2.0).rounded()) | 1))
            let temp = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            if Self.hasPartialAlpha(input) {
                let premul = Self.premultiply(input)
                premul.tentConvolve(
                    kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: temp)
                temp.tentConvolve(
                    kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: dest)
                return Self.unpremultiply(dest)
            } else {
                input.tentConvolve(
                    kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: temp)
                temp.tentConvolve(
                    kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: dest)
                return dest
            }

        case .boxblur(let radius):
            let k = max(3, (Int((radius * 2.0 + 1.0).rounded()) | 1))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            if Self.hasPartialAlpha(input) {
                let premul = Self.premultiply(input)
                premul.boxConvolve(
                    kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: dest)
                return Self.unpremultiply(dest)
            } else {
                input.boxConvolve(
                    kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: dest)
                return dest
            }

        case .drawbox(let xExpr, let yExpr, let wExpr, let hExpr, let rgba, let thickness):
            let bx = Int(xExpr.evaluate(in: baseCtx).rounded())
            let by = Int(yExpr.evaluate(in: baseCtx).rounded())
            let bw = max(1, Int(wExpr.evaluate(in: baseCtx).rounded()))
            let bh = max(1, Int(hExpr.evaluate(in: baseCtx).rounded()))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.copy(to: dest)
            let x0 = max(0, min(bx, inW))
            let y0 = max(0, min(by, inH))
            let x1 = max(0, min(bx + bw, inW))
            let y1 = max(0, min(by + bh, inH))
            let fgA = Int(rgba.3)
            let invA = 255 - fgA
            dest.withUnsafeVImageBuffer { dstBuf in
                guard let base = dstBuf.data else { return }
                for py in y0..<y1 {
                    let rowPtr = base.advanced(by: py * dstBuf.rowBytes)
                    for px in x0..<x1 {
                        let isBorder =
                            thickness < 0
                            || px < x0 + thickness || px >= x1 - thickness
                            || py < y0 + thickness || py >= y1 - thickness
                        if isBorder {
                            let off = px * 4
                            if fgA == 255 {
                                rowPtr.storeBytes(of: rgba.2, toByteOffset: off + 0, as: UInt8.self)
                                rowPtr.storeBytes(of: rgba.1, toByteOffset: off + 1, as: UInt8.self)
                                rowPtr.storeBytes(of: rgba.0, toByteOffset: off + 2, as: UInt8.self)
                                rowPtr.storeBytes(of: 255, toByteOffset: off + 3, as: UInt8.self)
                            } else if fgA > 0 {
                                let dB = Int(rowPtr.load(fromByteOffset: off + 0, as: UInt8.self))
                                let dG = Int(rowPtr.load(fromByteOffset: off + 1, as: UInt8.self))
                                let dR = Int(rowPtr.load(fromByteOffset: off + 2, as: UInt8.self))
                                let dA = Int(rowPtr.load(fromByteOffset: off + 3, as: UInt8.self))
                                rowPtr.storeBytes(
                                    of: UInt8((Int(rgba.2) * fgA + dB * invA + 127) / 255), toByteOffset: off + 0,
                                    as: UInt8.self)
                                rowPtr.storeBytes(
                                    of: UInt8((Int(rgba.1) * fgA + dG * invA + 127) / 255), toByteOffset: off + 1,
                                    as: UInt8.self)
                                rowPtr.storeBytes(
                                    of: UInt8((Int(rgba.0) * fgA + dR * invA + 127) / 255), toByteOffset: off + 2,
                                    as: UInt8.self)
                                rowPtr.storeBytes(of: UInt8(max(dA, fgA)), toByteOffset: off + 3, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .fade(let isFadeOut, let startSeconds, let durationSeconds, let fadeColor):
            let progress = max(0.0, min(1.0, (timeSeconds - startSeconds) / durationSeconds))
            let gain = isFadeOut ? (1.0 - progress) : progress
            let divisor: Int32 = 256
            let g = Int16((gain * Double(divisor)).rounded())
            let inv = 1.0 - gain
            let fc = fadeColor ?? (0, 0, 0, 255)
            var matrix: [Int16] = [
                g, 0, 0, 0,
                0, g, 0, 0,
                0, 0, g, 0,
                0, 0, 0, Int16(divisor),
            ]
            var preBias: [Int16] = [0, 0, 0, 0]
            var postBias: [Int32] = [
                Int32((Double(fc.2) * inv * Double(divisor)).rounded()),
                Int32((Double(fc.1) * inv * Double(divisor)).rounded()),
                Int32((Double(fc.0) * inv * Double(divisor)).rounded()),
                0,
            ]
            return applyColorMatrix(
                to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case .yadif:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    let rowBytes = inW * 4
                    for row in 0..<inH {
                        let dstRow = dBase.advanced(by: row * dstBuf.rowBytes)
                        if row % 2 == 0 || row == inH - 1 {
                            memcpy(dstRow, sBase.advanced(by: row * srcBuf.rowBytes), rowBytes)
                        } else {
                            let prevRow = sBase.advanced(by: (row - 1) * srcBuf.rowBytes)
                            let nextRow = sBase.advanced(by: (row + 1) * srcBuf.rowBytes)
                            for i in 0..<rowBytes {
                                let avg =
                                    (UInt16(prevRow.load(fromByteOffset: i, as: UInt8.self))
                                        + UInt16(nextRow.load(fromByteOffset: i, as: UInt8.self))) >> 1
                                dstRow.storeBytes(of: UInt8(avg), toByteOffset: i, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .vignette(let angle):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let cx = Double(inW) * 0.5
            let cy = Double(inH) * 0.5
            let maxR = max(1.0, hypot(cx, cy))
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        let dy = Double(y) - cy
                        for x in 0..<inW {
                            let dx = Double(x) - cx
                            let rNorm = hypot(dx, dy) / maxR
                            let cosVal = cos(min(Double.pi * 0.5, rNorm * angle))
                            let factor = pow(cosVal, 4.0)
                            let off = x * 4
                            for c in 0..<3 {
                                let v = Double(sRow.load(fromByteOffset: off + c, as: UInt8.self)) * factor
                                dRow.storeBytes(
                                    of: UInt8(max(0, min(255, Int(v.rounded())))), toByteOffset: off + c, as: UInt8.self
                                )
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .colorkey(let keyRGBA, let similarity, let blend):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let kR = Double(keyRGBA.0) / 255.0
            let kG = Double(keyRGBA.1) / 255.0
            let kB = Double(keyRGBA.2) / 255.0
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = sRow.load(fromByteOffset: off + 0, as: UInt8.self)
                            let g = sRow.load(fromByteOffset: off + 1, as: UInt8.self)
                            let r = sRow.load(fromByteOffset: off + 2, as: UInt8.self)
                            let a = sRow.load(fromByteOffset: off + 3, as: UInt8.self)
                            let dist =
                                sqrt(
                                    pow(Double(r) / 255.0 - kR, 2)
                                        + pow(Double(g) / 255.0 - kG, 2)
                                        + pow(Double(b) / 255.0 - kB, 2)
                                ) / sqrt(3.0)
                            let newAlpha: UInt8
                            if dist <= similarity {
                                newAlpha = 0
                            } else if blend > 0 && dist < similarity + blend {
                                let frac = (dist - similarity) / blend
                                newAlpha = UInt8(max(0, min(255, Int((Double(a) * frac).rounded()))))
                            } else {
                                newAlpha = a
                            }
                            dRow.storeBytes(of: b, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: g, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: r, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(of: newAlpha, toByteOffset: off + 3, as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .curves(let preset):
            var rLUT = (0..<256).map { UInt8($0) }
            var gLUT = (0..<256).map { UInt8($0) }
            var bLUT = (0..<256).map { UInt8($0) }
            for i in 0..<256 {
                let x = Double(i) / 255.0
                switch preset {
                case "negative":
                    rLUT[i] = UInt8(255 - i)
                    gLUT[i] = UInt8(255 - i)
                    bLUT[i] = UInt8(255 - i)
                case "darker":
                    let v = UInt8(max(0, min(255, Int((pow(x, 1.35) * 255.0).rounded()))))
                    rLUT[i] = v
                    gLUT[i] = v
                    bLUT[i] = v
                case "lighter":
                    let v = UInt8(max(0, min(255, Int((pow(x, 0.72) * 255.0).rounded()))))
                    rLUT[i] = v
                    gLUT[i] = v
                    bLUT[i] = v
                case "increase_contrast":
                    let s = x < 0.5 ? 2.0 * x * x : 1.0 - 2.0 * (1.0 - x) * (1.0 - x)
                    let v = UInt8(max(0, min(255, Int((s * 255.0).rounded()))))
                    rLUT[i] = v
                    gLUT[i] = v
                    bLUT[i] = v
                default:  // vintage
                    rLUT[i] = UInt8(max(0, min(255, Int((pow(x, 0.88) * 255.0).rounded()))))
                    gLUT[i] = UInt8(max(0, min(255, Int((pow(x, 1.02) * 255.0).rounded()))))
                    bLUT[i] = UInt8(max(0, min(255, Int(((0.08 + 0.82 * pow(x, 1.15)) * 255.0).rounded()))))
                }
            }
            return applyChannelLUTs(to: input, bLUT: &bLUT, gLUT: &gLUT, rLUT: &rLUT)

        case .lutrgb(let rExpr, let gExpr, let bExpr):
            var rLUT = (0..<256).map { UInt8($0) }
            var gLUT = (0..<256).map { UInt8($0) }
            var bLUT = (0..<256).map { UInt8($0) }
            for i in 0..<256 {
                let ctx = FilterExpr.Context(variables: ["val": Double(i), "maxval": 255.0, "minval": 0.0])
                if let rExpr { rLUT[i] = UInt8(max(0, min(255, Int(rExpr.evaluate(in: ctx).rounded())))) }
                if let gExpr { gLUT[i] = UInt8(max(0, min(255, Int(gExpr.evaluate(in: ctx).rounded())))) }
                if let bExpr { bLUT[i] = UInt8(max(0, min(255, Int(bExpr.evaluate(in: ctx).rounded())))) }
            }
            return applyChannelLUTs(to: input, bLUT: &bLUT, gLUT: &gLUT, rLUT: &rLUT)

        case .edgedetect:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [
                -1, -1, -1,
                -1, 8, -1,
                -1, -1, -1,
            ]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 1, nil,
                        vImage_Flags(kvImageEdgeExtend)
                    )
                    guard let dBase = dstBuf.data else { return }
                    for row in 0..<inH {
                        let rPtr = dBase.advanced(by: row * dstBuf.rowBytes)
                        for x in 0..<inW {
                            rPtr.storeBytes(of: 255, toByteOffset: x * 4 + 3, as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .drawtext(let text, let xExpr, let yExpr, let fontSize, let fontName, let rgba):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.copy(to: dest)
            guard !text.isEmpty else { return dest }

            let font = CTFontCreateWithName(fontName as CFString, CGFloat(fontSize), nil)
            let cgColor = CGColor(
                srgbRed: CGFloat(rgba.0) / 255.0,
                green: CGFloat(rgba.1) / 255.0,
                blue: CGFloat(rgba.2) / 255.0,
                alpha: CGFloat(rgba.3) / 255.0
            )
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor,
            ]
            let attrString = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrString)
            let bounds = CTLineGetBoundsWithOptions(line, [])

            var txtCtx = baseCtx
            txtCtx.variables["text_w"] = Double(bounds.width)
            txtCtx.variables["tw"] = Double(bounds.width)
            txtCtx.variables["text_h"] = Double(bounds.height)
            txtCtx.variables["th"] = Double(bounds.height)
            let xPos = xExpr.evaluate(in: txtCtx)
            let yPos = yExpr.evaluate(in: txtCtx)

            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let premul = Self.premultiply(dest)
            premul.withUnsafeVImageBuffer { buf in
                guard let base = buf.data,
                    let ctx = CGContext(
                        data: base,
                        width: inW,
                        height: inH,
                        bitsPerComponent: 8,
                        bytesPerRow: buf.rowBytes,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                            | CGBitmapInfo.byteOrder32Little.rawValue
                    )
                else { return }
                // CoreGraphics origin is bottom-left; convert FFmpeg top-left y to CG baseline
                let cgY = Double(inH) - yPos - Double(bounds.height)
                ctx.textPosition = CGPoint(x: xPos, y: cgY)
                CTLineDraw(line, ctx)
            }
            return Self.unpremultiply(premul)

        case .lenscorrection(let k1, let k2):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let cx = Double(inW) * 0.5
            let cy = Double(inH) * 0.5
            let norm = max(1.0, hypot(cx, cy))
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        let ny = (Double(y) - cy) / norm
                        for x in 0..<inW {
                            let nx = (Double(x) - cx) / norm
                            let r2 = nx * nx + ny * ny
                            let scale = 1.0 + k1 * r2 + k2 * r2 * r2
                            let sx = max(0, min(inW - 1, Int((cx + nx * scale * norm).rounded())))
                            let sy = max(0, min(inH - 1, Int((cy + ny * scale * norm).rounded())))
                            let sOff = sy * srcBuf.rowBytes + sx * 4
                            let dOff = x * 4
                            for c in 0..<4 {
                                dRow.storeBytes(
                                    of: sBase.load(fromByteOffset: sOff + c, as: UInt8.self), toByteOffset: dOff + c,
                                    as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .chromashift(let cbh, let crh):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let bx = max(0, min(inW - 1, x + cbh))
                            let rx = max(0, min(inW - 1, x + crh))
                            let off = x * 4
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: bx * 4 + 0, as: UInt8.self), toByteOffset: off + 0,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 1, as: UInt8.self), toByteOffset: off + 1,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: rx * 4 + 2, as: UInt8.self), toByteOffset: off + 2,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .colorbalance(let rs, let gs, let bs):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self)) + bs * 127.0
                            let g = Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self)) + gs * 127.0
                            let r = Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self)) + rs * 127.0
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(b.rounded())))), toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(g.rounded())))), toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(r.rounded())))), toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .colorlevels(let rimin, let rimax, let gimin, let gimax, let bimin, let bimax):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    func remap(_ v: UInt8, _ lo: Double, _ hi: Double) -> UInt8 {
                        let norm = (Double(v) / 255.0 - lo) / (hi - lo)
                        return UInt8(max(0, min(255, Int((norm * 255.0).rounded()))))
                    }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            dRow.storeBytes(
                                of: remap(sRow.load(fromByteOffset: off + 0, as: UInt8.self), bimin, bimax),
                                toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(
                                of: remap(sRow.load(fromByteOffset: off + 1, as: UInt8.self), gimin, gimax),
                                toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(
                                of: remap(sRow.load(fromByteOffset: off + 2, as: UInt8.self), rimin, rimax),
                                toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .histeq:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageEqualization_ARGB8888(&sBuf, &dBuf, vImage_Flags(kvImageNoFlags))
                }
            }
            return dest

        case .avgblur(let sizeX):
            let k = UInt32(sizeX * 2 + 1)
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageBoxConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, k, k, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .extractplanes(let plane):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = sRow.load(fromByteOffset: off + 0, as: UInt8.self)
                            let g = sRow.load(fromByteOffset: off + 1, as: UInt8.self)
                            let r = sRow.load(fromByteOffset: off + 2, as: UInt8.self)
                            let a = sRow.load(fromByteOffset: off + 3, as: UInt8.self)
                            let val: UInt8
                            switch plane {
                            case "r": val = r
                            case "g": val = g
                            case "b": val = b
                            case "a": val = a
                            default:
                                val = UInt8(
                                    max(
                                        0,
                                        min(
                                            255,
                                            Int((0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)).rounded())))
                                )
                            }
                            dRow.storeBytes(of: val, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: val, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: val, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(of: 255, toByteOffset: off + 3, as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .fillborders(let left, let right, let top, let bottom):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sy = max(top, min(inH - 1 - bottom, y))
                        let sRow = sBase.advanced(by: sy * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let sx = max(left, min(inW - 1 - right, x))
                            let sOff = sx * 4
                            let dOff = x * 4
                            for c in 0..<4 {
                                dRow.storeBytes(
                                    of: sRow.load(fromByteOffset: sOff + c, as: UInt8.self),
                                    toByteOffset: dOff + c, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .deband(let threshold):
            let thr = Int((threshold * 255.0).rounded())
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        let yPrev = max(0, y - 1)
                        let yNext = min(inH - 1, y + 1)
                        let prevRow = sBase.advanced(by: yPrev * srcBuf.rowBytes)
                        let nextRow = sBase.advanced(by: yNext * srcBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let cur = Int(sRow.load(fromByteOffset: off + c, as: UInt8.self))
                                let avg =
                                    (Int(prevRow.load(fromByteOffset: off + c, as: UInt8.self))
                                        + Int(nextRow.load(fromByteOffset: off + c, as: UInt8.self))) / 2
                                let outVal = abs(cur - avg) <= thr ? avg : cur
                                dRow.storeBytes(of: UInt8(outVal), toByteOffset: off + c, as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .shuffleplanes(let m0, let m1, let m2, let m3):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let maps = [m0, m1, m2, m3]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let px = [
                                sRow.load(fromByteOffset: off + 0, as: UInt8.self),
                                sRow.load(fromByteOffset: off + 1, as: UInt8.self),
                                sRow.load(fromByteOffset: off + 2, as: UInt8.self),
                                sRow.load(fromByteOffset: off + 3, as: UInt8.self),
                            ]
                            for c in 0..<4 {
                                dRow.storeBytes(of: px[maps[c]], toByteOffset: off + c, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .erosion:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageMin_ARGB8888(&sBuf, &dBuf, nil, 0, 0, 3, 3, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .dilation:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageMax_ARGB8888(&sBuf, &dBuf, nil, 0, 0, 3, 3, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .sobel:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [-1, 0, 1, -2, 0, 2, -1, 0, 1]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 1, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .noise(let strength):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    var seed: UInt32 = 0x1234_5678
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            seed = seed &* 1_664_525 &+ 1_013_904_223
                            let delta = Int(Int8(bitPattern: UInt8(seed >> 24))) * strength / 128
                            let off = x * 4
                            for c in 0..<3 {
                                let v = Int(sRow.load(fromByteOffset: off + c, as: UInt8.self)) + delta
                                dRow.storeBytes(of: UInt8(max(0, min(255, v))), toByteOffset: off + c, as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .prewitt:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [-1, 0, 1, -1, 0, 1, -1, 0, 1]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 1, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .roberts:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [1, 0, 0, 0, -1, 0, 0, 0, 0]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 1, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .threshold(let level):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Int(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            let g = Int(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Int(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            let lum = (r * 77 + g * 150 + b * 29) >> 8
                            let out: UInt8 = lum >= Int(level) ? 255 : 0
                            dRow.storeBytes(of: out, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: out, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: out, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .posterize(let levels):
            let step = max(1, 255 / max(1, levels - 1))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let v = Int(sRow.load(fromByteOffset: off + c, as: UInt8.self))
                                let q = min(255, ((v + step / 2) / step) * step)
                                dRow.storeBytes(of: UInt8(q), toByteOffset: off + c, as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .solarize(let threshold):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let v = sRow.load(fromByteOffset: off + c, as: UInt8.self)
                                let out = v >= threshold ? (255 &- v) : v
                                dRow.storeBytes(of: out, toByteOffset: off + c, as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .kirsch:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [5, 5, 5, -3, 0, -3, -3, -3, -3]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 1, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .laplacian:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [0, -1, 0, -1, 4, -1, 0, -1, 0]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 1, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .emboss:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [-2, -1, 0, -1, 1, 1, 0, 1, 2]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 1, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .despill(let type):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            var b = Int(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            var g = Int(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Int(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            if type == "blue" {
                                b = min(b, (r + g) / 2)
                            } else {
                                g = min(g, (r + b) / 2)
                            }
                            dRow.storeBytes(of: UInt8(b), toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: UInt8(g), toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: UInt8(r), toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .monochrome(let cb, let cr):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            let g = Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            let lum = max(
                                0, min(255, Int((0.299 * r + 0.587 * g + 0.114 * b + cb * 20.0 + cr * 20.0).rounded())))
                            let u = UInt8(lum)
                            dRow.storeBytes(of: u, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: u, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: u, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .exposure(let ev):
            let gain = pow(2.0, ev)
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let v = Double(sRow.load(fromByteOffset: off + c, as: UInt8.self)) * gain
                                dRow.storeBytes(
                                    of: UInt8(max(0, min(255, Int(v.rounded())))), toByteOffset: off + c, as: UInt8.self
                                )
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .median:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    var vals = [UInt8](repeating: 0, count: 9)
                    for y in 0..<inH {
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                var k = 0
                                for dy in -1...1 {
                                    let sy = max(0, min(inH - 1, y + dy))
                                    let sRow = sBase.advanced(by: sy * srcBuf.rowBytes)
                                    for dx in -1...1 {
                                        let sx = max(0, min(inW - 1, x + dx))
                                        vals[k] = sRow.load(fromByteOffset: sx * 4 + c, as: UInt8.self)
                                        k += 1
                                    }
                                }
                                vals.sort()
                                dRow.storeBytes(of: vals[4], toByteOffset: off + c, as: UInt8.self)
                            }
                            let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .cas(let strength):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let wgt = Int16(max(1, Int((strength * 4.0).rounded())))
            var kernel: [Int16] = [0, -wgt, 0, -wgt, 4 * wgt + 4, -wgt, 0, -wgt, 0]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 4, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .scharr:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [-3, 0, 3, -10, 0, 10, -3, 0, 3]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 4, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .convolution(var kernel, let divisor):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, divisor, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .inflate, .deflate:
            let isInflate = if case .inflate = filter { true } else { false }
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [1, 1, 1, 1, 0, 1, 1, 1, 1]
            let blurred = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                blurred.withUnsafeVImageBuffer { bBuf in
                    var s = srcBuf
                    var b = bBuf
                    _ = vImageConvolve_ARGB8888(
                        &s, &b, nil, 0, 0, &kernel, 3, 3, 8, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            input.withUnsafeVImageBuffer { srcBuf in
                blurred.withUnsafeVImageBuffer { bBuf in
                    dest.withUnsafeVImageBuffer { dstBuf in
                        guard let sBase = srcBuf.data, let bBase = bBuf.data, let dBase = dstBuf.data else { return }
                        for y in 0..<inH {
                            let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                            let bRow = bBase.advanced(by: y * bBuf.rowBytes)
                            let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                            for x in 0..<inW {
                                let off = x * 4
                                for c in 0..<3 {
                                    let sv = sRow.load(fromByteOffset: off + c, as: UInt8.self)
                                    let bv = bRow.load(fromByteOffset: off + c, as: UInt8.self)
                                    dRow.storeBytes(
                                        of: isInflate ? max(sv, bv) : min(sv, bv), toByteOffset: off + c, as: UInt8.self
                                    )
                                }
                                dRow.storeBytes(
                                    of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                    as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .limiter(let lo, let hi):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let v = sRow.load(fromByteOffset: off + c, as: UInt8.self)
                                dRow.storeBytes(of: max(lo, min(hi, v)), toByteOffset: off + c, as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .colorcontrast(let rc, let gc, let bc):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let factors = [1.0 + bc, 1.0 + gc, 1.0 + rc]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let v =
                                    (Double(sRow.load(fromByteOffset: off + c, as: UInt8.self)) - 127.5) * factors[c]
                                    + 127.5
                                dRow.storeBytes(
                                    of: UInt8(max(0, min(255, Int(v.rounded())))), toByteOffset: off + c, as: UInt8.self
                                )
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .colorize(let hue, let sat):
            let rad = hue * Double.pi / 180.0
            let tintR = (0.5 + 0.5 * cos(rad)) * 255.0
            let tintG = (0.5 + 0.5 * cos(rad - 2.0 * Double.pi / 3.0)) * 255.0
            let tintB = (0.5 + 0.5 * cos(rad + 2.0 * Double.pi / 3.0)) * 255.0
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            let g = Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            let lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int((b * (1.0 - sat) + tintB * lum * sat).rounded())))),
                                toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int((g * (1.0 - sat) + tintG * lum * sat).rounded())))),
                                toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int((r * (1.0 - sat) + tintR * lum * sat).rounded())))),
                                toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .colortemperature(let kelvin):
            let temp = kelvin / 100.0
            let rMult =
                temp <= 66.0 ? 1.0 : max(0.0, min(1.0, (329.698727446 * pow(temp - 60.0, -0.1332047592)) / 255.0))
            let gMult =
                temp <= 66.0
                ? max(0.0, min(1.0, (99.4708025861 * log(max(1.0, temp)) - 161.1195681661) / 255.0))
                : max(0.0, min(1.0, (288.1221695283 * pow(temp - 60.0, -0.0755148492)) / 255.0))
            let bMult =
                temp >= 66.0
                ? 1.0
                : (temp <= 19.0
                    ? 0.0 : max(0.0, min(1.0, (138.5177312231 * log(max(1.0, temp - 10.0)) - 305.0447927307) / 255.0)))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            dRow.storeBytes(
                                of: UInt8(
                                    max(
                                        0,
                                        min(
                                            255,
                                            Int(
                                                (Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self)) * bMult)
                                                    .rounded())))), toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(
                                    max(
                                        0,
                                        min(
                                            255,
                                            Int(
                                                (Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self)) * gMult)
                                                    .rounded())))), toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(
                                    max(
                                        0,
                                        min(
                                            255,
                                            Int(
                                                (Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self)) * rMult)
                                                    .rounded())))), toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .vibrance(let intensity):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            let g = Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            let avg = (r + g + b) / 3.0
                            let mx = max(r, max(g, b))
                            let amt = (abs(mx - avg) * 2.0 / 255.0) * (-intensity)
                            let nb = b + (mx - b) * amt
                            let ng = g + (mx - g) * amt
                            let nr = r + (mx - r) * amt
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(nb.rounded())))), toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(ng.rounded())))), toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(nr.rounded())))), toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .scroll(let h, let v):
            let dx = Int((h * Double(inW)).rounded())
            let dy = Int((v * Double(inH)).rounded())
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sy = ((y + dy) % inH + inH) % inH
                        let sRow = sBase.advanced(by: sy * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let sx = ((x + dx) % inW + inW) % inW
                            for c in 0..<4 {
                                dRow.storeBytes(
                                    of: sRow.load(fromByteOffset: sx * 4 + c, as: UInt8.self), toByteOffset: x * 4 + c,
                                    as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .swapuv:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = sRow.load(fromByteOffset: off + 0, as: UInt8.self)
                            let g = sRow.load(fromByteOffset: off + 1, as: UInt8.self)
                            let r = sRow.load(fromByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(of: r, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: g, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: b, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .drawgrid(let gw, let gh, let thickness, let rgba):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        let onH = (y % gh) < thickness
                        for x in 0..<inW {
                            let off = x * 4
                            if onH || (x % gw) < thickness {
                                dRow.storeBytes(of: rgba.2, toByteOffset: off + 0, as: UInt8.self)
                                dRow.storeBytes(of: rgba.1, toByteOffset: off + 1, as: UInt8.self)
                                dRow.storeBytes(of: rgba.0, toByteOffset: off + 2, as: UInt8.self)
                                dRow.storeBytes(of: rgba.3, toByteOffset: off + 3, as: UInt8.self)
                            } else {
                                for c in 0..<4 {
                                    dRow.storeBytes(
                                        of: sRow.load(fromByteOffset: off + c, as: UInt8.self), toByteOffset: off + c,
                                        as: UInt8.self)
                                }
                            }
                        }
                    }
                }
            }
            return dest

        case .bilateral, .hqdn3d:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageTentConvolve_ARGB8888(&sBuf, &dBuf, nil, 0, 0, 3, 3, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .bwdif:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        if y % 2 == 0 || y == inH - 1 {
                            memcpy(dRow, sBase.advanced(by: y * srcBuf.rowBytes), inW * 4)
                        } else {
                            let prev = sBase.advanced(by: (y - 1) * srcBuf.rowBytes)
                            let next = sBase.advanced(by: (y + 1) * srcBuf.rowBytes)
                            for i in 0..<(inW * 4) {
                                let a = Int(prev.load(fromByteOffset: i, as: UInt8.self))
                                let b = Int(next.load(fromByteOffset: i, as: UInt8.self))
                                dRow.storeBytes(of: UInt8((a + b) / 2), toByteOffset: i, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest

        case .signalstats, .cropdetect, .blackdetect, .blurdetect, .copy, .setdar, .setsar,
            .showinfo, .weave, .separatefields, .metadataPassthrough:
            return input

        case .premultiply:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var s = srcBuf
                    var d = dstBuf
                    _ = vImagePremultiplyData_RGBA8888(&s, &d, vImage_Flags(kvImageNoFlags))
                }
            }
            return dest

        case .unpremultiply:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var s = srcBuf
                    var d = dstBuf
                    _ = vImageUnpremultiplyData_RGBA8888(&s, &d, vImage_Flags(kvImageNoFlags))
                }
            }
            return dest

        case .alphaextract:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let a = sRow.load(fromByteOffset: off + 3, as: UInt8.self)
                            dRow.storeBytes(of: a, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: a, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: a, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(of: 255, toByteOffset: off + 3, as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .pseudocolor:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            let g = Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            let t = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
                            let nr = UInt8(max(0, min(255, Int((sin(t * .pi) * 255.0).rounded()))))
                            let ng = UInt8(max(0, min(255, Int((t * 255.0).rounded()))))
                            let nb = UInt8(max(0, min(255, Int(((1.0 - t) * 255.0).rounded()))))
                            dRow.storeBytes(of: nb, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: ng, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: nr, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .chromahold(let rgba, let similarity):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let thr = similarity * 442.0
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            let g = Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            let dr = r - Double(rgba.0)
                            let dg = g - Double(rgba.1)
                            let db = b - Double(rgba.2)
                            let dist = sqrt(dr * dr + dg * dg + db * db)
                            if dist <= thr {
                                dRow.storeBytes(of: UInt8(b), toByteOffset: off + 0, as: UInt8.self)
                                dRow.storeBytes(of: UInt8(g), toByteOffset: off + 1, as: UInt8.self)
                                dRow.storeBytes(of: UInt8(r), toByteOffset: off + 2, as: UInt8.self)
                            } else {
                                let lum = UInt8(max(0, min(255, Int((0.299 * r + 0.587 * g + 0.114 * b).rounded()))))
                                dRow.storeBytes(of: lum, toByteOffset: off + 0, as: UInt8.self)
                                dRow.storeBytes(of: lum, toByteOffset: off + 1, as: UInt8.self)
                                dRow.storeBytes(of: lum, toByteOffset: off + 2, as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .dblur:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            var kernel: [Int16] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var s = srcBuf
                    var d = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &s, &d, nil, 0, 0, &kernel, 3, 3, 3, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dest

        case .colorcorrect(let rl, let bl, let rh, let bh):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            let g = Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            let r = Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                            let nb = b + (bl * (255.0 - b) + bh * b) * 0.5
                            let nr = r + (rl * (255.0 - r) + rh * r) * 0.5
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(nb.rounded())))), toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: UInt8(g), toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int(nr.rounded())))), toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .lut(let expr), .geq(let expr):
            var lut = [UInt8](repeating: 0, count: 256)
            for i in 0..<256 {
                let ctx = FilterExpr.Context(variables: ["val": Double(i), "minval": 0, "maxval": 255])
                lut[i] = UInt8(max(0, min(255, Int(expr.evaluate(in: ctx).rounded()))))
            }
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let v = Int(sRow.load(fromByteOffset: off + c, as: UInt8.self))
                                dRow.storeBytes(of: lut[v], toByteOffset: off + c, as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .coreimage(let filterName):
            return V13VideoFilters.applyCoreImageFilter(name: filterName, to: input)

        case .tonemap(let mode, let peak):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            for c in 0..<3 {
                                let v = Float(sRow.load(fromByteOffset: off + c, as: UInt8.self)) / 255.0
                                let mapped = V13VideoFilters.tonemapSample(v, mode: mode, peak: peak)
                                dRow.storeBytes(
                                    of: UInt8(max(0, min(255, Int((mapped * 255.0).rounded())))), toByteOffset: off + c,
                                    as: UInt8.self)
                            }
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .epx:
            return V13VideoFilters.scaleEPX2x(input)

        case .pixelize(let bw, let bh):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for by in stride(from: 0, to: inH, by: bh) {
                        let yEnd = min(inH, by + bh)
                        for bx in stride(from: 0, to: inW, by: bw) {
                            let xEnd = min(inW, bx + bw)
                            var sumB = 0
                            var sumG = 0
                            var sumR = 0
                            var count = 0
                            for y in by..<yEnd {
                                let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                                for x in bx..<xEnd {
                                    let off = x * 4
                                    sumB += Int(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                                    sumG += Int(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                                    sumR += Int(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                                    count += 1
                                }
                            }
                            let ab = UInt8(sumB / max(1, count))
                            let ag = UInt8(sumG / max(1, count))
                            let ar = UInt8(sumR / max(1, count))
                            for y in by..<yEnd {
                                let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                                for x in bx..<xEnd {
                                    let off = x * 4
                                    dRow.storeBytes(of: ab, toByteOffset: off + 0, as: UInt8.self)
                                    dRow.storeBytes(of: ag, toByteOffset: off + 1, as: UInt8.self)
                                    dRow.storeBytes(of: ar, toByteOffset: off + 2, as: UInt8.self)
                                    dRow.storeBytes(of: 255, toByteOffset: off + 3, as: UInt8.self)
                                }
                            }
                        }
                    }
                }
            }
            return dest

        case .lumakey(let threshold, let tolerance):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = sRow.load(fromByteOffset: off + 0, as: UInt8.self)
                            let g = sRow.load(fromByteOffset: off + 1, as: UInt8.self)
                            let r = sRow.load(fromByteOffset: off + 2, as: UInt8.self)
                            let lum = (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 255.0
                            let alpha: UInt8 = abs(lum - threshold) <= tolerance ? 0 : 255
                            dRow.storeBytes(of: b, toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(of: g, toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(of: r, toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(of: alpha, toByteOffset: off + 3, as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .rgbashift(let rh, let gh, let bh):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let bx = max(0, min(inW - 1, x + bh))
                            let gx = max(0, min(inW - 1, x + gh))
                            let rx = max(0, min(inW - 1, x + rh))
                            let off = x * 4
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: bx * 4 + 0, as: UInt8.self), toByteOffset: off + 0,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: gx * 4 + 1, as: UInt8.self), toByteOffset: off + 1,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: rx * 4 + 2, as: UInt8.self), toByteOffset: off + 2,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .normalize:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var s = srcBuf
                    var d = dstBuf
                    _ = vImageContrastStretch_ARGB8888(&s, &d, vImage_Flags(kvImageNoFlags))
                }
            }
            return dest

        case .grayworld:
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    var sB = 0.0
                    var sG = 0.0
                    var sR = 0.0
                    let total = Double(max(1, inW * inH))
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            sB += Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self))
                            sG += Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self))
                            sR += Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self))
                        }
                    }
                    let avg = (sR + sG + sB) / (3.0 * total)
                    let gB = avg / max(1.0, sB / total)
                    let gG = avg / max(1.0, sG / total)
                    let gR = avg / max(1.0, sR / total)
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            dRow.storeBytes(
                                of: UInt8(
                                    max(
                                        0,
                                        min(
                                            255,
                                            Int(
                                                (Double(sRow.load(fromByteOffset: off + 0, as: UInt8.self)) * gB)
                                                    .rounded())))), toByteOffset: off + 0, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(
                                    max(
                                        0,
                                        min(
                                            255,
                                            Int(
                                                (Double(sRow.load(fromByteOffset: off + 1, as: UInt8.self)) * gG)
                                                    .rounded())))), toByteOffset: off + 1, as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(
                                    max(
                                        0,
                                        min(
                                            255,
                                            Int(
                                                (Double(sRow.load(fromByteOffset: off + 2, as: UInt8.self)) * gR)
                                                    .rounded())))), toByteOffset: off + 2, as: UInt8.self)
                            dRow.storeBytes(
                                of: sRow.load(fromByteOffset: off + 3, as: UInt8.self), toByteOffset: off + 3,
                                as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .delogo(let dx, let dy, let dw, let dh):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        memcpy(
                            dBase.advanced(by: y * dstBuf.rowBytes), sBase.advanced(by: y * srcBuf.rowBytes), inW * 4)
                    }
                    let x0 = max(1, min(inW - 2, dx))
                    let y0 = max(1, min(inH - 2, dy))
                    let x1 = max(x0, min(inW - 2, dx + dw - 1))
                    let y1 = max(y0, min(inH - 2, dy + dh - 1))
                    for y in y0...y1 {
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let ty = Double(y - y0) / Double(max(1, y1 - y0))
                        let topRow = sBase.advanced(by: (y0 - 1) * srcBuf.rowBytes)
                        let botRow = sBase.advanced(by: (y1 + 1) * srcBuf.rowBytes)
                        for x in x0...x1 {
                            let tx = Double(x - x0) / Double(max(1, x1 - x0))
                            for c in 0..<3 {
                                let l = Double(sRow.load(fromByteOffset: (x0 - 1) * 4 + c, as: UInt8.self))
                                let r = Double(sRow.load(fromByteOffset: (x1 + 1) * 4 + c, as: UInt8.self))
                                let t = Double(topRow.load(fromByteOffset: x * 4 + c, as: UInt8.self))
                                let b = Double(botRow.load(fromByteOffset: x * 4 + c, as: UInt8.self))
                                let interp = 0.5 * (l * (1.0 - tx) + r * tx + t * (1.0 - ty) + b * ty)
                                dRow.storeBytes(
                                    of: UInt8(max(0, min(255, Int(interp.rounded())))), toByteOffset: x * 4 + c,
                                    as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest
        }
    }

    private func convertThroughPixelFormat(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        targetFormat: RawPixelFormat
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        if targetFormat == .bgra { return input }
        let w = input.width
        let h = input.height
        let convW = (targetFormat == .yuv420p || targetFormat == .nv12) ? (w & ~1) : w
        let convH = (targetFormat == .yuv420p || targetFormat == .nv12) ? (h & ~1) : h
        guard convW > 0, convH > 0, let dims = try? VideoDimensions(width: convW, height: convH) else {
            return input
        }

        let packedRowBytes = convW * 4
        var srcBGRA = [UInt8](repeating: 0, count: convH * packedRowBytes)
        input.withUnsafeVImageBuffer { buf in
            srcBGRA.withUnsafeMutableBytes { dstRaw in
                guard let sBase = buf.data, let dBase = dstRaw.baseAddress else { return }
                for y in 0..<convH {
                    memcpy(
                        dBase.advanced(by: y * packedRowBytes), sBase.advanced(by: y * buf.rowBytes),
                        packedRowBytes)
                }
            }
        }

        var intermediate = [UInt8](
            repeating: 0, count: targetFormat.frameByteCount(width: convW, height: convH))
        var roundTripBGRA = [UInt8](repeating: 0, count: srcBGRA.count)
        let matrix: VideoColorMatrix = convW >= 1280 ? .bt709 : .bt601
        do {
            try RawPixelPipeline.convertFrame(
                src: srcBGRA.span,
                srcFormat: .bgra,
                srcDims: dims,
                dst: &intermediate,
                dstFormat: targetFormat,
                dstDims: dims,
                colorMatrix: matrix
            )
            try RawPixelPipeline.convertFrame(
                src: intermediate.span,
                srcFormat: targetFormat,
                srcDims: dims,
                dst: &roundTripBGRA,
                dstFormat: .bgra,
                dstDims: dims,
                colorMatrix: matrix
            )
        } catch {
            return input
        }

        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)
        if convW != w || convH != h {
            input.copy(to: dest)
        }
        dest.withUnsafeVImageBuffer { dstBuf in
            roundTripBGRA.withUnsafeBytes { raw in
                guard let sBase = raw.baseAddress, let dBase = dstBuf.data else { return }
                for y in 0..<convH {
                    memcpy(
                        dBase.advanced(by: y * dstBuf.rowBytes), sBase.advanced(by: y * packedRowBytes),
                        packedRowBytes)
                }
            }
        }
        return dest
    }

    private func scaleStraightBGRA(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        toWidth outW: Int,
        height outH: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: outW, height: outH)
        if Self.hasPartialAlpha(input) {
            let premul = Self.premultiply(input)
            premul.scale(destination: dest)
            return Self.unpremultiply(dest)
        } else {
            input.scale(destination: dest)
            return dest
        }
    }

    private func applyChannelLUTs(
        to input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        bLUT: inout [UInt8],
        gLUT: inout [UInt8],
        rLUT: inout [UInt8]
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        var alphaLUT = (0..<256).map { UInt8($0) }
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: input.width, height: input.height)
        input.withUnsafeVImageBuffer { srcBuf in
            dest.withUnsafeVImageBuffer { dstBuf in
                var sBuf = srcBuf
                var dBuf = dstBuf
                bLUT.withUnsafeMutableBufferPointer { bPtr in
                    gLUT.withUnsafeMutableBufferPointer { gPtr in
                        rLUT.withUnsafeMutableBufferPointer { rPtr in
                            alphaLUT.withUnsafeMutableBufferPointer { aPtr in
                                _ = vImageTableLookUp_ARGB8888(
                                    &sBuf,
                                    &dBuf,
                                    bPtr.baseAddress,
                                    gPtr.baseAddress,
                                    rPtr.baseAddress,
                                    aPtr.baseAddress,
                                    vImage_Flags(kvImageNoFlags)
                                )
                            }
                        }
                    }
                }
            }
        }
        return dest
    }

    private func applyGammaLUT(
        to input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        gamma: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let invGamma = 1.0 / max(0.1, min(10.0, gamma))
        var rgbLUT = (0..<256).map { i -> UInt8 in
            let v = Int((pow(Double(i) / 255.0, invGamma) * 255.0).rounded())
            return UInt8(max(0, min(255, v)))
        }
        var alphaLUT = (0..<256).map { UInt8($0) }
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: input.width, height: input.height)
        input.withUnsafeVImageBuffer { srcBuf in
            dest.withUnsafeVImageBuffer { dstBuf in
                var sBuf = srcBuf
                var dBuf = dstBuf
                rgbLUT.withUnsafeMutableBufferPointer { cPtr in
                    alphaLUT.withUnsafeMutableBufferPointer { aPtr in
                        // Memory layout is BGRA: bytes 0,1,2 use gamma LUT, byte 3 (alpha) is identity
                        _ = vImageTableLookUp_ARGB8888(
                            &sBuf,
                            &dBuf,
                            cPtr.baseAddress,
                            cPtr.baseAddress,
                            cPtr.baseAddress,
                            aPtr.baseAddress,
                            vImage_Flags(kvImageNoFlags)
                        )
                    }
                }
            }
        }
        return dest
    }

    public static func hasPartialAlpha(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>) -> Bool {
        var found = false
        let w = input.width
        let h = input.height
        input.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            for row in 0..<h {
                let rowPtr = base.advanced(by: row * buf.rowBytes)
                for x in 0..<w {
                    if rowPtr.load(fromByteOffset: x * 4 + 3, as: UInt8.self) < 255 {
                        found = true
                        return
                    }
                }
            }
        }
        return found
    }

    public static func premultiply(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>)
        -> vImage.PixelBuffer<vImage.Interleaved8x4>
    {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: input.width, height: input.height)
        input.withUnsafeVImageBuffer { srcBuf in
            dest.withUnsafeVImageBuffer { dstBuf in
                var sBuf = srcBuf
                var dBuf = dstBuf
                _ = vImagePremultiplyData_RGBA8888(&sBuf, &dBuf, vImage_Flags(kvImageNoFlags))
            }
        }
        return dest
    }

    public static func unpremultiply(_ input: vImage.PixelBuffer<vImage.Interleaved8x4>)
        -> vImage.PixelBuffer<vImage.Interleaved8x4>
    {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: input.width, height: input.height)
        input.withUnsafeVImageBuffer { srcBuf in
            dest.withUnsafeVImageBuffer { dstBuf in
                var sBuf = srcBuf
                var dBuf = dstBuf
                _ = vImageUnpremultiplyData_RGBA8888(&sBuf, &dBuf, vImage_Flags(kvImageNoFlags))
            }
        }
        return dest
    }

    private func applyColorMatrix(
        to input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        matrix: inout [Int16],
        divisor: Int32,
        preBias: inout [Int16],
        postBias: inout [Int32]
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: input.width, height: input.height)
        input.withUnsafeVImageBuffer { srcBuf in
            dest.withUnsafeVImageBuffer { dstBuf in
                var sBuf = srcBuf
                var dBuf = dstBuf
                _ = vImageMatrixMultiply_ARGB8888(
                    &sBuf,
                    &dBuf,
                    &matrix,
                    divisor,
                    &preBias,
                    &postBias,
                    vImage_Flags(kvImageNoFlags)
                )
            }
        }
        return dest
    }

    private func resolveScaleDimensions(inW: Int, inH: Int, targetW: Int, targetH: Int) -> (Int, Int) {
        if targetW > 0 && targetH > 0 {
            return (targetW, targetH)
        }
        if targetW > 0 && targetH < 0 {
            var computed = Int((Double(inH) * Double(targetW) / Double(inW)).rounded())
            if targetH == -2 && computed % 2 != 0 { computed += 1 }
            return (targetW, max(2, computed))
        }
        if targetH > 0 && targetW < 0 {
            var computed = Int((Double(inW) * Double(targetH) / Double(inH)).rounded())
            if targetW == -2 && computed % 2 != 0 { computed += 1 }
            return (max(2, computed), targetH)
        }
        return (inW, inH)
    }
}
