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
    case hflip
    case vflip
    case transpose(mode: Int)
    case eq(brightness: Double, contrast: Double, saturation: Double)
    case gblur(sigma: Double)
    case boxblur(radius: Double)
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
            case "gblur":
                var sigma = 1.0
                for kv in argString.split(separator: ":") {
                    let pair = kv.split(separator: "=", maxSplits: 1)
                    if pair.count == 2, pair[0].lowercased() == "sigma", let v = Double(pair[1]) {
                        sigma = v
                    } else if pair.count == 1, let v = Double(pair[0]) {
                        sigma = v
                    }
                }
                result.append(.gblur(sigma: max(0.0, sigma)))
            case "boxblur":
                let first = argString.split(separator: ":").first.map(String.init) ?? "2"
                let radiusStr = first.split(separator: "=").last.map(String.init) ?? first
                let radius = Double(radiusStr) ?? 2.0
                result.append(.boxblur(radius: max(1.0, radius)))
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
            case .null, .format, .fps: true
            default: false
            }
        }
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
    public func processBGRA(_ source: CVPixelBuffer) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }

        let w = CVPixelBufferGetWidth(source)
        let h = CVPixelBufferGetHeight(source)
        let bpr = CVPixelBufferGetBytesPerRow(source)
        var current = vImage.PixelBuffer<vImage.Interleaved8x4>(width: w, height: h)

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

        for filter in filters {
            current = applySingle(filter, to: current)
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

    public func apply(from source: CVPixelBuffer, to destination: CVPixelBuffer) {
        let processed = processBGRA(source)
        render(processed, into: destination)
    }

    public func apply(from source: CVReadOnlyPixelBuffer, to destination: borrowing CVMutablePixelBuffer) {
        source.withUnsafeBuffer { srcBuf in
            let processed = processBGRA(srcBuf)
            destination.withUnsafeBuffer { dstBuf in
                render(processed, into: dstBuf)
            }
        }
    }

    public func encodeImage(
        from bgraBuffer: vImage.PixelBuffer<vImage.Interleaved8x4>,
        formatExtension: String
    ) throws -> Data {
        // Convert BGRA8888 -> RGBA8888 for clean CGImage / ImageIO encoding
        let rgba = vImage.PixelBuffer<vImage.Interleaved8x4>(width: bgraBuffer.width, height: bgraBuffer.height)
        bgraBuffer.permuteChannels(to: (2, 1, 0, 3), destination: rgba)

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
        to input: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let inW = input.width
        let inH = input.height

        switch filter {
        case .null, .format, .fps:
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
                    let srcRowBytes = srcBuf.rowBytes
                    let dstRowBytes = dstBuf.rowBytes
                    let copyBytes = actualW * 4
                    for row in 0..<actualH {
                        let sOffset = (y + row) * srcRowBytes + x * 4
                        let dOffset = row * dstRowBytes
                        memcpy(dBase.advanced(by: dOffset), sBase.advanced(by: sOffset), copyBytes)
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
            // 0: 90 CCW + vflip, 1: 90 CW, 2: 90 CCW, 3: 90 CW + vflip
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

        case let .eq(brightness, contrast, saturation):
            // BGRA8888 channel order: [B, G, R, A]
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
            // 4x4 matrix in column-major order for vImageMatrixMultiply_ARGB8888 ([B, G, R, A])
            let m00 = Int16(((c * (sb + s)) * scale).rounded())
            let m01 = Int16(((c * sb) * scale).rounded())
            let m02 = Int16(((c * sb) * scale).rounded())

            let m10 = Int16(((c * sg) * scale).rounded())
            let m11 = Int16(((c * (sg + s)) * scale).rounded())
            let m12 = Int16(((c * sg) * scale).rounded())

            let m20 = Int16(((c * sr) * scale).rounded())
            let m21 = Int16(((c * sr) * scale).rounded())
            let m22 = Int16(((c * (sr + s)) * scale).rounded())

            var matrix: [Int16] = [
                m00, m01, m02, 0,
                m10, m11, m12, 0,
                m20, m21, m22, 0,
                0,   0,   0,   Int16(divisor),
            ]
            var preBias: [Int16] = [-128, -128, -128, 0]
            let postOffset = Int32(((128.0 + bOffset) * scale).rounded())
            var postBias: [Int32] = [postOffset, postOffset, postOffset, 0]

            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: inW, height: inH)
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
        }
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
