import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation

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

    public static func parseChain(_ graph: String?) throws(FFmpegError) -> [VideoFilter] {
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
                    throw .unsupportedFilter("transpose=\(argString)")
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
                    throw .unsupportedFilter("scale=\(argString)")
                }
                result.append(.scale(width: w, height: h))
            case "crop":
                let args = argString.split(separator: ":").map(String.init)
                guard (2...4).contains(args.count),
                      let w = Int(args[0]), w > 0,
                      let h = Int(args[1]), h > 0 else {
                    throw .unsupportedFilter("crop=\(argString)")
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
                        throw .unsupportedFilter("eq=\(argString)")
                    }
                    switch pair[0].lowercased() {
                    case "brightness": brightness = val
                    case "contrast": contrast = val
                    case "saturation": saturation = val
                    default: throw .unsupportedFilter("eq parameter '\(pair[0])'")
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
                    throw .unsupportedPixelFormat(argString)
                }
                result.append(.format(pf))
            case "fps":
                let valStr = argString.split(separator: "=").last.map(String.init) ?? argString
                guard let rate = CLIParser.parseFrameRate(valStr), rate > 0 else {
                    throw .unsupportedFilter("fps=\(argString)")
                }
                result.append(.fps(rate))
            default:
                throw .unsupportedFilter(item)
            }
        }
        return result
    }
}

public struct VideoFilterProcessor: @unchecked Sendable {
    public let filters: [VideoFilter]
    public let context: CIContext
    public let explicitOutputSize: VideoDimensions?

    public init(filters: [VideoFilter], explicitOutputSize: VideoDimensions? = nil) {
        self.filters = filters
        self.explicitOutputSize = explicitOutputSize
        self.context = CIContext(options: [.useSoftwareRenderer: false])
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

    public func apply(to pixelBuffer: CVPixelBuffer) -> CIImage {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        for filter in filters {
            image = applySingle(filter, to: image)
        }
        if let explicitOutputSize {
            image = scaleImage(image, toWidth: explicitOutputSize.width, height: explicitOutputSize.height)
        }
        return image
    }

    public func render(_ image: CIImage, into destination: CVPixelBuffer) {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        context.render(
            image,
            to: destination,
            bounds: CGRect(
                x: 0,
                y: 0,
                width: CVPixelBufferGetWidth(destination),
                height: CVPixelBufferGetHeight(destination)
            ),
            colorSpace: colorSpace
        )
    }

    private func applySingle(_ filter: VideoFilter, to input: CIImage) -> CIImage {
        let extent = input.extent
        let inW = Int(extent.width.rounded())
        let inH = Int(extent.height.rounded())

        switch filter {
        case .null, .format, .fps:
            return input

        case let .scale(targetW, targetH):
            let (outW, outH) = resolveScaleDimensions(inW: inW, inH: inH, targetW: targetW, targetH: targetH)
            return scaleImage(input, toWidth: outW, height: outH)

        case let .crop(cropW, cropH, optX, optY):
            let actualW = min(cropW, inW)
            let actualH = min(cropH, inH)
            let x = max(0, min(optX ?? (inW - actualW) / 2, inW - actualW))
            let yTop = max(0, min(optY ?? (inH - actualH) / 2, inH - actualH))
            // CoreImage uses bottom-left origin; convert FFmpeg top-left y to CoreImage bottom-left y
            let yBottom = extent.origin.y + CGFloat(inH - yTop - actualH)
            let rect = CGRect(x: extent.origin.x + CGFloat(x), y: yBottom, width: CGFloat(actualW), height: CGFloat(actualH))
            let cropped = input.cropped(to: rect)
            return cropped.transformed(by: CGAffineTransform(translationX: -rect.origin.x, y: -rect.origin.y))

        case .hflip:
            let tx = CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -(extent.origin.x * 2 + extent.width), y: 0)
            return normalizeOrigin(input.transformed(by: tx))

        case .vflip:
            let tx = CGAffineTransform(scaleX: 1, y: -1)
                .translatedBy(x: 0, y: -(extent.origin.y * 2 + extent.height))
            return normalizeOrigin(input.transformed(by: tx))

        case let .transpose(mode):
            // 0: 90 CCW + vflip, 1: 90 CW, 2: 90 CCW, 3: 90 CW + vflip
            var img = input
            switch mode {
            case 0:
                img = img.transformed(by: CGAffineTransform(rotationAngle: .pi / 2))
                img = normalizeOrigin(img)
                img = applySingle(.vflip, to: img)
            case 1:
                img = img.transformed(by: CGAffineTransform(rotationAngle: -.pi / 2))
            case 2:
                img = img.transformed(by: CGAffineTransform(rotationAngle: .pi / 2))
            case 3:
                img = img.transformed(by: CGAffineTransform(rotationAngle: -.pi / 2))
                img = normalizeOrigin(img)
                img = applySingle(.vflip, to: img)
            default:
                break
            }
            return normalizeOrigin(img)

        case let .eq(brightness, contrast, saturation):
            let f = CIFilter.colorControls()
            f.inputImage = input
            f.brightness = Float(brightness)
            f.contrast = Float(contrast)
            f.saturation = Float(saturation)
            return f.outputImage ?? input

        case let .gblur(sigma):
            let clamped = input.clampedToExtent()
            let f = CIFilter.gaussianBlur()
            f.inputImage = clamped
            f.radius = Float(sigma)
            return (f.outputImage ?? clamped).cropped(to: extent)

        case let .boxblur(radius):
            let clamped = input.clampedToExtent()
            let f = CIFilter.boxBlur()
            f.inputImage = clamped
            f.radius = Float(radius)
            return (f.outputImage ?? clamped).cropped(to: extent)
        }
    }

    private func scaleImage(_ image: CIImage, toWidth outW: Int, height outH: Int) -> CIImage {
        let normalized = normalizeOrigin(image)
        let sx = CGFloat(outW) / max(1, normalized.extent.width)
        let sy = CGFloat(outH) / max(1, normalized.extent.height)
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = normalized
        f.scale = Float(sy)
        f.aspectRatio = Float(sx / sy)
        let scaled = f.outputImage ?? normalized.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        return scaled.cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
    }

    private func normalizeOrigin(_ image: CIImage) -> CIImage {
        let origin = image.extent.origin
        guard origin.x != 0 || origin.y != 0 else { return image }
        return image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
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
