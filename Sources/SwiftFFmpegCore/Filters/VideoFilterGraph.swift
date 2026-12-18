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
    case lut3d(lut: V12Filters.CubeLUT3D)
    case bbox(minVal: UInt8)
    case entropy
    case histogram(height: Int)
    case palettegen
    case paletteuse
    case format(RawPixelFormat)
    case fps(Double)
    case colorhold(rgba: (UInt8, UInt8, UInt8, UInt8), similarity: Double, blend: Double)
    case swaprect(w: Int, h: Int, x1: Int, y1: Int, x2: Int, y2: Int)
    case super2xsai
    case xbr(scale: Int)
    case zoompan(zoomExpr: FilterExpr, xExpr: FilterExpr, yExpr: FilterExpr, outWidth: Int?, outHeight: Int?)
    case trim(startSeconds: Double?, endSeconds: Double?)
    case tile(cols: Int, rows: Int)
    case tblend(mode: String)
    case tmix(frames: Int)
    case tmedian(radius: Int)
    case tpad(startFrames: Int, stopFrames: Int)
    case amplify(radius: Int, factor: Double, threshold: Double)
    case atadenoise(size: Int, threshold: Double)
    case deflicker(size: Int)
    case deblock(blockSize: Int, alpha: Double, beta: Double)
    case chromanr(threshold: Double, radius: Int)
    case yaepblur(radius: Int, sigma: Double)
    case waveform
    case vectorscope
    case perspective(
        x0Expr: FilterExpr, y0Expr: FilterExpr,
        x1Expr: FilterExpr, y1Expr: FilterExpr,
        x2Expr: FilterExpr, y2Expr: FilterExpr,
        x3Expr: FilterExpr, y3Expr: FilterExpr)
    case v360(outputProj: String, yaw: Double, pitch: Double, roll: Double, fov: Double)
    case reverse
    case nullsink
    // v1.6 Apple Silicon Creator & Broadcast Video Filters
    case lut1d(lut: V16CreatorVideoFilters.CubeLUT1D)
    case selectivecolor(config: V16CreatorVideoFilters.SelectiveColorConfig)
    case huesaturation(hue: Double, saturation: Double, intensity: Double, strength: Double)
    case hsvkey(hue: Double, sat: Double, val: Double, similarity: Double, blend: Double)
    case hsvhold(hue: Double, sat: Double, val: Double, similarity: Double, blend: Double)
    case colormatrix(src: String, dst: String)
    case colorspace(target: String, limitedRange: Bool)
    case shear(shx: Double, shy: Double, rgba: (UInt8, UInt8, UInt8, UInt8))
    case tiltandshift(start: Double, end: Double, blur: Int)
    case gradfun(strength: Double, radius: Int)
    case nlmeans(strength: Double, patch: Int, research: Int)
    case dctdnoiz(sigma: Double)
    case fftfilt(dcOffset: Double, weightExpr: FilterExpr?)
    case fftdnoiz(sigma: Double, amount: Double)
    case owdenoise(depth: Int, strength: Double)
    case vaguedenoiser(threshold: Double, levels: Int, soft: Bool)
    case removegrain(mode: Int)
    case smartblur(radius: Int, strength: Double, threshold: Double)
    case sab(radius: Int, strength: Double, threshold: Double)
    case spp(sigma: Double, soft: Bool)
    case fspp(sigma: Double)
    case pp7(sigma: Double)
    case uspp(sigma: Double)
    case hqx(scale: Int)
    case floodfill(x: Int, y: Int, srcRGBA: (UInt8, UInt8, UInt8, UInt8)?, dstRGBA: (UInt8, UInt8, UInt8, UInt8))
    case maskfun(low: UInt8, high: UInt8, fill: UInt8)
    case shufflepixels(mode: String, inverse: Bool, blockW: Int, blockH: Int, seed: UInt64)
    case elbg(codebookLength: Int, steps: Int)
    case latticepal
    case removelogo(maskPath: String?)
    case dedot
    case backgroundkey(threshold: Double, similarity: Double, blend: Double)
    case lagfun(decay: Double)
    case tlut2(expr: FilterExpr)
    case tmidequalizer
    case photosensitivity(threshold: Double)
    case deshake(rx: Int, ry: Int)
    case scaleVT(widthExpr: FilterExpr, heightExpr: FilterExpr)
    case transposeVT(mode: Int)
    case yadifVT
    case premultiplyDynamic(unpremultiply: Bool)
    case hwupload
    case hwdownload
    case hwmap
    case ciescope(size: Int)
    case oscilloscope(cx: Double, cy: Double, size: Double)
    case datascope(x: Int, y: Int, width: Int, height: Int)
    case pixscope(rx: Double, ry: Double, rw: Int, rh: Int)
    case thistogram(width: Int)
    case showpalette(tileSize: Int)
    case drawgraph(width: Int, height: Int)
    case graphmonitor(width: Int, height: Int)
    case scdet(threshold: Double)
    case blackframe(amount: Double, threshold: Double)
    case freezedetect(noise: Double)
    case blockdetect(period: Int)
    case bitplanenoise(bit: Int)
    case siti
    case vmafmotion
    case colordetect
    case greyedge
    case idet
    case vfrdet
    case readeia608
    case readvitc
    case field(isBottom: Bool)
    case interlace(topFieldFirst: Bool)
    case tinterlace(topFieldFirst: Bool)
    case doubleweave
    case fieldorder(topFieldFirst: Bool)
    case phase
    case w3fdif(parityBottom: Bool)
    case estdif
    case kerndeint(thresh: Int)
    case mcdeint
    case il(deinterleave: Bool)
    case telecine
    case detelecine
    case pullup
    case repeatfields
    case dejudder
    case minterpolate(blendWeight: Double)
    case mestimate
    case findRect
    case coverRect(x: Int, y: Int, w: Int, h: Int)
    case untile(cols: Int, rows: Int)
    case framerate(Double)
    case framestep(step: Int)
    case loop(count: Int)
    case mpdecimate
    case random
    case shuffleframes
    case thumbnail
    case bench
    case latency
    case setfield
    case setparams
    case setrange
    case settb
    case noformat
    case perms
    case metadata
    case sidedata
    case addroi
    case cue
    case realtime
    case pixdesctest
    case buffersink
    // v1.7 Remaining Native Filters
    case sendcmd(intervals: [V17RemainingFilters.SendCmdInterval])
    case fieldhint(entries: [V17RemainingFilters.FieldHintEntry], mode: V17RemainingFilters.FieldHintMode)
    case fsync(table: V17RemainingFilters.FSyncTable?)
    case qp(expr: FilterExpr?)
    case ccrepack
    case codecview(options: V17RemainingFilters.CodecViewOptions)
    case nnedi(options: V17RemainingFilters.NNEDIOptions, weights: V17RemainingFilters.NNEDIWeights?)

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

            case "lut3d":
                guard let path = kv["file"] ?? positional.first, !path.isEmpty else {
                    throw FFmpegError.invalidArguments("lut3d requires file=<path.cube>")
                }
                let text = try String(contentsOfFile: path, encoding: .utf8)
                let lut = try V12Filters.parseCubeLUT(text)
                result.append(.lut3d(lut: lut))

            case "bbox":
                let minV = UInt8(max(0, min(255, Int(kv["min_val"] ?? positional.first ?? "16") ?? 16)))
                result.append(.bbox(minVal: minV))

            case "entropy":
                result.append(.entropy)

            case "histogram":
                let h = max(16, min(1024, Int(kv["level_height"] ?? kv["h"] ?? "200") ?? 200))
                result.append(.histogram(height: h))

            case "palettegen":
                result.append(.palettegen)

            case "paletteuse":
                result.append(.paletteuse)

            case "colorhold":
                let col = parseColorRGBA(kv["color"] ?? positional.first ?? "red")
                let sim = Double(kv["similarity"] ?? "0.15") ?? 0.15
                let blend = Double(kv["blend"] ?? "0.0") ?? 0.0
                result.append(.colorhold(rgba: col, similarity: sim, blend: blend))

            case "swaprect":
                let sw = Int(kv["w"] ?? (positional.count > 0 ? positional[0] : "16")) ?? 16
                let sh = Int(kv["h"] ?? (positional.count > 1 ? positional[1] : "16")) ?? 16
                let x1 = Int(kv["x1"] ?? (positional.count > 2 ? positional[2] : "0")) ?? 0
                let y1 = Int(kv["y1"] ?? (positional.count > 3 ? positional[3] : "0")) ?? 0
                let x2 = Int(kv["x2"] ?? (positional.count > 4 ? positional[4] : "16")) ?? 16
                let y2 = Int(kv["y2"] ?? (positional.count > 5 ? positional[5] : "0")) ?? 0
                result.append(.swaprect(w: sw, h: sh, x1: x1, y1: y1, x2: x2, y2: y2))

            case "super2xsai":
                result.append(.super2xsai)

            case "xbr":
                let n = Int(kv["n"] ?? positional.first ?? "3") ?? 3
                result.append(.xbr(scale: [2, 3, 4].contains(n) ? n : 3))

            case "zoompan":
                let zExpr = try FilterExpr.parse(kv["z"] ?? kv["zoom"] ?? "1.2")
                let xExpr = try FilterExpr.parse(kv["x"] ?? "0")
                let yExpr = try FilterExpr.parse(kv["y"] ?? "0")
                var outW: Int?
                var outH: Int?
                if let sStr = kv["s"], let d = try? VideoDimensions(parsing: sStr) {
                    outW = d.width
                    outH = d.height
                }
                result.append(.zoompan(zoomExpr: zExpr, xExpr: xExpr, yExpr: yExpr, outWidth: outW, outHeight: outH))

            case "trim":
                let st = (kv["start"]).flatMap(Double.init)
                let en = (kv["end"]).flatMap(Double.init)
                result.append(.trim(startSeconds: st, endSeconds: en))

            case "tile":
                let layout = kv["layout"] ?? positional.first ?? "2x2"
                let parts = layout.lowercased().split(separator: "x")
                let cols = parts.count >= 1 ? max(1, Int(parts[0]) ?? 2) : 2
                let rows = parts.count >= 2 ? max(1, Int(parts[1]) ?? 2) : 2
                result.append(.tile(cols: cols, rows: rows))

            case "tblend":
                let mode = kv["all_mode"] ?? kv["c0_mode"] ?? positional.first ?? "average"
                result.append(.tblend(mode: mode))

            case "tmix":
                let frames = max(2, min(16, Int(kv["frames"] ?? positional.first ?? "3") ?? 3))
                result.append(.tmix(frames: frames))

            case "tmedian":
                let radius = max(1, min(8, Int(kv["radius"] ?? positional.first ?? "1") ?? 1))
                result.append(.tmedian(radius: radius))

            case "tpad":
                let st = max(0, Int(kv["start"] ?? "0") ?? 0)
                let sp = max(0, Int(kv["stop"] ?? "0") ?? 0)
                result.append(.tpad(startFrames: st, stopFrames: sp))

            case "amplify":
                let radius = max(1, min(8, Int(kv["radius"] ?? "2") ?? 2))
                let factor = max(0.0, Double(kv["factor"] ?? "2.0") ?? 2.0)
                let threshold = max(0.0, Double(kv["threshold"] ?? "10.0") ?? 10.0)
                result.append(.amplify(radius: radius, factor: factor, threshold: threshold))

            case "atadenoise":
                let size = max(3, min(15, Int(kv["s"] ?? kv["size"] ?? "5") ?? 5))
                let thr = max(0.01, Double(kv["0a"] ?? kv["threshold"] ?? "0.08") ?? 0.08)
                result.append(.atadenoise(size: size, threshold: thr))

            case "deflicker":
                let size = max(2, min(32, Int(kv["size"] ?? kv["s"] ?? positional.first ?? "5") ?? 5))
                result.append(.deflicker(size: size))

            case "deblock":
                let bs = max(4, min(32, Int(kv["block"] ?? "8") ?? 8))
                let alpha = max(0.01, min(1.0, Double(kv["alpha"] ?? "0.098") ?? 0.098))
                let beta = max(0.01, min(1.0, Double(kv["beta"] ?? "0.05") ?? 0.05))
                result.append(.deblock(blockSize: bs, alpha: alpha, beta: beta))

            case "chromanr":
                let thr = max(1.0, Double(kv["thres"] ?? kv["threshold"] ?? "30") ?? 30.0)
                let rad = max(1, min(6, Int(kv["sizew"] ?? kv["radius"] ?? "2") ?? 2))
                result.append(.chromanr(threshold: thr, radius: rad))

            case "yaepblur":
                let r = max(1, min(32, Int(kv["radius"] ?? kv["r"] ?? "3") ?? 3))
                let sigma = max(1.0, Double(kv["sigma"] ?? kv["s"] ?? "128") ?? 128.0)
                result.append(.yaepblur(radius: r, sigma: sigma))

            case "waveform":
                result.append(.waveform)

            case "vectorscope":
                result.append(.vectorscope)

            case "perspective":
                let x0 = try FilterExpr.parse(kv["x0"] ?? (positional.count > 0 ? positional[0] : "0"))
                let y0 = try FilterExpr.parse(kv["y0"] ?? (positional.count > 1 ? positional[1] : "0"))
                let x1 = try FilterExpr.parse(kv["x1"] ?? (positional.count > 2 ? positional[2] : "W"))
                let y1 = try FilterExpr.parse(kv["y1"] ?? (positional.count > 3 ? positional[3] : "0"))
                let x2 = try FilterExpr.parse(kv["x2"] ?? (positional.count > 4 ? positional[4] : "0"))
                let y2 = try FilterExpr.parse(kv["y2"] ?? (positional.count > 5 ? positional[5] : "H"))
                let x3 = try FilterExpr.parse(kv["x3"] ?? (positional.count > 6 ? positional[6] : "W"))
                let y3 = try FilterExpr.parse(kv["y3"] ?? (positional.count > 7 ? positional[7] : "H"))
                result.append(
                    .perspective(
                        x0Expr: x0, y0Expr: y0, x1Expr: x1, y1Expr: y1,
                        x2Expr: x2, y2Expr: y2, x3Expr: x3, y3Expr: y3))

            case "v360":
                let outProj = kv["output"] ?? (positional.count > 1 ? positional[1] : "flat")
                let yaw = Double(kv["yaw"] ?? "0") ?? 0
                let pitch = Double(kv["pitch"] ?? "0") ?? 0
                let roll = Double(kv["roll"] ?? "0") ?? 0
                let fov = Double(kv["h_fov"] ?? kv["d_fov"] ?? kv["fov"] ?? "90") ?? 90
                result.append(.v360(outputProj: outProj, yaw: yaw, pitch: pitch, roll: roll, fov: fov))

            case "reverse":
                result.append(.reverse)

            case "nullsink":
                result.append(.nullsink)

            case "lut1d":
                if let file = kv["file"] ?? positional.first, !file.isEmpty {
                    result.append(.lut1d(lut: try V16CreatorVideoFilters.CubeLUT1D.parse(filePath: file)))
                } else {
                    result.append(.lut1d(lut: .identity))
                }

            case "selectivecolor":
                func parseQuad(_ raw: String?) -> (Double, Double, Double, Double) {
                    guard let raw else { return (0, 0, 0, 0) }
                    let parts = raw.split(whereSeparator: { $0 == " " || $0 == "|" }).compactMap { Double($0) }
                    return (
                        parts.count > 0 ? parts[0] : 0,
                        parts.count > 1 ? parts[1] : 0,
                        parts.count > 2 ? parts[2] : 0,
                        parts.count > 3 ? parts[3] : 0
                    )
                }
                let rel = (kv["correction_method"]?.lowercased() == "relative")
                let cfg = V16CreatorVideoFilters.SelectiveColorConfig(
                    reds: parseQuad(kv["reds"]),
                    yellows: parseQuad(kv["yellows"]),
                    greens: parseQuad(kv["greens"]),
                    cyans: parseQuad(kv["cyans"]),
                    blues: parseQuad(kv["blues"]),
                    magentas: parseQuad(kv["magentas"]),
                    whites: parseQuad(kv["whites"]),
                    neutrals: parseQuad(kv["neutrals"]),
                    blacks: parseQuad(kv["blacks"]),
                    isRelative: rel
                )
                result.append(.selectivecolor(config: cfg))

            case "huesaturation":
                let h = Double(kv["hue"] ?? "0") ?? 0
                let s = Double(kv["saturation"] ?? "0") ?? 0
                let i = Double(kv["intensity"] ?? "0") ?? 0
                let str = Double(kv["strength"] ?? "100") ?? 100
                result.append(.huesaturation(hue: h, saturation: s, intensity: i, strength: str))

            case "hsvkey":
                let h = Double(kv["hue"] ?? "0") ?? 0
                let s = Double(kv["sat"] ?? "-1") ?? -1
                let v = Double(kv["val"] ?? "-1") ?? -1
                let sim = Double(kv["similarity"] ?? "0.15") ?? 0.15
                let bld = Double(kv["blend"] ?? "0.0") ?? 0.0
                result.append(.hsvkey(hue: h, sat: s, val: v, similarity: sim, blend: bld))

            case "hsvhold":
                let h = Double(kv["hue"] ?? "0") ?? 0
                let s = Double(kv["sat"] ?? "-1") ?? -1
                let v = Double(kv["val"] ?? "-1") ?? -1
                let sim = Double(kv["similarity"] ?? "0.15") ?? 0.15
                let bld = Double(kv["blend"] ?? "0.0") ?? 0.0
                result.append(.hsvhold(hue: h, sat: s, val: v, similarity: sim, blend: bld))

            case "colormatrix":
                let src = kv["src"] ?? (positional.count > 0 ? positional[0] : "bt601")
                let dst = kv["dst"] ?? (positional.count > 1 ? positional[1] : "bt709")
                result.append(.colormatrix(src: src, dst: dst))

            case "colorspace":
                let target = kv["all"] ?? kv["space"] ?? "bt709"
                let limited = (kv["range"]?.lowercased() == "tv" || kv["range"]?.lowercased() == "mpeg")
                result.append(.colorspace(target: target, limitedRange: limited))

            case "shear":
                let shx = Double(kv["shx"] ?? (positional.count > 0 ? positional[0] : "0.0")) ?? 0.0
                let shy = Double(kv["shy"] ?? (positional.count > 1 ? positional[1] : "0.0")) ?? 0.0
                let fill = parseColorRGBA(kv["fillcolor"] ?? kv["c"] ?? "black")
                result.append(.shear(shx: shx, shy: shy, rgba: fill))

            case "tiltandshift":
                let st = Double(kv["start"] ?? "0.35") ?? 0.35
                let en = Double(kv["end"] ?? "0.65") ?? 0.65
                let bl = max(1, Int(kv["blur"] ?? "4") ?? 4)
                result.append(.tiltandshift(start: st, end: en, blur: bl))

            case "gradfun":
                let str = Double(kv["strength"] ?? positional.first ?? "1.2") ?? 1.2
                let rad = max(4, min(32, Int(kv["radius"] ?? "8") ?? 8))
                result.append(.gradfun(strength: str, radius: rad))

            case "nlmeans":
                let s = Double(kv["s"] ?? positional.first ?? "1.0") ?? 1.0
                let p = max(3, min(7, Int(kv["p"] ?? "3") ?? 3))
                let r = max(3, min(9, Int(kv["r"] ?? "5") ?? 5))
                result.append(.nlmeans(strength: s, patch: p, research: r))

            case "dctdnoiz":
                let sig = Double(kv["sigma"] ?? kv["s"] ?? positional.first ?? "4.5") ?? 4.5
                result.append(.dctdnoiz(sigma: sig))

            case "fftfilt":
                let dc = Double(kv["dc_Y"] ?? kv["dc_U"] ?? "0") ?? 0
                let wRaw = kv["weight_Y"] ?? kv["weight_U"]
                let wExpr = try wRaw.map(FilterExpr.parse)
                result.append(.fftfilt(dcOffset: dc, weightExpr: wExpr))

            case "fftdnoiz":
                let sig = Double(kv["sigma"] ?? positional.first ?? "1.0") ?? 1.0
                let amt = Double(kv["amount"] ?? "1.0") ?? 1.0
                result.append(.fftdnoiz(sigma: sig, amount: amt))

            case "owdenoise":
                let d = max(1, min(4, Int(kv["depth"] ?? "2") ?? 2))
                let str = Double(kv["luma_strength"] ?? kv["ls"] ?? "4.0") ?? 4.0
                result.append(.owdenoise(depth: d, strength: str))

            case "vaguedenoiser":
                let thr = Double(kv["threshold"] ?? positional.first ?? "2.0") ?? 2.0
                let nsteps = max(1, min(4, Int(kv["nsteps"] ?? "2") ?? 2))
                let soft = (kv["method"]?.lowercased() != "hard")
                result.append(.vaguedenoiser(threshold: thr, levels: nsteps, soft: soft))

            case "removegrain":
                let m = max(0, min(24, Int(kv["m0"] ?? positional.first ?? "1") ?? 1))
                result.append(.removegrain(mode: m))

            case "smartblur":
                let r = max(1, min(4, Int((Double(kv["lr"] ?? kv["luma_radius"] ?? "1.5") ?? 1.5).rounded())))
                let str = Double(kv["ls"] ?? kv["luma_strength"] ?? "0.8") ?? 0.8
                let thr = Double(kv["lt"] ?? kv["luma_threshold"] ?? "15") ?? 15.0
                result.append(.smartblur(radius: r, strength: str, threshold: thr))

            case "sab":
                let r = max(1, min(4, Int((Double(kv["lr"] ?? kv["luma_radius"] ?? "1.5") ?? 1.5).rounded())))
                let str = Double(kv["ls"] ?? kv["luma_strength"] ?? "0.8") ?? 0.8
                let thr = Double(kv["cd"] ?? kv["luma_max_diff"] ?? "20") ?? 20.0
                result.append(.sab(radius: r, strength: str, threshold: thr))

            case "spp":
                let qp = Double(kv["qp"] ?? "6") ?? 6.0
                let soft = (kv["mode"]?.lowercased() == "soft")
                result.append(.spp(sigma: qp * 0.5, soft: soft))

            case "fspp":
                let qp = Double(kv["qp"] ?? "6") ?? 6.0
                result.append(.fspp(sigma: qp * 0.5))

            case "pp7":
                let qp = Double(kv["qp"] ?? "6") ?? 6.0
                result.append(.pp7(sigma: qp * 0.5))

            case "uspp":
                let qp = Double(kv["qp"] ?? "6") ?? 6.0
                result.append(.uspp(sigma: qp * 0.5))

            case "hqx":
                let n = Int(kv["n"] ?? positional.first ?? "2") ?? 2
                result.append(.hqx(scale: max(2, min(4, n))))

            case "floodfill":
                let fx = Int(kv["x"] ?? "0") ?? 0
                let fy = Int(kv["y"] ?? "0") ?? 0
                let d0 = UInt8(max(0, min(255, Int(kv["d0"] ?? "255") ?? 255)))
                let d1 = UInt8(max(0, min(255, Int(kv["d1"] ?? "0") ?? 0)))
                let d2 = UInt8(max(0, min(255, Int(kv["d2"] ?? "0") ?? 0)))
                let d3 = UInt8(max(0, min(255, Int(kv["d3"] ?? "255") ?? 255)))
                var srcCol: (UInt8, UInt8, UInt8, UInt8)?
                if let s0 = kv["s0"].flatMap(Int.init), let s1 = kv["s1"].flatMap(Int.init),
                    let s2 = kv["s2"].flatMap(Int.init)
                {
                    srcCol = (
                        UInt8(max(0, min(255, s0))), UInt8(max(0, min(255, s1))), UInt8(max(0, min(255, s2))), 255
                    )
                }
                result.append(.floodfill(x: fx, y: fy, srcRGBA: srcCol, dstRGBA: (d0, d1, d2, d3)))

            case "maskfun":
                let lo = UInt8(max(0, min(255, Int(kv["low"] ?? "10") ?? 10)))
                let hi = UInt8(max(0, min(255, Int(kv["high"] ?? "200") ?? 200)))
                let fill = UInt8(max(0, min(255, Int(kv["fill"] ?? "128") ?? 128)))
                result.append(.maskfun(low: lo, high: hi, fill: fill))

            case "shufflepixels":
                let mode = kv["mode"] ?? "horizontal"
                let inv = (kv["direction"]?.lowercased() == "inverse")
                let bw = max(1, Int(kv["width"] ?? "4") ?? 4)
                let bh = max(1, Int(kv["height"] ?? "4") ?? 4)
                let seed = UInt64(kv["seed"] ?? "42") ?? 42
                result.append(.shufflepixels(mode: mode, inverse: inv, blockW: bw, blockH: bh, seed: seed))

            case "elbg":
                let k = max(2, min(256, Int(kv["codebook_length"] ?? kv["l"] ?? "16") ?? 16))
                let steps = max(1, min(6, Int(kv["nb_steps"] ?? kv["n"] ?? "2") ?? 2))
                result.append(.elbg(codebookLength: k, steps: steps))

            case "latticepal":
                result.append(.latticepal)

            case "removelogo":
                result.append(.removelogo(maskPath: kv["filename"] ?? kv["f"] ?? positional.first))

            case "dedot":
                result.append(.dedot)

            case "backgroundkey":
                let thr = Double(kv["threshold"] ?? "0.08") ?? 0.08
                let sim = Double(kv["similarity"] ?? "0.10") ?? 0.10
                let bld = Double(kv["blend"] ?? "0.0") ?? 0.0
                result.append(.backgroundkey(threshold: thr, similarity: sim, blend: bld))

            case "lagfun":
                let dec = Double(kv["decay"] ?? positional.first ?? "0.95") ?? 0.95
                result.append(.lagfun(decay: dec))

            case "tlut2":
                let exprStr = kv["c0"] ?? positional.first ?? "(x+y)/2"
                result.append(.tlut2(expr: try FilterExpr.parse(exprStr)))

            case "tmidequalizer":
                result.append(.tmidequalizer)

            case "photosensitivity":
                let thr = Double(kv["threshold"] ?? "3.0") ?? 3.0
                result.append(.photosensitivity(threshold: thr))

            case "deshake":
                let rx = max(1, Int(kv["rx"] ?? "8") ?? 8)
                let ry = max(1, Int(kv["ry"] ?? "8") ?? 8)
                result.append(.deshake(rx: rx, ry: ry))

            case "scale_vt":
                let wStr = kv["w"] ?? kv["width"] ?? (positional.count > 0 ? positional[0] : "iw")
                let hStr = kv["h"] ?? kv["height"] ?? (positional.count > 1 ? positional[1] : "ih")
                result.append(.scaleVT(widthExpr: try FilterExpr.parse(wStr), heightExpr: try FilterExpr.parse(hStr)))

            case "transpose_vt":
                let dirStr = kv["dir"] ?? positional.first ?? "1"
                let mode = Int(dirStr) ?? 1
                result.append(.transposeVT(mode: max(0, min(3, mode))))

            case "yadif_videotoolbox":
                result.append(.yadifVT)

            case "premultiply_dynamic":
                let unpre = (kv["mode"]?.lowercased() == "unpremultiply")
                result.append(.premultiplyDynamic(unpremultiply: unpre))

            case "hwupload":
                result.append(.hwupload)
            case "hwdownload":
                result.append(.hwdownload)
            case "hwmap":
                result.append(.hwmap)

            case "ciescope":
                let s = max(64, min(1024, Int(kv["size"] ?? kv["s"] ?? "256") ?? 256))
                result.append(.ciescope(size: s))

            case "oscilloscope":
                let cx = Double(kv["x"] ?? "0.5") ?? 0.5
                let cy = Double(kv["y"] ?? "0.5") ?? 0.5
                let s = Double(kv["s"] ?? "0.8") ?? 0.8
                result.append(.oscilloscope(cx: cx, cy: cy, size: s))

            case "datascope":
                var ow = 128
                var oh = 128
                if let sStr = kv["s"] ?? kv["size"], let d = try? VideoDimensions(parsing: sStr) {
                    ow = d.width
                    oh = d.height
                }
                let x = Int(kv["x"] ?? "0") ?? 0
                let y = Int(kv["y"] ?? "0") ?? 0
                result.append(.datascope(x: x, y: y, width: ow, height: oh))

            case "pixscope":
                let rx = Double(kv["x"] ?? "0.5") ?? 0.5
                let ry = Double(kv["y"] ?? "0.5") ?? 0.5
                let rw = max(1, Int(kv["w"] ?? "7") ?? 7)
                let rh = max(1, Int(kv["h"] ?? "7") ?? 7)
                result.append(.pixscope(rx: rx, ry: ry, rw: rw, rh: rh))

            case "thistogram":
                let tw = max(16, Int(kv["width"] ?? kv["w"] ?? "64") ?? 64)
                result.append(.thistogram(width: tw))

            case "showpalette":
                let ts = max(1, min(64, Int(kv["s"] ?? positional.first ?? "8") ?? 8))
                result.append(.showpalette(tileSize: ts))

            case "drawgraph":
                var gw = 128
                var gh = 64
                if let sStr = kv["size"] ?? kv["s"], let d = try? VideoDimensions(parsing: sStr) {
                    gw = d.width
                    gh = d.height
                }
                result.append(.drawgraph(width: gw, height: gh))

            case "graphmonitor":
                var gw = 128
                var gh = 64
                if let sStr = kv["size"] ?? kv["s"], let d = try? VideoDimensions(parsing: sStr) {
                    gw = d.width
                    gh = d.height
                }
                result.append(.graphmonitor(width: gw, height: gh))

            case "scdet":
                let thr = Double(kv["threshold"] ?? kv["t"] ?? "10.0") ?? 10.0
                result.append(.scdet(threshold: thr))

            case "blackframe":
                let amt = Double(kv["amount"] ?? "98") ?? 98.0
                let thr = Double(kv["threshold"] ?? kv["thresh"] ?? "32") ?? 32.0
                result.append(.blackframe(amount: amt, threshold: thr))

            case "freezedetect":
                let noise = Double(kv["noise"] ?? kv["n"] ?? "0.001") ?? 0.001
                result.append(.freezedetect(noise: noise))

            case "blockdetect":
                let p = max(2, Int(kv["period_min"] ?? "8") ?? 8)
                result.append(.blockdetect(period: p))

            case "bitplanenoise":
                let b = max(0, min(7, Int(kv["bit"] ?? "1") ?? 1))
                result.append(.bitplanenoise(bit: b))

            case "siti": result.append(.siti)
            case "vmafmotion": result.append(.vmafmotion)
            case "colordetect": result.append(.colordetect)
            case "greyedge": result.append(.greyedge)
            case "idet": result.append(.idet)
            case "vfrdet": result.append(.vfrdet)
            case "readeia608": result.append(.readeia608)
            case "readvitc": result.append(.readvitc)

            case "field":
                let bot = (kv["type"]?.lowercased() == "bottom" || kv["type"] == "1")
                result.append(.field(isBottom: bot))

            case "interlace":
                let tff = (kv["scan"]?.lowercased() != "bff")
                result.append(.interlace(topFieldFirst: tff))

            case "tinterlace":
                let tff = (kv["mode"]?.lowercased() != "interleave_bottom")
                result.append(.tinterlace(topFieldFirst: tff))

            case "doubleweave": result.append(.doubleweave)

            case "fieldorder":
                let tff = ((kv["order"] ?? positional.first)?.lowercased() != "bff")
                result.append(.fieldorder(topFieldFirst: tff))

            case "phase": result.append(.phase)

            case "w3fdif":
                let bot = (kv["parity"]?.lowercased() == "bff")
                result.append(.w3fdif(parityBottom: bot))

            case "estdif": result.append(.estdif)

            case "kerndeint":
                let thr = max(0, Int(kv["thresh"] ?? positional.first ?? "10") ?? 10)
                result.append(.kerndeint(thresh: thr))

            case "mcdeint": result.append(.mcdeint)

            case "il":
                let deint = (kv["luma_mode"]?.lowercased() != "interleave" && kv["l"]?.lowercased() != "i")
                result.append(.il(deinterleave: deint))

            case "telecine": result.append(.telecine)
            case "detelecine": result.append(.detelecine)
            case "pullup": result.append(.pullup)
            case "repeatfields": result.append(.repeatfields)
            case "dejudder": result.append(.dejudder)

            case "minterpolate":
                let w = Double(kv["blend"] ?? "0.5") ?? 0.5
                result.append(.minterpolate(blendWeight: w))

            case "mestimate": result.append(.mestimate)
            case "find_rect": result.append(.findRect)

            case "cover_rect":
                let x = Int(kv["x"] ?? "0") ?? 0
                let y = Int(kv["y"] ?? "0") ?? 0
                let w = max(1, Int(kv["w"] ?? "8") ?? 8)
                let h = max(1, Int(kv["h"] ?? "8") ?? 8)
                result.append(.coverRect(x: x, y: y, w: w, h: h))

            case "untile":
                let layout = kv["layout"] ?? positional.first ?? "2x2"
                let parts = layout.lowercased().split(separator: "x")
                let cols = parts.count >= 1 ? max(1, Int(parts[0]) ?? 2) : 2
                let rows = parts.count >= 2 ? max(1, Int(parts[1]) ?? 2) : 2
                result.append(.untile(cols: cols, rows: rows))

            case "framerate":
                let rate = (kv["fps"] ?? positional.first).flatMap(CLIParser.parseFrameRate) ?? 30.0
                result.append(.framerate(rate))

            case "framestep":
                let step = max(1, Int(kv["step"] ?? positional.first ?? "1") ?? 1)
                result.append(.framestep(step: step))

            case "loop":
                let count = Int(kv["loop"] ?? "0") ?? 0
                result.append(.loop(count: count))

            case "mpdecimate": result.append(.mpdecimate)
            case "random": result.append(.random)
            case "shuffleframes": result.append(.shuffleframes)
            case "thumbnail": result.append(.thumbnail)
            case "bench": result.append(.bench)
            case "latency": result.append(.latency)
            case "setfield": result.append(.setfield)
            case "setparams": result.append(.setparams)
            case "setrange": result.append(.setrange)
            case "settb": result.append(.settb)
            case "noformat": result.append(.noformat)
            case "perms": result.append(.perms)
            case "metadata": result.append(.metadata)
            case "sidedata": result.append(.sidedata)
            case "addroi": result.append(.addroi)
            case "cue": result.append(.cue)
            case "realtime": result.append(.realtime)
            case "pixdesctest": result.append(.pixdesctest)
            case "buffersink": result.append(.buffersink)

            // v1.7 Remaining Native Filters
            case "sendcmd":
                var script = kv["commands"] ?? kv["c"] ?? positional.first ?? ""
                if let filePath = kv["filename"] ?? kv["f"], !filePath.isEmpty {
                    script = try String(contentsOfFile: filePath, encoding: .utf8)
                }
                let intervals = script.isEmpty ? [] : try V17RemainingFilters.parseSendCmdScript(script)
                result.append(.sendcmd(intervals: intervals))

            case "fieldhint":
                let modeRaw = (kv["mode"] ?? "absolute").lowercased()
                let mode: V17RemainingFilters.FieldHintMode =
                    switch modeRaw {
                    case "1", "relative": .relative
                    case "2", "pattern": .pattern
                    default: .absolute
                    }
                var entries: [V17RemainingFilters.FieldHintEntry] = []
                if let hintPath = kv["hint"] ?? positional.first, !hintPath.isEmpty,
                    let text = try? String(contentsOfFile: hintPath, encoding: .utf8)
                {
                    entries = V17RemainingFilters.parseFieldHintFile(text)
                }
                result.append(.fieldhint(entries: entries, mode: mode))

            case "fsync":
                var table: V17RemainingFilters.FSyncTable?
                if let path = kv["file"] ?? kv["f"] ?? positional.first, !path.isEmpty,
                    let text = try? String(contentsOfFile: path, encoding: .utf8)
                {
                    table = try V17RemainingFilters.parseFSyncFile(text)
                }
                result.append(.fsync(table: table))

            case "qp":
                let exprStr = kv["qp"] ?? positional.first
                let expr = try exprStr.flatMap { $0.isEmpty ? nil : try FilterExpr.parse($0) }
                result.append(.qp(expr: expr))

            case "ccrepack":
                result.append(.ccrepack)

            case "codecview":
                let mvStr = kv["mv"] ?? kv["mv_type"] ?? kv["mvt"]
                let showQP = (kv["qp"]?.lowercased() == "true" || kv["qp"] == "1")
                let showBlock = (kv["block"]?.lowercased() == "true" || kv["block"] == "1")
                let showMV = (mvStr != nil && mvStr != "0") || (!showQP && !showBlock)
                result.append(
                    .codecview(
                        options: V17RemainingFilters.CodecViewOptions(
                            showMV: showMV, showQP: showQP, showBlock: showBlock)))

            case "nnedi":
                let weightsPath = kv["weights"]
                let loadedWeights: V17RemainingFilters.NNEDIWeights? =
                    if let wp = weightsPath, FileManager.default.fileExists(atPath: wp) {
                        try? V17RemainingFilters.NNEDIWeights.load(path: wp)
                    } else {
                        nil
                    }
                let fieldRaw = (kv["field"] ?? "a").lowercased()
                let useBottom = (fieldRaw == "b" || fieldRaw == "bf" || fieldRaw == "1" || fieldRaw == "3")
                let planes = Int(kv["planes"] ?? "7") ?? 7
                let qualRaw = (kv["qual"] ?? "fast").lowercased()
                let qual = (qualRaw == "slow" || qualRaw == "2") ? 2 : 1
                let opts = V17RemainingFilters.NNEDIOptions(
                    weightsPath: weightsPath, useBottomField: useBottom, planes: planes, qual: qual)
                result.append(.nnedi(options: opts, weights: loadedWeights))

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
    private let temporalState = V14CreatorFilters.TemporalStateBox()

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
            case .epx:
                w *= 2
                h *= 2
            case .histogram(let histH):
                w = 256
                h = histH
            case .palettegen:
                w = 16
                h = 16
            case .super2xsai:
                w *= 2
                h *= 2
            case .xbr(let s):
                w *= s
                h *= s
            case .zoompan(_, _, _, let ow, let oh):
                if let ow { w = ow }
                if let oh { h = oh }
            case .tile(let cols, let rows):
                w *= cols
                h *= rows
            case .waveform:
                h = 256
            case .vectorscope:
                w = 256
                h = 256
            case .hqx(let s):
                w *= s
                h *= s
            case .scaleVT(let wExpr, let hExpr):
                let targetW = Int(wExpr.evaluate(in: ctx).rounded())
                let targetH = Int(hExpr.evaluate(in: ctx).rounded())
                (w, h) = resolveScaleDimensions(inW: w, inH: h, targetW: targetW, targetH: targetH)
            case .transposeVT:
                swap(&w, &h)
            case .ciescope(let size):
                w = size
                h = size
            case .datascope(_, _, let ow, let oh):
                w = ow
                h = oh
            case .thistogram(let tw):
                w = tw
                h = 256
            case .showpalette(let ts):
                w = 16 * ts
                h = 16 * ts
            case .drawgraph(let gw, let gh), .graphmonitor(let gw, let gh):
                w = gw
                h = gh
            case .field(let isBottom):
                h = max(1, (h + (isBottom ? 0 : 1)) / 2)
            case .untile(let cols, let rows):
                w = max(1, w / max(1, cols))
                h = max(1, h / max(1, rows))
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
        for (stageIndex, filter) in filters.enumerated() {
            current = applySingle(
                filter, to: current, timeSeconds: timeSeconds, frameIndex: frameIndex, stageIndex: stageIndex)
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

        let extLower = formatExtension.lowercased()
        if ["ppm", "pgm", "pam"].contains(extLower) {
            return try NetpbmImage.encode(rgba: rgba, format: extLower)
        }
        switch extLower {
        case "qoi", "qoi_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return V08Formats.encodeQOI(
                V08Formats.QOIImage(width: bgraBuffer.width, height: bgraBuffer.height, channels: 4, pixels: pixels))
        case "tga", "targa":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return V08Formats.encodeTGA(width: bgraBuffer.width, height: bgraBuffer.height, rgba: pixels)
        case "ff", "farbfeld":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            let rgba16 = pixels.map { UInt16($0) * 257 }
            return V09Formats.encodeFarbfeld(
                V09Formats.FarbfeldImage(width: bgraBuffer.width, height: bgraBuffer.height, rgba16: rgba16))
        case "pbm", "pbm_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            let bits = (0..<(bgraBuffer.width * bgraBuffer.height)).map { i -> Bool in
                let off = i * 4
                let luma =
                    0.299 * Double(pixels[off]) + 0.587 * Double(pixels[off + 1]) + 0.114 * Double(pixels[off + 2])
                return luma < 128.0
            }
            return V09Formats.encodePBM(width: bgraBuffer.width, height: bgraBuffer.height, bits: bits)
        case "pfm", "pfm_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            var rgbF = [Float]()
            rgbF.reserveCapacity(bgraBuffer.width * bgraBuffer.height * 3)
            for i in 0..<(bgraBuffer.width * bgraBuffer.height) {
                rgbF.append(Float(pixels[i * 4 + 0]) / 255.0)
                rgbF.append(Float(pixels[i * 4 + 1]) / 255.0)
                rgbF.append(Float(pixels[i * 4 + 2]) / 255.0)
            }
            return V10Formats.encodePFM(
                V10Formats.PFMImage(width: bgraBuffer.width, height: bgraBuffer.height, isColor: true, pixels: rgbF))
        case "hdr", "hdr_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            var rgbF = [Float]()
            rgbF.reserveCapacity(bgraBuffer.width * bgraBuffer.height * 3)
            for i in 0..<(bgraBuffer.width * bgraBuffer.height) {
                rgbF.append(Float(pixels[i * 4 + 0]) / 255.0)
                rgbF.append(Float(pixels[i * 4 + 1]) / 255.0)
                rgbF.append(Float(pixels[i * 4 + 2]) / 255.0)
            }
            return UniversalCodecs.encodeRadianceHDR(
                width: bgraBuffer.width, height: bgraBuffer.height, rgbFloat: rgbF)
        case "phm", "phm_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            var rgbF = [Float]()
            rgbF.reserveCapacity(bgraBuffer.width * bgraBuffer.height * 3)
            for i in 0..<(bgraBuffer.width * bgraBuffer.height) {
                rgbF.append(Float(pixels[i * 4 + 0]) / 255.0)
                rgbF.append(Float(pixels[i * 4 + 1]) / 255.0)
                rgbF.append(Float(pixels[i * 4 + 2]) / 255.0)
            }
            return UniversalCodecs.encodePHM(
                width: bgraBuffer.width, height: bgraBuffer.height, rgbFloat: rgbF)
        case "xbm", "xbm_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            let bits = (0..<(bgraBuffer.width * bgraBuffer.height)).map { i -> Bool in
                let off = i * 4
                let luma =
                    0.299 * Double(pixels[off]) + 0.587 * Double(pixels[off + 1]) + 0.114 * Double(pixels[off + 2])
                return luma < 128.0
            }
            return Data(
                V12CodecsAndFormats.encodeXBM(width: bgraBuffer.width, height: bgraBuffer.height, bits: bits).utf8)
        case "wbmp", "wbmp_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            let bits = (0..<(bgraBuffer.width * bgraBuffer.height)).map { i -> Bool in
                let off = i * 4
                let luma =
                    0.299 * Double(pixels[off]) + 0.587 * Double(pixels[off + 1]) + 0.114 * Double(pixels[off + 2])
                return luma >= 128.0
            }
            return V12CodecsAndFormats.encodeWBMP(width: bgraBuffer.width, height: bgraBuffer.height, bits: bits)
        case "alias_pix", "pix":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            var rgb24 = [UInt8]()
            rgb24.reserveCapacity(bgraBuffer.width * bgraBuffer.height * 3)
            for i in 0..<(bgraBuffer.width * bgraBuffer.height) {
                rgb24.append(pixels[i * 4 + 0])
                rgb24.append(pixels[i * 4 + 1])
                rgb24.append(pixels[i * 4 + 2])
            }
            return V12CodecsAndFormats.encodeAliasPIX(width: bgraBuffer.width, height: bgraBuffer.height, rgb24: rgb24)
        case "sgi", "sgi_pipe", "rgb":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return ImageDecoders.encodeSGI(
                width: bgraBuffer.width, height: bgraBuffer.height, rgba: pixels)
        case "pcx", "pcx_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return ImageDecoders.encodePCX(width: bgraBuffer.width, height: bgraBuffer.height, rgba: pixels)
        case "ras", "sun", "sunrast", "sunrast_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return V17AppleFrameworkCodecs.encodeSunRaster(
                rgba: pixels, width: bgraBuffer.width, height: bgraBuffer.height)
        case "xwd", "xwd_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return V17AppleFrameworkCodecs.encodeXWD(
                rgba: pixels, width: bgraBuffer.width, height: bgraBuffer.height)
        case "dpx", "dpx_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return V17AppleFrameworkCodecs.encodeDPX(
                rgba: pixels, width: bgraBuffer.width, height: bgraBuffer.height)
        case "pgmyuv", "pgmyuv_pipe":
            let pixels = Self.extractPackedRGBA(from: bgraBuffer)
            return try V17AppleFrameworkCodecs.encodePGMYUV(
                rgba: pixels, width: bgraBuffer.width, height: bgraBuffer.height)
        case "apng":
            return try V17AppleFrameworkCodecs.encodeAPNG(framesBGRA: [bgraBuffer], fps: 25.0)
        case "webp":
            let bgra = V14CreatorFilters.extractPackedBGRA(bgraBuffer)
            return try V18FormatsAndContainers.encodeWebPLossless(
                bgra: bgra, width: bgraBuffer.width, height: bgraBuffer.height)
        case "fits", "fit":
            let bgra = V14CreatorFilters.extractPackedBGRA(bgraBuffer)
            return V18FormatsAndContainers.encodeFITS(
                bgra: bgra, width: bgraBuffer.width, height: bgraBuffer.height)
        case "vbn":
            let bgra = V14CreatorFilters.extractPackedBGRA(bgraBuffer)
            return V18Codecs.encodeVBN(bgra: bgra, width: bgraBuffer.width, height: bgraBuffer.height)
        case "ktx":
            let bgra = V14CreatorFilters.extractPackedBGRA(bgraBuffer)
            return V18FormatsAndContainers.encodeKTX(
                bgra: bgra, width: bgraBuffer.width, height: bgraBuffer.height)
        case "xface":
            let bgra = V14CreatorFilters.extractPackedBGRA(bgraBuffer)
            return V18Codecs.encodeXFace(bgra: bgra, width: bgraBuffer.width, height: bgraBuffer.height)
        case "jls", "jpegls":
            let bgra = V14CreatorFilters.extractPackedBGRA(bgraBuffer)
            return V19VideoCodecs.encodeJPEGLS(bgra: bgra, width: bgraBuffer.width, height: bgraBuffer.height)
        case "a64":
            let bgra = V14CreatorFilters.extractPackedBGRA(bgraBuffer)
            return V19VideoCodecs.encodeA64Multi(bgra: bgra, width: bgraBuffer.width, height: bgraBuffer.height)
        case "avif":
            return try V17AppleFrameworkCodecs.encodeWithImageIO(
                bgra: bgraBuffer, typeIdentifier: "public.avif")
        case "jp2", "j2k", "jpeg2000", "j2k_pipe", "exr", "exr_pipe", "dds", "dds_pipe", "astc", "ico":
            if let uti = V17AppleFrameworkCodecs.utiForImageExtension(extLower) {
                return try V17AppleFrameworkCodecs.encodeWithImageIO(bgra: bgraBuffer, typeIdentifier: uti)
            }
        default:
            break
        }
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
        frameIndex: Int,
        stageIndex: Int = 0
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

        case .signalstats:
            let rgba = Self.extractPackedRGBA(from: input)
            var sumY = 0.0
            var minY = 255
            var maxY = 0
            let pxCount = max(1, inW * inH)
            for i in stride(from: 0, to: rgba.count, by: 4) {
                let yVal = Int(
                    (0.299 * Double(rgba[i]) + 0.587 * Double(rgba[i + 1]) + 0.114 * Double(rgba[i + 2])).rounded())
                sumY += Double(yVal)
                if yVal < minY { minY = yVal }
                if yVal > maxY { maxY = yVal }
            }
            DiagnosticContext.current.emit(
                .info,
                String(
                    format: "[signalstats] n:%d YMIN:%d YMAX:%d YAVG:%.2f", frameIndex, minY, maxY,
                    sumY / Double(pxCount)))
            return input

        case .cropdetect:
            let rgba = Self.extractPackedRGBA(from: input)
            let bb = V13VideoFilters.computeBoundingBox(rgba: rgba, width: inW, height: inH, minVal: 24)
            DiagnosticContext.current.emit(
                .info, "[cropdetect] x1:\(bb.x) y1:\(bb.y) w:\(bb.w) h:\(bb.h) crop=\(bb.w):\(bb.h):\(bb.x):\(bb.y)")
            return input

        case .blackdetect(let thr):
            let rgba = Self.extractPackedRGBA(from: input)
            var dark = 0
            let pxCount = max(1, inW * inH)
            let cutoff = Int((thr * 255.0).rounded())
            for i in stride(from: 0, to: rgba.count, by: 4) {
                let yVal = Int(
                    (0.299 * Double(rgba[i]) + 0.587 * Double(rgba[i + 1]) + 0.114 * Double(rgba[i + 2])).rounded())
                if yVal <= cutoff { dark += 1 }
            }
            if Double(dark) / Double(pxCount) >= 0.98 {
                DiagnosticContext.current.emit(
                    .info, String(format: "[blackdetect] black_frame n:%d pts_time:%.6f", frameIndex, timeSeconds))
            }
            return input

        case .blurdetect:
            let rgba = Self.extractPackedRGBA(from: input)
            var edgeSum = 0.0
            let pxCount = max(1, inW * inH)
            for y in 0..<inH {
                for x in 0..<(inW - 1) {
                    let i0 = (y * inW + x) * 4
                    let i1 = i0 + 4
                    edgeSum += abs(Double(rgba[i1]) - Double(rgba[i0]))
                }
            }
            DiagnosticContext.current.emit(
                .info, String(format: "[blurdetect] n:%d sharpness:%.3f", frameIndex, edgeSum / Double(pxCount)))
            return input

        case .showinfo:
            DiagnosticContext.current.emit(
                .info,
                String(format: "[showinfo] n:%d pts_time:%.6f s:%dx%d fmt:bgra", frameIndex, timeSeconds, inW, inH))
            return input

        case .copy, .setdar, .setsar, .weave, .separatefields:
            return input

        case .lut3d(let cube):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    guard let sBase = srcBuf.data, let dBase = dstBuf.data else { return }
                    for y in 0..<inH {
                        let sRow = sBase.advanced(by: y * srcBuf.rowBytes)
                        let dRow = dBase.advanced(by: y * dstBuf.rowBytes)
                        for x in 0..<inW {
                            let off = x * 4
                            let b = Float(sRow.load(fromByteOffset: off + 0, as: UInt8.self)) / 255.0
                            let g = Float(sRow.load(fromByteOffset: off + 1, as: UInt8.self)) / 255.0
                            let r = Float(sRow.load(fromByteOffset: off + 2, as: UInt8.self)) / 255.0
                            let a = sRow.load(fromByteOffset: off + 3, as: UInt8.self)
                            let (nr, ng, nb) = V12Filters.lookupCubeLUT(cube, r: r, g: g, b: b)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int((nb * 255.0).rounded())))), toByteOffset: off + 0,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int((ng * 255.0).rounded())))), toByteOffset: off + 1,
                                as: UInt8.self)
                            dRow.storeBytes(
                                of: UInt8(max(0, min(255, Int((nr * 255.0).rounded())))), toByteOffset: off + 2,
                                as: UInt8.self)
                            dRow.storeBytes(of: a, toByteOffset: off + 3, as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case .bbox(let minVal):
            let rgba = Self.extractPackedRGBA(from: input)
            let bb = V13VideoFilters.computeBoundingBox(rgba: rgba, width: inW, height: inH, minVal: minVal)
            DiagnosticContext.current.emit(
                .info, "[bbox] n:\(frameIndex) x:\(bb.x) y:\(bb.y) w:\(bb.w) h:\(bb.h)")
            return input

        case .entropy:
            let rgba = Self.extractPackedRGBA(from: input)
            var luma = [UInt8](repeating: 0, count: inW * inH)
            for i in 0..<(inW * inH) {
                let off = i * 4
                luma[i] = UInt8(
                    max(
                        0,
                        min(
                            255,
                            Int(
                                (0.299 * Double(rgba[off]) + 0.587 * Double(rgba[off + 1]) + 0.114
                                    * Double(rgba[off + 2])).rounded()))))
            }
            let h = V13VideoFilters.computeShannonEntropy(luma)
            DiagnosticContext.current.emit(.info, String(format: "[entropy] n:%d entropy:%.6f", frameIndex, h))
            return input

        case .histogram(let histH):
            let rgba = Self.extractPackedRGBA(from: input)
            let histRGBA = V13VideoFilters.renderHistogramRGBA(sourceRGBA: rgba, height: histH)
            return Self.makeBGRAFromPackedRGBA(histRGBA, width: 256, height: histH)

        case .palettegen:
            let palette = V13VideoFilters.generatePalette256()
            var rgba = [UInt8](repeating: 255, count: 16 * 16 * 4)
            for idx in 0..<min(256, palette.count) {
                rgba[idx * 4 + 0] = palette[idx].0
                rgba[idx * 4 + 1] = palette[idx].1
                rgba[idx * 4 + 2] = palette[idx].2
                rgba[idx * 4 + 3] = 255
            }
            return Self.makeBGRAFromPackedRGBA(rgba, width: 16, height: 16)

        case .paletteuse:
            let rgba = Self.extractPackedRGBA(from: input)
            let palette = V13VideoFilters.generatePalette256()
            let mapped = V13VideoFilters.applyPalette(rgba: rgba, palette: palette)
            return Self.makeBGRAFromPackedRGBA(mapped, width: inW, height: inH)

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

        case .colorhold(let rgba, let similarity, let blend):
            return V14CreatorFilters.applyColorHold(input, colorRGBA: rgba, similarity: similarity, blend: blend)

        case .swaprect(let sw, let sh, let x1, let y1, let x2, let y2):
            return V14CreatorFilters.applySwapRect(input, rectW: sw, rectH: sh, x1: x1, y1: y1, x2: x2, y2: y2)

        case .super2xsai:
            return V14CreatorFilters.applySuper2xSaI(input)

        case .xbr(let s):
            return V14CreatorFilters.applyXBR(input, scale: s)

        case .zoompan(let zExpr, let xExpr, let yExpr, let ow, let oh):
            let ctx = FilterExpr.Context.videoFilter(
                inWidth: inW, inHeight: inH, timeSeconds: timeSeconds, frameIndex: frameIndex)
            let z = max(1.0, zExpr.evaluate(in: ctx))
            let px = xExpr.evaluate(in: ctx)
            let py = yExpr.evaluate(in: ctx)
            return V14CreatorFilters.applyZoomPan(
                input, zoom: z, panX: px, panY: py, outWidth: ow ?? inW, outHeight: oh ?? inH)

        case .trim, .tpad, .reverse, .nullsink:
            return input

        case .tile(let cols, let rows):
            return V14CreatorFilters.applyTile(
                input, cols: cols, rows: rows, stageIndex: stageIndex, state: temporalState)

        case .tblend(let mode):
            return V14CreatorFilters.applyTBlend(
                input, mode: mode, stageIndex: stageIndex, state: temporalState)

        case .tmix(let frames):
            return V14CreatorFilters.applyTMix(
                input, frames: frames, stageIndex: stageIndex, state: temporalState)

        case .tmedian(let radius):
            return V14CreatorFilters.applyTMedian(
                input, radius: radius, stageIndex: stageIndex, state: temporalState)

        case .amplify(let radius, let factor, let threshold):
            return V14CreatorFilters.applyAmplify(
                input, radius: radius, factor: factor, threshold: threshold,
                stageIndex: stageIndex, state: temporalState)

        case .atadenoise(let size, let threshold):
            return V14CreatorFilters.applyATADenoise(
                input, size: size, threshold: threshold, stageIndex: stageIndex, state: temporalState)

        case .deflicker(let size):
            return V14CreatorFilters.applyDeflicker(
                input, size: size, stageIndex: stageIndex, state: temporalState)

        case .deblock(let bs, let alpha, let beta):
            return V14CreatorFilters.applyDeblock(input, blockSize: bs, alpha: alpha, beta: beta)

        case .chromanr(let thr, let rad):
            return V14CreatorFilters.applyChromaNR(input, threshold: thr, radius: rad)

        case .yaepblur(let rad, let sig):
            return V14CreatorFilters.applyYAEPBlur(input, radius: rad, sigma: sig)

        case .waveform:
            return V14CreatorFilters.applyWaveformMonitor(input)

        case .vectorscope:
            return V14CreatorFilters.applyVectorscope(input)

        case .perspective(let x0E, let y0E, let x1E, let y1E, let x2E, let y2E, let x3E, let y3E):
            let ctx = FilterExpr.Context(variables: [
                "W": Double(inW - 1), "H": Double(inH - 1),
                "w": Double(inW - 1), "h": Double(inH - 1),
                "in_w": Double(inW - 1), "in_h": Double(inH - 1),
            ])
            return V14CreatorFilters.applyPerspective(
                input,
                x0: x0E.evaluate(in: ctx), y0: y0E.evaluate(in: ctx),
                x1: x1E.evaluate(in: ctx), y1: y1E.evaluate(in: ctx),
                x2: x2E.evaluate(in: ctx), y2: y2E.evaluate(in: ctx),
                x3: x3E.evaluate(in: ctx), y3: y3E.evaluate(in: ctx)
            )

        case .v360(let outProj, let yaw, let pitch, let roll, let fov):
            return V14CreatorFilters.applyV360(
                input, outputProj: outProj, yawDeg: yaw, pitchDeg: pitch, rollDeg: roll, fovDeg: fov)

        // v1.6 Creator & Broadcast Video Filters
        case .lut1d(let lut):
            return V16CreatorVideoFilters.applyLUT1D(input, lut: lut)

        case .selectivecolor(let cfg):
            return V16CreatorVideoFilters.applySelectiveColor(input, config: cfg)

        case .huesaturation(let hue, let sat, let intensity, let strength):
            return V16CreatorVideoFilters.applyHueSaturation(
                input, hueDegrees: hue, saturation: sat, intensity: intensity, strength: strength)

        case .hsvkey(let hue, let sat, let val, let sim, let blend):
            return V16CreatorVideoFilters.applyHSVKey(
                input, targetHue: hue, targetSat: sat, targetVal: val, similarity: sim, blend: blend, isHold: false)

        case .hsvhold(let hue, let sat, let val, let sim, let blend):
            return V16CreatorVideoFilters.applyHSVKey(
                input, targetHue: hue, targetSat: sat, targetVal: val, similarity: sim, blend: blend, isHold: true)

        case .colormatrix(let src, let dst):
            return V16CreatorVideoFilters.applyColorMatrix(input, src: src, dst: dst)

        case .colorspace(let target, let limited):
            return V16CreatorVideoFilters.applyColorspace(input, targetSpace: target, isLimitedRange: limited)

        case .shear(let shx, let shy, let rgba):
            return V16CreatorVideoFilters.applyShear(input, shx: shx, shy: shy, fillRGBA: rgba)

        case .tiltandshift(let start, let end, let blur):
            return V16CreatorVideoFilters.applyTiltAndShift(input, start: start, end: end, blurRadius: blur)

        case .gradfun(let str, let rad):
            return V16CreatorVideoFilters.applyGradfun(input, strength: str, radius: rad)

        case .nlmeans(let str, let p, let r):
            return V16CreatorVideoFilters.applyNLMeans(input, strength: str, patchSize: p, researchSize: r)

        case .dctdnoiz(let sig):
            return V16CreatorVideoFilters.applyDCTDenoise(input, sigma: sig, step: 4, softThreshold: false)

        case .fftfilt(let dc, let wExpr):
            return V16CreatorVideoFilters.applyFFTFilt(input, dcOffset: dc, weightExpr: wExpr)

        case .fftdnoiz(let sig, let amt):
            return V16CreatorVideoFilters.applyFFTDnoiz(input, sigma: sig, amount: amt)

        case .owdenoise(let depth, let str):
            return V16CreatorVideoFilters.applyWaveletDenoise(input, threshold: str, levels: depth, soft: true)

        case .vaguedenoiser(let thr, let levels, let soft):
            return V16CreatorVideoFilters.applyWaveletDenoise(input, threshold: thr, levels: levels, soft: soft)

        case .removegrain(let mode):
            return V16CreatorVideoFilters.applyRemoveGrain(input, mode: mode)

        case .smartblur(let r, let str, let thr), .sab(let r, let str, let thr):
            return V16CreatorVideoFilters.applyEdgeAwareBlur(input, radius: r, strength: str, threshold: thr)

        case .spp(let sig, let soft):
            return V16CreatorVideoFilters.applyDCTDenoise(input, sigma: sig, step: 4, softThreshold: soft)

        case .fspp(let sig), .pp7(let sig), .uspp(let sig):
            return V16CreatorVideoFilters.applyDCTDenoise(input, sigma: sig, step: 4, softThreshold: true)

        case .hqx(let scale):
            return V16CreatorVideoFilters.applyHQX(input, scale: scale)

        case .floodfill(let x, let y, let srcCol, let dstCol):
            return V16CreatorVideoFilters.applyFloodFill(
                input, seedX: x, seedY: y, sourceRGBA: srcCol, destRGBA: dstCol)

        case .maskfun(let lo, let hi, let fill):
            return V16CreatorVideoFilters.applyMaskFun(input, low: lo, high: hi, fill: fill)

        case .shufflepixels(let mode, let inv, let bw, let bh, let seed):
            return V16CreatorVideoFilters.applyShufflePixels(
                input, mode: mode, inverse: inv, blockW: bw, blockH: bh, seed: seed)

        case .elbg(let k, let steps):
            return V16CreatorVideoFilters.applyELBG(input, codebookLength: k, steps: steps)

        case .latticepal:
            return V16CreatorVideoFilters.applyLatticePal(input)

        case .removelogo(let path):
            return V16CreatorVideoFilters.applyRemoveLogo(input, maskPath: path)

        case .dedot:
            return V16CreatorVideoFilters.applyDedot(input, state: temporalState, stageIndex: stageIndex)

        case .backgroundkey(let thr, let sim, let blend):
            return V16CreatorVideoFilters.applyBackgroundKey(
                input, threshold: thr, similarity: sim, blend: blend, state: temporalState, stageIndex: stageIndex)

        case .lagfun(let dec):
            return V16CreatorVideoFilters.applyLagfun(input, decay: dec, state: temporalState, stageIndex: stageIndex)

        case .tlut2(let expr):
            return V16CreatorVideoFilters.applyTLut2(input, expr: expr, state: temporalState, stageIndex: stageIndex)

        case .tmidequalizer:
            return V16CreatorVideoFilters.applyTMidEqualizer(input, state: temporalState, stageIndex: stageIndex)

        case .photosensitivity(let thr):
            return V16CreatorVideoFilters.applyPhotosensitivity(
                input, threshold: thr, state: temporalState, stageIndex: stageIndex)

        case .deshake(let rx, let ry):
            return V16CreatorVideoFilters.applyDeshake(
                input, rx: rx, ry: ry, state: temporalState, stageIndex: stageIndex)

        case .scaleVT(let wExpr, let hExpr):
            let ctx = FilterExpr.Context.videoFilter(inWidth: inW, inHeight: inH)
            let targetW = Int(wExpr.evaluate(in: ctx).rounded())
            let targetH = Int(hExpr.evaluate(in: ctx).rounded())
            let (outW, outH) = resolveScaleDimensions(inW: inW, inH: inH, targetW: targetW, targetH: targetH)
            return scaleStraightBGRA(input, toWidth: outW, height: outH)

        case .transposeVT(let mode):
            return applySingle(
                .transpose(mode: mode), to: input, timeSeconds: timeSeconds, frameIndex: frameIndex,
                stageIndex: stageIndex)

        case .yadifVT:
            return V16BroadcastVideoFilters.applyESTDIF(input)

        case .premultiplyDynamic(let unpre):
            return V16CreatorVideoFilters.applyPremultiplyDynamic(input, unpremultiply: unpre)

        case .hwupload, .hwdownload, .hwmap:
            return V16CreatorVideoFilters.applyHardwareSurfaceRoundTrip(input)

        case .ciescope(let size):
            return V16BroadcastVideoFilters.renderCIEScope(input, size: size)

        case .oscilloscope(let cx, let cy, let s):
            return V16BroadcastVideoFilters.applyOscilloscope(input, cx: cx, cy: cy, size: s)

        case .datascope(let x, let y, let ow, let oh):
            return V16BroadcastVideoFilters.renderDataScope(input, xOff: x, yOff: y, outW: ow, outH: oh)

        case .pixscope(let rx, let ry, let rw, let rh):
            return V16BroadcastVideoFilters.applyPixScope(input, rx: rx, ry: ry, rw: rw, rh: rh)

        case .thistogram(let tw):
            return V16BroadcastVideoFilters.renderTemporalHistogram(
                input, width: tw, state: temporalState, stageIndex: stageIndex)

        case .showpalette(let ts):
            return V16BroadcastVideoFilters.renderShowPalette(input, tileSize: ts)

        case .drawgraph(let gw, let gh), .graphmonitor(let gw, let gh):
            return V16BroadcastVideoFilters.renderMetricGraph(
                input, width: gw, height: gh, state: temporalState, stageIndex: stageIndex)

        case .scdet(let thr):
            _ = V16BroadcastVideoFilters.analyzeSceneChange(
                input, threshold: thr, frameIndex: frameIndex, state: temporalState, stageIndex: stageIndex)
            return input

        case .blackframe(let amt, let thr):
            _ = V16BroadcastVideoFilters.analyzeBlackFrame(
                input, amountPercent: amt, threshold: thr, frameIndex: frameIndex)
            return input

        case .freezedetect(let noise):
            _ = V16BroadcastVideoFilters.analyzeFreezeDetect(
                input, noiseThreshold: noise, frameIndex: frameIndex, state: temporalState, stageIndex: stageIndex)
            return input

        case .blockdetect(let p):
            _ = V16BroadcastVideoFilters.analyzeBlockDetect(input, period: p, frameIndex: frameIndex)
            return input

        case .bitplanenoise(let bit):
            _ = V16BroadcastVideoFilters.analyzeBitPlaneNoise(input, bit: bit, frameIndex: frameIndex)
            return input

        case .siti:
            _ = V16BroadcastVideoFilters.analyzeSITI(
                input, frameIndex: frameIndex, state: temporalState, stageIndex: stageIndex)
            return input

        case .vmafmotion:
            _ = V16BroadcastVideoFilters.analyzeVMAFMotion(
                input, frameIndex: frameIndex, state: temporalState, stageIndex: stageIndex)
            return input

        case .colordetect:
            _ = V16BroadcastVideoFilters.analyzeColorDetect(input, frameIndex: frameIndex)
            return input

        case .greyedge:
            _ = V16BroadcastVideoFilters.analyzeGreyEdge(input, frameIndex: frameIndex)
            return input

        case .idet:
            _ = V16BroadcastVideoFilters.analyzeIdet(input, frameIndex: frameIndex)
            return input

        case .vfrdet:
            DiagnosticContext.current.emit(.info, String(format: "[vfrdet] frame:%d pts:%.6f", frameIndex, timeSeconds))
            return input

        case .readeia608:
            V16BroadcastVideoFilters.analyzeReadEIA608(input, frameIndex: frameIndex)
            return input

        case .readvitc:
            V16BroadcastVideoFilters.analyzeReadVITC(input, frameIndex: frameIndex)
            return input

        case .field(let isBottom):
            return V16BroadcastVideoFilters.applyField(input, isBottom: isBottom)

        case .interlace(let tff), .tinterlace(let tff):
            return V16BroadcastVideoFilters.applyInterlace(
                input, topFieldFirst: tff, state: temporalState, stageIndex: stageIndex)

        case .doubleweave, .phase, .telecine, .repeatfields:
            return V16BroadcastVideoFilters.applyInterlace(
                input, topFieldFirst: true, state: temporalState, stageIndex: stageIndex)

        case .fieldorder(let tff):
            return V16BroadcastVideoFilters.applyFieldOrder(input, topFieldFirst: tff)

        case .w3fdif(let bot):
            return V16BroadcastVideoFilters.applyW3FDIF(input, parityBottom: bot)

        case .estdif, .detelecine, .pullup:
            return V16BroadcastVideoFilters.applyESTDIF(input)

        case .kerndeint(let thr):
            return V16BroadcastVideoFilters.applyKerndeint(input, thresh: thr)

        case .mcdeint:
            let deint = V16BroadcastVideoFilters.applyESTDIF(input)
            return V16BroadcastVideoFilters.applyMotionInterpolate(
                deint, blendWeight: 0.75, state: temporalState, stageIndex: stageIndex)

        case .il(let deint):
            return V16BroadcastVideoFilters.applyIL(input, deinterleave: deint)

        case .minterpolate(let bw):
            return V16BroadcastVideoFilters.applyMotionInterpolate(
                input, blendWeight: bw, state: temporalState, stageIndex: stageIndex)

        case .mestimate:
            _ = V16BroadcastVideoFilters.analyzeMotionEstimate(
                input, frameIndex: frameIndex, state: temporalState, stageIndex: stageIndex)
            return input

        case .coverRect(let x, let y, let cw, let ch):
            return V16BroadcastVideoFilters.applyCoverRect(input, x: x, y: y, w: cw, h: ch)

        case .untile(let cols, let rows):
            return V16BroadcastVideoFilters.applyUntile(input, cols: cols, rows: rows, frameIndex: frameIndex)

        case .bench, .latency:
            DiagnosticContext.current.emit(
                .info, String(format: "[bench] frame:%d pts:%.6f size:%dx%d", frameIndex, timeSeconds, inW, inH))
            return input

        case .findRect, .dejudder, .framerate, .framestep, .loop, .mpdecimate, .random, .shuffleframes, .thumbnail,
            .setfield, .setparams, .setrange, .settb, .noformat, .perms, .metadata, .sidedata, .addroi, .cue,
            .realtime, .pixdesctest, .buffersink:
            return input

        // v1.7 Remaining Native Filters
        case .sendcmd(let intervals):
            let scheduler = V17RemainingFilters.SendCmdScheduler(intervals: intervals)
            for cmd in scheduler.evaluate(at: timeSeconds) {
                DiagnosticContext.current.emit(
                    .info,
                    "[sendcmd] t:\(String(format: "%.3f", timeSeconds)) \(cmd.target) \(cmd.command) \(cmd.argument)")
            }
            return input

        case .fieldhint(let entries, let mode):
            return V17RemainingFilters.applyFieldHint(
                input, entries: entries, mode: mode, frameIndex: frameIndex,
                state: temporalState, stageIndex: stageIndex)

        case .fsync(let table):
            return V17RemainingFilters.applyFSync(
                input, table: table, frameIndex: frameIndex, timeSeconds: timeSeconds)

        case .qp(let expr):
            return V17RemainingFilters.applyQP(input, expr: expr, frameIndex: frameIndex)

        case .ccrepack:
            return input

        case .codecview(let options):
            return V17RemainingFilters.applyCodecView(
                input, options: options, state: temporalState, stageIndex: stageIndex)

        case .nnedi(let options, let weights):
            return V17RemainingFilters.applyNNEDI(input, options: options, loadedWeights: weights)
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

    public static func extractPackedRGBA(from input: vImage.PixelBuffer<vImage.Interleaved8x4>) -> [UInt8] {
        let w = input.width
        let h = input.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        input.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            for y in 0..<h {
                let row = base.advanced(by: y * buf.rowBytes)
                for x in 0..<w {
                    let s = x * 4
                    let d = (y * w + x) * 4
                    rgba[d + 0] = row.load(fromByteOffset: s + 2, as: UInt8.self)
                    rgba[d + 1] = row.load(fromByteOffset: s + 1, as: UInt8.self)
                    rgba[d + 2] = row.load(fromByteOffset: s + 0, as: UInt8.self)
                    rgba[d + 3] = row.load(fromByteOffset: s + 3, as: UInt8.self)
                }
            }
        }
        return rgba
    }

    public static func makeBGRAFromPackedRGBA(_ rgba: [UInt8], width: Int, height: Int)
        -> vImage.PixelBuffer<vImage.Interleaved8x4>
    {
        let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: width, height: height)
        dest.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            for y in 0..<height {
                let row = base.advanced(by: y * buf.rowBytes)
                for x in 0..<width {
                    let s = (y * width + x) * 4
                    let d = x * 4
                    guard s + 3 < rgba.count else { break }
                    row.storeBytes(of: rgba[s + 2], toByteOffset: d + 0, as: UInt8.self)
                    row.storeBytes(of: rgba[s + 1], toByteOffset: d + 1, as: UInt8.self)
                    row.storeBytes(of: rgba[s + 0], toByteOffset: d + 2, as: UInt8.self)
                    row.storeBytes(of: rgba[s + 3], toByteOffset: d + 3, as: UInt8.self)
                }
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
