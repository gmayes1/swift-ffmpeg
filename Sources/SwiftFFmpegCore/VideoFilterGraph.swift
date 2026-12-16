import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum VideoFilter: Sendable {
    case null
    case scale(width: Int, height: Int)
    case crop(width: Int, height: Int, x: Int?, y: Int?)
    case pad(width: Int, height: Int, x: Int?, y: Int?, rgba: (UInt8, UInt8, UInt8, UInt8))
    case hflip
    case vflip
    case transpose(mode: Int)
    case rotate(radians: Double, rgba: (UInt8, UInt8, UInt8, UInt8))
    case eq(brightness: Double, contrast: Double, saturation: Double)
    case hue(degrees: Double, saturation: Double, brightness: Double)
    case negate
    case unsharp(amount: Double)
    case gblur(sigma: Double)
    case boxblur(radius: Double)
    case drawbox(x: Int, y: Int, width: Int, height: Int, rgba: (UInt8, UInt8, UInt8, UInt8), thickness: Int)
    case fade(isFadeOut: Bool, startSeconds: Double, durationSeconds: Double)
    case setpts(factor: Double)
    case yadif
    case format(RawPixelFormat)
    case fps(Double)

    public static func parseChain(_ graph: String?) throws -> [VideoFilter] {
        guard let graph, !graph.trimmingCharacters(in: .whitespaces).isEmpty else {
            return []
        }
        var result: [VideoFilter] = []
        for rawItem in graph.split(separator: ",") {
            let item = rawItem.trimmingCharacters(in: .whitespaces)
            let parts = item.split(separator: "=", maxSplits: 1)
            let name = String(parts[0]).lowercased()
            let argString = parts.count > 1 ? String(parts[1]) : ""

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
                let mode = Int(argString.isEmpty ? "1" : argString) ?? -1
                guard (0...3).contains(mode) else {
                    throw FFmpegError.unsupportedFilter("transpose=\(argString)")
                }
                result.append(.transpose(mode: mode))
            case "scale":
                let dims = argString.split(separator: ":").map(String.init)
                guard dims.count == 2,
                      let w = Int(dims[0]),
                      let h = Int(dims[1]),
                      (w > 0 || w == -1 || w == -2),
                      (h > 0 || h == -1 || h == -2),
                      !(w < 0 && h < 0) else {
                    throw FFmpegError.unsupportedFilter("scale=\(argString)")
                }
                result.append(.scale(width: w, height: h))
            case "crop":
                let args = argString.split(separator: ":").map(String.init)
                guard (2...4).contains(args.count),
                      let w = Int(args[0]), w > 0,
                      let h = Int(args[1]), h > 0 else {
                    throw FFmpegError.unsupportedFilter("crop=\(argString)")
                }
                let x = args.count >= 3 ? Int(args[2]) : nil
                let y = args.count >= 4 ? Int(args[3]) : nil
                result.append(.crop(width: w, height: h, x: x, y: y))
            case "pad":
                let args = argString.split(separator: ":").map(String.init)
                guard (2...5).contains(args.count),
                      let w = Int(args[0]), w > 0,
                      let h = Int(args[1]), h > 0 else {
                    throw FFmpegError.unsupportedFilter("pad=\(argString)")
                }
                let x = args.count >= 3 ? Int(args[2]) : nil
                let y = args.count >= 4 ? Int(args[3]) : nil
                let rgba = args.count >= 5 ? parseColor(args[4]) : (0, 0, 0, 255)
                result.append(.pad(width: w, height: h, x: x, y: y, rgba: rgba))
            case "rotate":
                let kv = parseKeyValues(argString)
                let angleExpr = kv["angle"] ?? kv["a"] ?? argString.split(separator: ":").first.map(String.init) ?? "0"
                guard let rad = parseAngleRadians(angleExpr) else {
                    throw FFmpegError.unsupportedFilter("rotate=\(argString)")
                }
                let fill = kv["fillcolor"] ?? kv["c"] ?? "black"
                result.append(.rotate(radians: rad, rgba: parseColor(fill)))
            case "eq":
                var brightness = 0.0
                var contrast = 1.0
                var saturation = 1.0
                for kv in argString.split(separator: ":") {
                    let pair = kv.split(separator: "=", maxSplits: 1)
                    guard pair.count == 2, let val = Double(pair[1]) else {
                        throw FFmpegError.unsupportedFilter("eq=\(argString)")
                    }
                    switch pair[0].lowercased() {
                    case "brightness": brightness = val
                    case "contrast": contrast = val
                    case "saturation": saturation = val
                    default: throw FFmpegError.unsupportedFilter("eq parameter '\(pair[0])'")
                    }
                }
                result.append(.eq(brightness: brightness, contrast: contrast, saturation: saturation))
            case "hue":
                let kv = parseKeyValues(argString)
                let hDeg = kv["h"].flatMap(Double.init) ?? 0.0
                let sat = kv["s"].flatMap(Double.init) ?? 1.0
                let br = kv["b"].flatMap(Double.init) ?? 0.0
                result.append(.hue(degrees: hDeg, saturation: sat, brightness: br))
            case "unsharp":
                let kv = parseKeyValues(argString)
                let amt = (kv["la"] ?? kv["luma_amount"]).flatMap(Double.init) ?? 1.0
                result.append(.unsharp(amount: max(0.0, amt)))
            case "gblur":
                let kv = parseKeyValues(argString)
                let sigma = kv["sigma"].flatMap(Double.init) ?? Double(argString) ?? 1.0
                result.append(.gblur(sigma: max(0.0, sigma)))
            case "boxblur":
                let first = argString.split(separator: ":").first.map(String.init) ?? "2"
                let radiusStr = first.split(separator: "=").last.map(String.init) ?? first
                let radius = Double(radiusStr) ?? 2.0
                result.append(.boxblur(radius: max(1.0, radius)))
            case "drawbox":
                let kv = parseKeyValues(argString)
                let positional = argString.split(separator: ":").map(String.init)
                let x = (kv["x"].flatMap(Int.init)) ?? (positional.count > 0 ? Int(positional[0]) : nil) ?? 0
                let y = (kv["y"].flatMap(Int.init)) ?? (positional.count > 1 ? Int(positional[1]) : nil) ?? 0
                let w = (kv["w"] ?? kv["width"]).flatMap(Int.init) ?? (positional.count > 2 ? Int(positional[2]) : nil) ?? 32
                let h = (kv["h"] ?? kv["height"]).flatMap(Int.init) ?? (positional.count > 3 ? Int(positional[3]) : nil) ?? 32
                let colorStr = kv["color"] ?? kv["c"] ?? (positional.count > 4 ? positional[4] : "black")
                let thickness = (kv["t"] ?? kv["thickness"]).flatMap(Int.init)
                    ?? (positional.count > 5 ? (positional[5] == "fill" ? -1 : Int(positional[5])) : nil)
                    ?? 3
                result.append(.drawbox(x: x, y: y, width: max(1, w), height: max(1, h), rgba: parseColor(colorStr), thickness: thickness))
            case "fade":
                let kv = parseKeyValues(argString)
                let type = (kv["t"] ?? kv["type"] ?? "in").lowercased()
                let st = (kv["st"] ?? kv["start_time"]).flatMap(Double.init) ?? 0.0
                let dur = (kv["d"] ?? kv["duration"]).flatMap(Double.init) ?? 1.0
                result.append(.fade(isFadeOut: type == "out", startSeconds: st, durationSeconds: max(0.001, dur)))
            case "setpts":
                let cleaned = argString.replacingOccurrences(of: "*PTS", with: "").replacingOccurrences(of: "PTS*", with: "")
                let factor = (argString == "PTS-STARTPTS") ? 1.0 : (Double(cleaned) ?? 1.0)
                result.append(.setpts(factor: max(0.05, factor)))
            case "format":
                guard let pf = RawPixelFormat(ffmpegName: argString) else {
                    throw FFmpegError.unsupportedPixelFormat(argString)
                }
                result.append(.format(pf))
            case "fps":
                let valStr = argString.split(separator: "=").last.map(String.init) ?? argString
                guard let rate = CLIParser.parseFrameRate(valStr), rate > 0 else {
                    throw FFmpegError.unsupportedFilter("fps=\(argString)")
                }
                result.append(.fps(rate))
            default:
                throw FFmpegError.unsupportedFilter(item)
            }
        }
        return result
    }

    private static func parseKeyValues(_ text: String) -> [String: String] {
        var dict: [String: String] = [:]
        for part in text.split(separator: ":") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                dict[pair[0].lowercased()] = String(pair[1])
            }
        }
        return dict
    }

    private static func parseAngleRadians(_ expr: String) -> Double? {
        let lower = expr.lowercased().trimmingCharacters(in: .whitespaces)
        if lower == "pi" { return .pi }
        if lower == "-pi" { return -.pi }
        if lower.contains("*pi/180"), let deg = Double(lower.replacingOccurrences(of: "*pi/180", with: "")) {
            return deg * .pi / 180.0
        }
        if lower.hasPrefix("pi/"), let div = Double(lower.dropFirst(3)), div != 0 {
            return .pi / div
        }
        return Double(lower)
    }

    private static func parseColor(_ text: String) -> (UInt8, UInt8, UInt8, UInt8) {
        let clean = text.split(separator: "@").first.map(String.init) ?? text
        switch clean.lowercased() {
        case "black": return (0, 0, 0, 255)
        case "white": return (255, 255, 255, 255)
        case "red": return (255, 0, 0, 255)
        case "green": return (0, 255, 0, 255)
        case "blue": return (0, 0, 255, 255)
        case "yellow": return (255, 255, 0, 255)
        case "cyan": return (0, 255, 255, 255)
        case "magenta": return (255, 0, 255, 255)
        default:
            var hex = clean.lowercased()
            if hex.hasPrefix("#") { hex.removeFirst() }
            if hex.hasPrefix("0x") { hex.removeFirst(2) }
            if hex.count == 6, let rgb = UInt32(hex, radix: 16) {
                return (UInt8((rgb >> 16) & 0xff), UInt8((rgb >> 8) & 0xff), UInt8(rgb & 0xff), 255)
            }
            return (0, 0, 0, 255)
        }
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
        explicitOutputSize == nil && filters.allSatisfy {
            switch $0 {
            case .null, .format, .fps, .setpts: true
            default: false
            }
        }
    }

    public var ptsFactor: Double {
        var factor = 1.0
        for filter in filters {
            if case let .setpts(f) = filter { factor *= f }
        }
        return factor
    }

    public func targetFPS(defaultFPS: Double?) -> Double? {
        for filter in filters.reversed() {
            if case let .fps(rate) = filter {
                return rate
            }
        }
        return defaultFPS
    }

    public func outputDimensions(for inputSize: VideoDimensions) -> VideoDimensions {
        var w = inputSize.width
        var h = inputSize.height
        for filter in filters {
            switch filter {
            case let .scale(targetW, targetH):
                (w, h) = resolveScaleDimensions(inW: w, inH: h, targetW: targetW, targetH: targetH)
            case let .crop(cropW, cropH, _, _):
                w = min(w, cropW)
                h = min(h, cropH)
            case let .pad(padW, padH, _, _, _):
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
    public func processBGRA(_ source: CVPixelBuffer, timeSeconds: Double = 0.0) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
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
        return processBuffer(current, timeSeconds: timeSeconds)
    }

    public func processBuffer(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        timeSeconds: Double = 0.0
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        var current = input
        for filter in filters {
            current = applySingle(filter, to: current, timeSeconds: timeSeconds)
        }

        if let explicitOutputSize,
           current.width != explicitOutputSize.width || current.height != explicitOutputSize.height {
            let scaled = vImage.PixelBuffer<vImage.Interleaved8x4>(
                width: explicitOutputSize.width,
                height: explicitOutputSize.height
            )
            current.scale(destination: scaled)
            current = scaled
        }
        return current
    }

    public func render(_ source: vImage.PixelBuffer<vImage.Interleaved8x4>, into destination: CVPixelBuffer) {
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
            source.scale(destination: dstView)
        }
    }

    public func apply(from source: CVPixelBuffer, to destination: CVPixelBuffer, timeSeconds: Double = 0.0) {
        let processed = processBGRA(source, timeSeconds: timeSeconds)
        render(processed, into: destination)
    }

    public func apply(from source: CVReadOnlyPixelBuffer, to destination: borrowing CVMutablePixelBuffer, timeSeconds: Double = 0.0) {
        source.withUnsafeBuffer { srcBuf in
            let processed = processBGRA(srcBuf, timeSeconds: timeSeconds)
            destination.withUnsafeBuffer { dstBuf in
                render(processed, into: dstBuf)
            }
        }
    }

    public func encodeImage(
        from bgraBuffer: vImage.PixelBuffer<vImage.Interleaved8x4>,
        formatExtension: String
    ) throws -> Data {
        let rgba = vImage.PixelBuffer<vImage.Interleaved8x4>(width: bgraBuffer.width, height: bgraBuffer.height)
        bgraBuffer.permuteChannels(to: (2, 1, 0, 3), destination: rgba)

        if ["ppm", "pgm", "pam"].contains(formatExtension.lowercased()) {
            return try NetpbmImage.encode(rgba: rgba, format: formatExtension.lowercased())
        }

        guard let cgFormat = vImage_CGImageFormat(
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        ),
        let cgImage = rgba.makeCGImage(cgImageFormat: cgFormat) else {
            throw FFmpegError.mediaFailure("Failed to construct CGImage for image export.")
        }

        let utType: UTType = switch formatExtension.lowercased() {
        case "jpg", "jpeg": .jpeg
        case "tiff", "tif": .tiff
        case "heic": .heic
        case "bmp": .bmp
        case "gif": .gif
        case "webp": .webP
        default: .png
        }

        let outputData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outputData, utType.identifier as CFString, 1, nil) else {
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
        timeSeconds: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let inW = input.width
        let inH = input.height

        switch filter {
        case .null, .format, .fps, .setpts:
            return input

        case let .scale(targetW, targetH):
            let (outW, outH) = resolveScaleDimensions(inW: inW, inH: inH, targetW: targetW, targetH: targetH)
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: outW, height: outH)
            input.scale(destination: dest)
            return dest

        case let .crop(cropW, cropH, optX, optY):
            let actualW = min(cropW, inW)
            let actualH = min(cropH, inH)
            let x = max(0, min(optX ?? (inW - actualW) / 2, inW - actualW))
            let y = max(0, min(optY ?? (inH - actualH) / 2, inH - actualH))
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

        case let .pad(padW, padH, optX, optY, rgba):
            let outW = max(inW, padW)
            let outH = max(inH, padH)
            let x = max(0, min(optX ?? (outW - inW) / 2, outW - inW))
            let y = max(0, min(optY ?? (outH - inH) / 2, outH - inH))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: outW, height: outH)
            dest.withUnsafeVImageBuffer { dstBuf in
                guard let dBase = dstBuf.data else { return }
                for row in 0..<outH {
                    let rowPtr = dBase.advanced(by: row * dstBuf.rowBytes)
                    for col in 0..<outW {
                        let p = col * 4
                        rowPtr.storeBytes(of: rgba.2, toByteOffset: p + 0, as: UInt8.self) // B
                        rowPtr.storeBytes(of: rgba.1, toByteOffset: p + 1, as: UInt8.self) // G
                        rowPtr.storeBytes(of: rgba.0, toByteOffset: p + 2, as: UInt8.self) // R
                        rowPtr.storeBytes(of: rgba.3, toByteOffset: p + 3, as: UInt8.self) // A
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

        case let .transpose(mode):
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

        case let .rotate(radians, rgba):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let bgra: Pixel_8888 = (rgba.2, rgba.1, rgba.0, rgba.3)
            input.rotate(.angleInRadians(Float(-radians)), backgroundColor: bgra, destination: dest)
            return dest

        case .negate:
            let divisor: Int32 = 1
            var matrix: [Int16] = [
                -1,  0,  0, 0,
                 0, -1,  0, 0,
                 0,  0, -1, 0,
                 0,  0,  0, 1,
            ]
            var preBias: [Int16] = [0, 0, 0, 0]
            var postBias: [Int32] = [255, 255, 255, 0]
            return applyColorMatrix(to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case let .eq(brightness, contrast, saturation):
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
                Int16(((c * (sb + s)) * scale).rounded()), Int16(((c * sb) * scale).rounded()), Int16(((c * sb) * scale).rounded()), 0,
                Int16(((c * sg) * scale).rounded()), Int16(((c * (sg + s)) * scale).rounded()), Int16(((c * sg) * scale).rounded()), 0,
                Int16(((c * sr) * scale).rounded()), Int16(((c * sr) * scale).rounded()), Int16(((c * (sr + s)) * scale).rounded()), 0,
                0, 0, 0, Int16(divisor),
            ]
            var preBias: [Int16] = [-128, -128, -128, 0]
            let postOffset = Int32(((128.0 + bOffset) * scale).rounded())
            var postBias: [Int32] = [postOffset, postOffset, postOffset, 0]
            return applyColorMatrix(to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case let .hue(degrees, saturation, brightness):
            let rad = degrees * .pi / 180.0
            let cosA = cos(rad)
            let sinA = sin(rad)
            let s = saturation
            // Standard RGB hue rotation matrix
            let lumR = 0.213, lumG = 0.715, lumB = 0.072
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
            // BGRA column-major order
            var matrix: [Int16] = [
                Int16((r22 * scale).rounded()), Int16((r12 * scale).rounded()), Int16((r02 * scale).rounded()), 0,
                Int16((r21 * scale).rounded()), Int16((r11 * scale).rounded()), Int16((r01 * scale).rounded()), 0,
                Int16((r20 * scale).rounded()), Int16((r10 * scale).rounded()), Int16((r00 * scale).rounded()), 0,
                0, 0, 0, Int16(divisor),
            ]
            var preBias: [Int16] = [0, 0, 0, 0]
            let bOff = Int32((brightness * 255.0 * scale).rounded())
            var postBias: [Int32] = [bOff, bOff, bOff, 0]
            return applyColorMatrix(to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case let .unsharp(amount):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let center = Int16((1.0 + 4.0 * amount) * 16.0)
            let edge = Int16(-amount * 16.0)
            var kernel: [Int16] = [
                0, edge, 0,
                edge, center, edge,
                0, edge, 0,
            ]
            input.withUnsafeVImageBuffer { srcBuf in
                dest.withUnsafeVImageBuffer { dstBuf in
                    var sBuf = srcBuf
                    var dBuf = dstBuf
                    _ = vImageConvolve_ARGB8888(
                        &sBuf, &dBuf, nil, 0, 0, &kernel, 3, 3, 16, nil,
                        vImage_Flags(kvImageEdgeExtend)
                    )
                }
            }
            return dest

        case let .gblur(sigma):
            let k = max(3, (Int((sigma * 2.0).rounded()) | 1))
            let temp = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.tentConvolve(kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: temp)
            temp.tentConvolve(kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: dest)
            return dest

        case let .boxblur(radius):
            let k = max(3, (Int((radius * 2.0 + 1.0).rounded()) | 1))
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.boxConvolve(kernelSize: vImage.Size(width: k, height: k), edgeMode: .extend, destination: dest)
            return dest

        case let .drawbox(bx, by, bw, bh, rgba, thickness):
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
            input.copy(to: dest)
            let x0 = max(0, min(bx, inW))
            let y0 = max(0, min(by, inH))
            let x1 = max(0, min(bx + bw, inW))
            let y1 = max(0, min(by + bh, inH))
            dest.withUnsafeVImageBuffer { dstBuf in
                guard let base = dstBuf.data else { return }
                for py in y0..<y1 {
                    let rowPtr = base.advanced(by: py * dstBuf.rowBytes)
                    for px in x0..<x1 {
                        let isBorder = thickness < 0
                            || px < x0 + thickness || px >= x1 - thickness
                            || py < y0 + thickness || py >= y1 - thickness
                        if isBorder {
                            let off = px * 4
                            rowPtr.storeBytes(of: rgba.2, toByteOffset: off + 0, as: UInt8.self)
                            rowPtr.storeBytes(of: rgba.1, toByteOffset: off + 1, as: UInt8.self)
                            rowPtr.storeBytes(of: rgba.0, toByteOffset: off + 2, as: UInt8.self)
                            rowPtr.storeBytes(of: rgba.3, toByteOffset: off + 3, as: UInt8.self)
                        }
                    }
                }
            }
            return dest

        case let .fade(isFadeOut, startSeconds, durationSeconds):
            let progress = max(0.0, min(1.0, (timeSeconds - startSeconds) / durationSeconds))
            let gain = isFadeOut ? (1.0 - progress) : progress
            let divisor: Int32 = 256
            let g = Int16((gain * Double(divisor)).rounded())
            var matrix: [Int16] = [
                g, 0, 0, 0,
                0, g, 0, 0,
                0, 0, g, 0,
                0, 0, 0, Int16(divisor),
            ]
            var preBias: [Int16] = [0, 0, 0, 0]
            var postBias: [Int32] = [0, 0, 0, 0]
            return applyColorMatrix(to: input, matrix: &matrix, divisor: divisor, preBias: &preBias, postBias: &postBias)

        case .yadif:
            // Spatial line-averaging deinterlace: keep even rows, average neighboring rows for odd rows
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
                                let avg = (UInt16(prevRow.load(fromByteOffset: i, as: UInt8.self))
                                    + UInt16(nextRow.load(fromByteOffset: i, as: UInt8.self))) >> 1
                                dstRow.storeBytes(of: UInt8(avg), toByteOffset: i, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            return dest
        }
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
