import Accelerate
import CoreMedia
import CoreVideo
import Foundation

public enum LavfiSourceKind: Sendable {
    case testsrc(dimensions: VideoDimensions, fps: Double, duration: Double)
    case testsrc2(dimensions: VideoDimensions, fps: Double, duration: Double)
    case smptebars(dimensions: VideoDimensions, fps: Double, duration: Double)
    case rgbtestsrc(dimensions: VideoDimensions, fps: Double, duration: Double)
    case color(
        rgba: (UInt8, UInt8, UInt8, UInt8), dimensions: VideoDimensions, fps: Double, duration: Double)
    case pattern(name: String, dimensions: VideoDimensions, fps: Double, duration: Double)
    case coreimagesrc(filterName: String, dimensions: VideoDimensions, fps: Double, duration: Double)
    case sine(frequency: Double, sampleRate: Int, channels: Int, duration: Double)
    case anullsrc(sampleRate: Int, channels: Int, duration: Double)
    case anoisesrc(amplitude: Float, sampleRate: Int, channels: Int, duration: Double)
    case aevalsrc(expr: FilterExpr, sampleRate: Int, channels: Int, duration: Double)
    case sinc(sampleRate: Int, channels: Int, duration: Double)
    case hilbert(sampleRate: Int, channels: Int, duration: Double)
    case afdelaysrc(delaySamples: Double, taps: Int, sampleRate: Int, channels: Int, duration: Double)
    case afirsrc(cutoffNorm: Double, taps: Int, sampleRate: Int, channels: Int, duration: Double)
    case afireqsrc(taps: Int, sampleRate: Int, channels: Int, duration: Double)

    public var isVideo: Bool {
        switch self {
        case .testsrc, .testsrc2, .smptebars, .rgbtestsrc, .color, .pattern, .coreimagesrc: true
        case .sine, .anullsrc, .anoisesrc, .aevalsrc, .sinc, .hilbert, .afdelaysrc, .afirsrc, .afireqsrc: false
        }
    }

