import Accelerate
import CoreMedia
import CoreVideo
import Foundation

public enum LavfiSourceKind: Sendable {
    case testsrc(dimensions: VideoDimensions, fps: Double, duration: Double)
    case rgbtestsrc(dimensions: VideoDimensions, fps: Double, duration: Double)
    case color(rgba: (UInt8, UInt8, UInt8, UInt8), dimensions: VideoDimensions, fps: Double, duration: Double)
    case sine(frequency: Double, sampleRate: Int, channels: Int, duration: Double)
    case anullsrc(sampleRate: Int, channels: Int, duration: Double)
    case anoisesrc(amplitude: Float, sampleRate: Int, channels: Int, duration: Double)

    public var isVideo: Bool {
        switch self {
        case .testsrc, .rgbtestsrc, .color: true
        case .sine, .anullsrc, .anoisesrc: false
        }
    }

    public static func parse(_ spec: String) throws -> LavfiSourceKind {
        let parts = spec.split(separator: "=", maxSplits: 1)
        let name = String(parts[0]).lowercased()
        let argsString = parts.count > 1 ? String(parts[1]) : ""

        var params: [String: String] = [:]
        for kv in argsString.split(separator: ":") {
            let pair = kv.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                params[pair[0].lowercased()] = String(pair[1])
            }
        }

        let defaultDims = try VideoDimensions(width: 320, height: 240)
        let dims = if let sizeStr = params["size"] ?? params["s"] {
            try VideoDimensions(parsing: sizeStr)
        } else {
            defaultDims
        }
        let fps = (params["rate"] ?? params["r"]).flatMap(CLIParser.parseFrameRate) ?? 25.0
        let duration = (params["duration"] ?? params["d"]).flatMap(CLIParser.parseTimestamp) ?? 5.0

        switch name {
        case "testsrc", "testsrc2", "smptebars":
            return .testsrc(dimensions: dims, fps: fps, duration: duration)
        case "rgbtestsrc":
            return .rgbtestsrc(dimensions: dims, fps: fps, duration: duration)
        case "color":
            let colorStr = params["color"] ?? params["c"] ?? "black"
            let rgba = parseColor(colorStr)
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

    private static func parseColor(_ text: String) -> (UInt8, UInt8, UInt8, UInt8) {
        let lower = text.lowercased()
        switch lower {
        case "black": return (0, 0, 0, 255)
        case "white": return (255, 255, 255, 255)
        case "red": return (255, 0, 0, 255)
        case "green": return (0, 255, 0, 255)
        case "blue": return (0, 0, 255, 255)
        case "yellow": return (255, 255, 0, 255)
        case "cyan": return (0, 255, 255, 255)
        case "magenta": return (255, 0, 255, 255)
        default:
            var hex = lower
            if hex.hasPrefix("#") { hex.removeFirst() }
            if hex.hasPrefix("0x") { hex.removeFirst(2) }
            if hex.count == 6, let rgb = UInt32(hex, radix: 16) {
                return (
                    UInt8((rgb >> 16) & 0xff),
                    UInt8((rgb >> 8) & 0xff),
                    UInt8(rgb & 0xff),
                    255
                )
            }
            return (0, 0, 0, 255)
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
        case let .color(rgba, dims, _, _):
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

        case let .rgbtestsrc(dims, _, _):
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

        case let .testsrc(dims, _, _):
            let w = dims.width
            let h = dims.height
            let total = w * h * 4
            if buffer.count != total { buffer = [UInt8](repeating: 0, count: total) }
            let bars: [(UInt8, UInt8, UInt8)] = [
                (191, 191, 191), // gray
                (191, 191, 0),   // yellow
                (0, 191, 191),   // cyan
                (0, 191, 0),     // green
                (191, 0, 191),   // magenta
                (191, 0, 0),     // red
                (0, 0, 191),     // blue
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

        case .sine, .anullsrc, .anoisesrc:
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
        case let .sine(freq, sr, channels, _):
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

        case let .anullsrc(_, channels, _):
            return [Float](repeating: 0, count: frameCount * channels)

        case let .anoisesrc(amp, _, channels, _):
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

        case .testsrc, .rgbtestsrc, .color:
            return []
        }
    }
}