    public static func parse(_ spec: String) throws -> LavfiSourceKind {
        let (name, argsString) = FilterGraphTokenizer.splitFilterSpec(spec)
        let params = FilterGraphTokenizer.parseKeyValues(argsString)

        let defaultDims = try VideoDimensions(width: 320, height: 240)
        let isAudioSource = [
            "sine", "anullsrc", "anoisesrc", "aevalsrc", "sinc", "hilbert", "afdelaysrc", "afirsrc",
            "afireqsrc", "abuffer", "amovie",
        ].contains(name)
        let dims =
            if !isAudioSource, let sizeStr = params["size"] ?? params["s"] {
                try VideoDimensions(parsing: sizeStr)
            } else {
                defaultDims
            }
        let fps = (params["rate"] ?? params["r"]).flatMap(CLIParser.parseFrameRate) ?? 25.0
        let duration = (params["duration"] ?? params["d"]).flatMap(CLIParser.parseTimestamp) ?? 5.0

        switch name {
        case "testsrc":
            return .testsrc(dimensions: dims, fps: fps, duration: duration)
        case "testsrc2":
            return .testsrc2(dimensions: dims, fps: fps, duration: duration)
        case "smptebars":
            return .smptebars(dimensions: dims, fps: fps, duration: duration)
        case "rgbtestsrc":
            return .rgbtestsrc(dimensions: dims, fps: fps, duration: duration)
        case "color":
            let colorStr = params["color"] ?? params["c"] ?? "black"
            let rgba = parseColorRGBA(colorStr)
            return .color(rgba: rgba, dimensions: dims, fps: fps, duration: duration)
        case "sine":
            let freq = (params["frequency"] ?? params["f"]).flatMap(Double.init) ?? 440.0
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            let ch = (params["channels"] ?? params["c"]).flatMap(Int.init) ?? 1
            return .sine(frequency: freq, sampleRate: sr, channels: ch, duration: duration)
        case "anullsrc":
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            let ch = parseChannelLayout(params["channel_layout"] ?? params["cl"] ?? "2")
            return .anullsrc(sampleRate: sr, channels: ch, duration: duration)
        case "anoisesrc":
            let amp = (params["amplitude"] ?? params["a"]).flatMap(Float.init) ?? 0.25
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            let ch = (params["channels"] ?? params["c"]).flatMap(Int.init) ?? 1
            return .anoisesrc(amplitude: amp, sampleRate: sr, channels: ch, duration: duration)
        case "allrgb", "allyuv", "colorchart", "gradients", "haldclutsrc", "life", "mandelbrot",
            "pal75bars", "pal100bars", "smptehdbars", "zoneplate", "sierpinski", "yuvtestsrc",
            "cellauto", "nullsrc", "perlin", "mptestsrc", "colorspectrum", "avsynctest", "buffer", "movie":
            return .pattern(name: name, dimensions: dims, fps: fps, duration: duration)
        case "coreimagesrc":
            let ciName = params["filter"] ?? "CICheckerboardGenerator"
            return .coreimagesrc(filterName: ciName, dimensions: dims, fps: fps, duration: duration)
        case "aevalsrc":
            let exprRaw = params["exprs"] ?? (argsString.contains("=") ? "sin(2*pi*440*t)" : argsString)
            let expr = try FilterExpr.parse(exprRaw.isEmpty ? "sin(2*pi*440*t)" : exprRaw)
            let sr = (params["sample_rate"] ?? params["s"]).flatMap(Int.init) ?? 44_100
            let ch = (params["channels"] ?? params["c"]).flatMap(Int.init) ?? 1
            return .aevalsrc(expr: expr, sampleRate: sr, channels: ch, duration: duration)
        case "sinc":
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            return .sinc(sampleRate: sr, channels: 1, duration: duration)
        case "hilbert":
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            return .hilbert(sampleRate: sr, channels: 1, duration: duration)
        case "afdelaysrc":
            let d = (params["delay"] ?? params["d"]).flatMap(Double.init) ?? 0.5
            let taps = (params["taps"] ?? params["t"]).flatMap(Int.init) ?? 33
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            return .afdelaysrc(delaySamples: d, taps: max(1, taps), sampleRate: sr, channels: 1, duration: duration)
        case "afirsrc":
            let fc = (params["cutoff"] ?? params["f"]).flatMap(Double.init) ?? 0.25
            let taps = (params["taps"] ?? params["t"]).flatMap(Int.init) ?? 65
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            return .afirsrc(cutoffNorm: fc, taps: max(3, taps), sampleRate: sr, channels: 1, duration: duration)
        case "afireqsrc":
            let taps = (params["taps"] ?? params["t"]).flatMap(Int.init) ?? 65
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            return .afireqsrc(taps: max(3, taps), sampleRate: sr, channels: 1, duration: duration)
        case "abuffer", "amovie":
            let sr = (params["sample_rate"] ?? params["r"]).flatMap(Int.init) ?? 44_100
            let ch = parseChannelLayout(params["channel_layout"] ?? params["cl"] ?? "2")
            return .anullsrc(sampleRate: sr, channels: ch, duration: duration)
        default:
            throw FFmpegError.unsupportedFilter("lavfi source '\(name)'")
        }
    }

    private static func parseChannelLayout(_ text: String) -> Int {
        switch text.lowercased() {
        case "mono", "1": 1
        case "stereo", "2": 2
        default: Int(text) ?? 2
        }
    }
}

public enum LavfiGenerator {
    /// Renders a single RGBA8888 frame at `frameIndex` for video lavfi sources.
    public static func renderVideoFrameRGBA(
        source: LavfiSourceKind,
        frameIndex: Int,
        into buffer: inout [UInt8]
    ) {
        switch source {
        case .color(let rgba, let dims, _, _):
            let w = dims.width
            let h = dims.height
            let total = w * h * 4
            if buffer.count != total { buffer = [UInt8](repeating: 0, count: total) }
            for i in stride(from: 0, to: total, by: 4) {
                buffer[i + 0] = rgba.0
                buffer[i + 1] = rgba.1
                buffer[i + 2] = rgba.2
                buffer[i + 3] = rgba.3
            }

        case .rgbtestsrc(let dims, _, _):
            let w = dims.width
            let h = dims.height
            let total = w * h * 4
            if buffer.count != total { buffer = [UInt8](repeating: 0, count: total) }
            let bandH = max(1, h / 3)
            for y in 0..<h {
                let band = min(2, y / bandH)
                for x in 0..<w {
                    let level = UInt8((x * 255) / max(1, w - 1))
                    let idx = (y * w + x) * 4
                    buffer[idx + 0] = band == 0 ? level : 0
                    buffer[idx + 1] = band == 1 ? level : 0
                    buffer[idx + 2] = band == 2 ? level : 0
                    buffer[idx + 3] = 255
                }
            }

        case .testsrc(let dims, _, _):
            let w = dims.width
            let h = dims.height
            let total = w * h * 4
            if buffer.count != total { buffer = [UInt8](repeating: 0, count: total) }
            let bars: [(UInt8, UInt8, UInt8)] = [
                (191, 191, 191),  // gray
                (191, 191, 0),  // yellow
                (0, 191, 191),  // cyan
                (0, 191, 0),  // green
                (191, 0, 191),  // magenta
                (191, 0, 0),  // red
                (0, 0, 191),  // blue
            ]
            let movingX = (frameIndex * 4) % max(1, w)
            for y in 0..<h {
                for x in 0..<w {
                    let idx = (y * w + x) * 4
                    if y < (h * 2) / 3 {
                        let barIdx = min(bars.count - 1, (x * bars.count) / max(1, w))
                        let c = bars[barIdx]
                        buffer[idx + 0] = c.0
                        buffer[idx + 1] = c.1
                        buffer[idx + 2] = c.2
                    } else if y < (h * 5) / 6 {
                        let ramp = UInt8((((x + movingX) % max(1, w)) * 255) / max(1, w))
                        buffer[idx + 0] = ramp
                        buffer[idx + 1] = ramp
                        buffer[idx + 2] = ramp
                    } else {
                        let checker = (((x / 16) + (y / 16) + frameIndex) % 2 == 0) ? UInt8(235) : UInt8(16)
                        buffer[idx + 0] = checker
                        buffer[idx + 1] = checker
                        buffer[idx + 2] = checker
                    }
                    buffer[idx + 3] = 255
                }
            }

        case .testsrc2(let dims, _, _):
            let w = dims.width
            let h = dims.height
            let total = w * h * 4
            if buffer.count != total { buffer = [UInt8](repeating: 0, count: total) }
            let boxSize = max(8, min(w, h) / 6)
            let boxX = (frameIndex * 7) % max(1, w - boxSize)
            let boxY = (frameIndex * 5) % max(1, h - boxSize)
            for y in 0..<h {
                for x in 0..<w {
                    let idx = (y * w + x) * 4
                    let isGridLine = (x % 16 == 0) || (y % 16 == 0)
                    let inMovingBox = x >= boxX && x < boxX + boxSize && y >= boxY && y < boxY + boxSize
                    if inMovingBox {
                        buffer[idx + 0] = 240
                        buffer[idx + 1] = 200
                        buffer[idx + 2] = 40
                    } else if isGridLine {
                        buffer[idx + 0] = 96
                        buffer[idx + 1] = 96
                        buffer[idx + 2] = 96
                    } else {
                        let r = UInt8((x * 255) / max(1, w - 1))
                        let g = UInt8((y * 255) / max(1, h - 1))
                        let b = UInt8(((x + y + frameIndex * 8) * 255) / max(1, w + h))
                        buffer[idx + 0] = r
                        buffer[idx + 1] = g
                        buffer[idx + 2] = b
                    }
                    buffer[idx + 3] = 255
                }
            }

        case .smptebars(let dims, _, _):
            let w = dims.width
            let h = dims.height
            let total = w * h * 4
            if buffer.count != total { buffer = [UInt8](repeating: 0, count: total) }
            let topBars: [(UInt8, UInt8, UInt8)] = [
                (191, 191, 191),  // 75% white
                (191, 191, 0),  // yellow
                (0, 191, 191),  // cyan
                (0, 191, 0),  // green
                (191, 0, 191),  // magenta
                (191, 0, 0),  // red
                (0, 0, 191),  // blue
            ]
            let midBars: [(UInt8, UInt8, UInt8)] = [
                (0, 0, 191),  // blue
                (19, 19, 19),  // black
                (191, 0, 191),  // magenta
                (19, 19, 19),  // black
                (0, 191, 191),  // cyan
                (19, 19, 19),  // black
                (191, 191, 191),  // 75% white
            ]
            let yMidStart = (h * 2) / 3
            let yBotStart = (h * 3) / 4
            for y in 0..<h {
                for x in 0..<w {
                    let idx = (y * w + x) * 4
                    let col: (UInt8, UInt8, UInt8)
                    if y < yMidStart {
                        let bar = min(topBars.count - 1, (x * topBars.count) / max(1, w))
                        col = topBars[bar]
                    } else if y < yBotStart {
                        let bar = min(midBars.count - 1, (x * midBars.count) / max(1, w))
                        col = midBars[bar]
                    } else {
                        let seg = (x * 6) / max(1, w)
                        switch seg {
                        case 0: col = (0, 33, 76)  // -I
                        case 1: col = (255, 255, 255)  // 100% white
                        case 2: col = (50, 0, 106)  // +Q
                        case 3: col = (9, 9, 9)  // -4% PLUGE black
                        case 4: col = (29, 29, 29)  // +4% PLUGE gray
                        default: col = (19, 19, 19)  // 0% black
                        }
                    }
                    buffer[idx + 0] = col.0
                    buffer[idx + 1] = col.1
                    buffer[idx + 2] = col.2
                    buffer[idx + 3] = 255
                }
            }

        case .coreimagesrc(let filterName, let dims, _, _):
            let bgra = V13VideoFilters.renderCoreImageSource(
                name: filterName, width: dims.width, height: dims.height)
            buffer = VideoFilterProcessor.extractPackedRGBA(from: bgra)

        case .pattern(let name, let dims, _, _):
            let w = dims.width
            let h = dims.height
            let total = w * h * 4
            if buffer.count != total { buffer = [UInt8](repeating: 0, count: total) }
            switch name {
            case "mandelbrot":
                for y in 0..<h {
                    let ci = (Double(y) / Double(max(1, h)) - 0.5) * 2.5
                    for x in 0..<w {
                        let cr = (Double(x) / Double(max(1, w)) - 0.7) * 3.0
                        var zr = 0.0
                        var zi = 0.0
                        var iter = 0
                        while zr * zr + zi * zi <= 4.0 && iter < 32 {
                            let tr = zr * zr - zi * zi + cr
                            zi = 2.0 * zr * zi + ci
                            zr = tr
                            iter += 1
                        }
                        let v = UInt8(min(255, iter * 8))
                        let idx = (y * w + x) * 4
                        buffer[idx] = v
                        buffer[idx + 1] = UInt8(min(255, iter * 5))
                        buffer[idx + 2] = UInt8(min(255, 255 - iter * 7))
                        buffer[idx + 3] = 255
                    }
                }
            case "sierpinski":
                for y in 0..<h {
                    for x in 0..<w {
                        let on = ((x + frameIndex) & (y + frameIndex)) == 0
                        let v: UInt8 = on ? 255 : 0
                        let idx = (y * w + x) * 4
                        buffer[idx] = v
                        buffer[idx + 1] = v
                        buffer[idx + 2] = v
                        buffer[idx + 3] = 255
                    }
                }
            case "zoneplate":
                let cx = Double(w) * 0.5
                let cy = Double(h) * 0.5
                for y in 0..<h {
                    let dy = Double(y) - cy
                    for x in 0..<w {
                        let dx = Double(x) - cx
                        let phase = (dx * dx + dy * dy) * 0.02 + Double(frameIndex) * 0.2
                        let v = UInt8(max(0, min(255, Int((127.5 + 127.5 * cos(phase)).rounded()))))
                        let idx = (y * w + x) * 4
                        buffer[idx] = v
                        buffer[idx + 1] = v
                        buffer[idx + 2] = v
                        buffer[idx + 3] = 255
                    }
                }
            case "gradients":
                for y in 0..<h {
                    let g = UInt8((y * 255) / max(1, h - 1))
                    for x in 0..<w {
                        let r = UInt8((x * 255) / max(1, w - 1))
                        let idx = (y * w + x) * 4
                        buffer[idx] = r
                        buffer[idx + 1] = g
                        buffer[idx + 2] = UInt8((frameIndex * 11) & 0xFF)
                        buffer[idx + 3] = 255
                    }
                }
            case "colorchart", "pal75bars", "pal100bars", "smptehdbars":
                let scale: UInt8 = name == "pal75bars" ? 191 : 255
                let palette: [(UInt8, UInt8, UInt8)] = [
                    (scale, scale, scale), (scale, scale, 0), (0, scale, scale),
                    (0, scale, 0), (scale, 0, scale), (scale, 0, 0), (0, 0, scale), (0, 0, 0),
                ]
                for y in 0..<h {
                    for x in 0..<w {
                        let col = palette[min(palette.count - 1, (x * palette.count) / max(1, w))]
                        let idx = (y * w + x) * 4
                        buffer[idx] = col.0
                        buffer[idx + 1] = col.1
                        buffer[idx + 2] = col.2
                        buffer[idx + 3] = 255
                    }
                }
            case "nullsrc":
                for i in stride(from: 0, to: total, by: 4) {
                    buffer[i] = 0
                    buffer[i + 1] = 0
                    buffer[i + 2] = 0
                    buffer[i + 3] = 255
                }
            default:
                // allrgb, allyuv, haldclutsrc, life, cellauto, yuvtestsrc
                for y in 0..<h {
                    for x in 0..<w {
                        let idx = (y * w + x) * 4
                        let p = (y * w + x + frameIndex * 17)
                        buffer[idx] = UInt8(p & 0xFF)
                        buffer[idx + 1] = UInt8((p >> 4) & 0xFF)
                        buffer[idx + 2] = UInt8((p >> 8) & 0xFF)
                        buffer[idx + 3] = 255
                    }
                }
            }

        case .sine, .anullsrc, .anoisesrc, .aevalsrc, .sinc, .hilbert, .afdelaysrc, .afirsrc, .afireqsrc:
            break
        }
    }

    /// Generates interleaved Float32 samples for audio lavfi sources.
    public static func generateAudioFloatSamples(
        source: LavfiSourceKind,
        startSampleFrame: Int,
        frameCount: Int
    ) -> [Float] {
        switch source {
        case .sine(let freq, let sr, let channels, _):
            var out = [Float](repeating: 0, count: frameCount * channels)
            let twoPiOverSR = 2.0 * Double.pi * freq / Double(sr)
            let amplitude: Float = 0.25
            for f in 0..<frameCount {
                let val = amplitude * Float(sin(Double(startSampleFrame + f) * twoPiOverSR))
                let base = f * channels
                for c in 0..<channels {
                    out[base + c] = val
                }
            }
            return out

        case .anullsrc(_, let channels, _):
            return [Float](repeating: 0, count: frameCount * channels)

        case .anoisesrc(let amp, _, let channels, _):
            var out = [Float](repeating: 0, count: frameCount * channels)
            var state: UInt64 = UInt64(startSampleFrame &+ 0x9E37_79B9) | 1
            for f in 0..<frameCount {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                let norm = Float(Int32(truncatingIfNeeded: state)) / Float(Int32.max)
                let sample = norm * amp
                let base = f * channels
                for c in 0..<channels {
                    out[base + c] = sample
                }
            }
            return out

        case .aevalsrc(let expr, let sr, let channels, _):
            var out = [Float](repeating: 0, count: frameCount * channels)
            for f in 0..<frameCount {
                let t = Double(startSampleFrame + f) / Double(max(1, sr))
                let ctx = FilterExpr.Context(variables: ["t": t, "n": Double(startSampleFrame + f)])
                let val = Float(max(-1.0, min(1.0, expr.evaluate(in: ctx))))
                for c in 0..<channels {
                    out[f * channels + c] = val
                }
            }
            return out

        case .sinc(let sr, let channels, _):
            var out = [Float](repeating: 0, count: frameCount * channels)
            for f in 0..<frameCount {
                let x = Double(startSampleFrame + f - frameCount / 2) * Double.pi * 0.25
                let v: Float = abs(x) < 1e-6 ? 1.0 : Float(sin(x) / x)
                for c in 0..<channels { out[f * channels + c] = v * 0.5 }
            }
            _ = sr
            return out

        case .hilbert(_, let channels, _):
            var out = [Float](repeating: 0, count: frameCount * channels)
            for f in 0..<frameCount {
                let n = startSampleFrame + f - frameCount / 2
                let v: Float = (n != 0 && (n & 1) != 0) ? Float(2.0 / (Double.pi * Double(n))) : 0.0
                for c in 0..<channels { out[f * channels + c] = v }
            }
            return out

        case .afdelaysrc(let d, let taps, _, let channels, _):
            return V14CreatorFilters.generateAFDelaySamples(
                delaySamples: d, taps: taps, frameCount: frameCount, channels: channels)

        case .afirsrc(let fc, let taps, _, let channels, _):
            return V14CreatorFilters.generateAFIRSrcSamples(
                cutoffNorm: fc, taps: taps, frameCount: frameCount, channels: channels)

        case .afireqsrc(let taps, let sr, let channels, _):
            let ir = V16AudioAndVisualizers.generateAFIREQSource(
                taps: taps, sampleRate: sr, gains: [(100, 1.0), (1000, 1.2), (8000, 0.8)])
            var out = [Float](repeating: 0, count: frameCount * channels)
            for f in 0..<min(frameCount, ir.count) {
                for c in 0..<channels { out[f * channels + c] = ir[f] }
            }
            return out

        case .testsrc, .testsrc2, .smptebars, .rgbtestsrc, .color, .pattern, .coreimagesrc:
            return []
        }
    }
}
