import AVFoundation
import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum NetpbmImage {
    public struct Header: Sendable {
        public let magic: String
        public let width: Int
        public let height: Int
        public let maxVal: Int
        public let headerByteCount: Int
        public let pixelFormat: RawPixelFormat
    }

    public static func inspectHeader(url: URL) throws -> Header {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try parseHeader(data: data)
    }

    public static func parseHeader(data: Data) throws -> Header {
        let bytes = Array(data.prefix(512))
        var idx = 0

        func nextToken() -> String? {
            while idx < bytes.count {
                let b = bytes[idx]
                if b == 0x23 {  // '#' comment
                    while idx < bytes.count && bytes[idx] != 0x0A { idx += 1 }
                    continue
                }
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                    idx += 1
                    continue
                }
                break
            }
            let start = idx
            while idx < bytes.count {
                let b = bytes[idx]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x23 {
                    break
                }
                idx += 1
            }
            guard idx > start else { return nil }
            return String(decoding: bytes[start..<idx], as: UTF8.self)
        }

        guard let magic = nextToken() else {
            throw FFmpegError.mediaFailure("Invalid Netpbm header.")
        }

        if magic == "P7" {
            var width = 0
            var height = 0
            var depth = 4
            var maxVal = 255
            while let tok = nextToken(), tok != "ENDHDR" {
                switch tok {
                case "WIDTH": width = Int(nextToken() ?? "") ?? 0
                case "HEIGHT": height = Int(nextToken() ?? "") ?? 0
                case "DEPTH": depth = Int(nextToken() ?? "") ?? 4
                case "MAXVAL": maxVal = Int(nextToken() ?? "") ?? 255
                default: _ = nextToken()
                }
            }
            if idx < bytes.count && (bytes[idx] == 0x0A || bytes[idx] == 0x20) { idx += 1 }
            guard width > 0, height > 0 else { throw FFmpegError.mediaFailure("Invalid PAM dimensions.") }
            let pf: RawPixelFormat = depth == 1 ? .gray : (depth == 3 ? .rgb24 : .rgba)
            return Header(
                magic: magic, width: width, height: height, maxVal: maxVal, headerByteCount: idx,
                pixelFormat: pf)
        }

        guard magic == "P5" || magic == "P6",
            let wStr = nextToken(), let w = Int(wStr), w > 0,
            let hStr = nextToken(), let h = Int(hStr), h > 0,
            let mStr = nextToken(), let m = Int(mStr), m > 0
        else {
            throw FFmpegError.mediaFailure("Unsupported or invalid Netpbm header (\(magic)).")
        }
        if idx < bytes.count { idx += 1 }  // skip single whitespace byte
        return Header(
            magic: magic, width: w, height: h, maxVal: m, headerByteCount: idx,
            pixelFormat: magic == "P5" ? .gray : .rgb24)
    }

    public static func decodeBGRA(url: URL) throws -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let data = try Data(contentsOf: url)
        let header = try parseHeader(data: data)
        let payload = data.dropFirst(header.headerByteCount)
        let dims = try VideoDimensions(width: header.width, height: header.height)
        let needed = header.pixelFormat.frameByteCount(width: dims.width, height: dims.height)
        guard payload.count >= needed else {
            throw FFmpegError.incompletePixelData
        }
        let srcBytes = Array(payload.prefix(needed))
        var bgraBytes = [UInt8](repeating: 0, count: dims.width * dims.height * 4)
        try RawPixelPipeline.convertFrame(
            src: srcBytes.span, srcFormat: header.pixelFormat, srcDims: dims,
            dst: &bgraBytes, dstFormat: .bgra, dstDims: dims
        )
        let pb = vImage.PixelBuffer<vImage.Interleaved8x4>(width: dims.width, height: dims.height)
        let rowBytes = dims.width * 4
        pb.withUnsafeVImageBuffer { dstBuf in
            bgraBytes.withUnsafeBytes { raw in
                guard let sBase = raw.baseAddress, let dBase = dstBuf.data else { return }
                for y in 0..<dims.height {
                    memcpy(
                        dBase.advanced(by: y * dstBuf.rowBytes), sBase.advanced(by: y * rowBytes), rowBytes)
                }
            }
        }
        return pb
    }

    public static func encode(rgba: vImage.PixelBuffer<vImage.Interleaved8x4>, format: String) throws
        -> Data
    {
        let w = rgba.width
        let h = rgba.height
        var rgbaBytes = [UInt8](repeating: 0, count: w * h * 4)
        let rowBytes = w * 4
        rgba.withUnsafeVImageBuffer { srcBuf in
            rgbaBytes.withUnsafeMutableBytes { dstRaw in
                guard let sBase = srcBuf.data, let dBase = dstRaw.baseAddress else { return }
                for y in 0..<h {
                    memcpy(
                        dBase.advanced(by: y * rowBytes), sBase.advanced(by: y * srcBuf.rowBytes), rowBytes)
                }
            }
        }

        let dims = try VideoDimensions(width: w, height: h)
        switch format.lowercased() {
        case "pgm":
            let header = Data("P5\n\(w) \(h)\n255\n".utf8)
            var gray = [UInt8](repeating: 0, count: w * h)
            try RawPixelPipeline.convertFrame(
                src: rgbaBytes.span, srcFormat: .rgba, srcDims: dims, dst: &gray, dstFormat: .gray,
                dstDims: dims)
            return header + Data(gray)
        case "pam":
            let header = Data(
                "P7\nWIDTH \(w)\nHEIGHT \(h)\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n".utf8)
            return header + Data(rgbaBytes)
        default:  // ppm
            let header = Data("P6\n\(w) \(h)\n255\n".utf8)
            var rgb = [UInt8](repeating: 0, count: w * h * 3)
            try RawPixelPipeline.convertFrame(
                src: rgbaBytes.span, srcFormat: .rgba, srcDims: dims, dst: &rgb, dstFormat: .rgb24,
                dstDims: dims)
            return header + Data(rgb)
        }
    }
}

public enum ImageFormatPipeline {
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "tiff", "tif", "heic", "bmp", "gif", "webp",
        "ppm", "pgm", "pam", "pbm", "qoi", "tga", "targa", "ff", "farbfeld", "pfm",
        "hdr", "phm", "xbm", "wbmp", "alias_pix", "pix", "sgi", "rgb", "pcx", "image2",
        "jp2", "j2k", "jpeg2000", "exr", "apng", "jxl", "jpegxl", "psd", "dds", "astc",
        "ico", "pict", "pct", "qdraw", "ras", "sun", "sunrast", "xwd", "xpm", "dpx", "pgmyuv",
        "bmp_pipe", "gif_pipe", "jpeg_pipe", "png_pipe", "tiff_pipe", "webp_pipe",
        "ppm_pipe", "pgm_pipe", "pam_pipe", "pgmyuv_pipe", "pbm_pipe", "pfm_pipe", "phm_pipe",
        "qoi_pipe", "hdr_pipe", "sgi_pipe", "pcx_pipe", "xbm_pipe", "wbmp_pipe",
        "j2k_pipe", "exr_pipe", "jpegxl_pipe", "psd_pipe", "dds_pipe", "qdraw_pipe", "rw2_pipe",
        "sunrast_pipe", "xwd_pipe", "xpm_pipe", "dpx_pipe",
        "fits", "fit", "vbn", "vbn_pipe", "ktx", "xface", "avif",
        "jls", "jpegls", "jpegls_pipe", "a64",
    ]

    public static func decodeImageFramesBGRA(url: URL) throws -> [vImage.PixelBuffer<
        vImage.Interleaved8x4
    >] {
        let ext = url.pathExtension.lowercased()
        if ["ppm", "pgm", "pam"].contains(ext) {
            return [try NetpbmImage.decodeBGRA(url: url)]
        }
        if ext == "qoi" {
            let img = try V08Formats.decodeQOI(try Data(contentsOf: url))
            var rgba = [UInt8](repeating: 255, count: img.width * img.height * 4)
            if img.channels == 4 {
                rgba = img.pixels
            } else {
                for i in 0..<(img.width * img.height) {
                    rgba[i * 4 + 0] = img.pixels[i * 3 + 0]
                    rgba[i * 4 + 1] = img.pixels[i * 3 + 1]
                    rgba[i * 4 + 2] = img.pixels[i * 3 + 2]
                    rgba[i * 4 + 3] = 255
                }
            }
            return [VideoFilterProcessor.makeBGRAFromPackedRGBA(rgba, width: img.width, height: img.height)]
        }
        if let decoded = try? decodePureSwiftImageIfSupported(url: url, ext: ext) {
            return [
                VideoFilterProcessor.makeBGRAFromPackedRGBA(decoded.rgba, width: decoded.width, height: decoded.height)
            ]
        }
        if ext == "ff" || ext == "farbfeld" {
            let img = try V09Formats.decodeFarbfeld(try Data(contentsOf: url))
            let rgba = img.rgba16.map { UInt8($0 >> 8) }
            return [VideoFilterProcessor.makeBGRAFromPackedRGBA(rgba, width: img.width, height: img.height)]
        }
        if let decoded = try? decodePureSwiftImageIfSupported(url: url, ext: ext) {
            return [
                VideoFilterProcessor.makeBGRAFromPackedRGBA(decoded.rgba, width: decoded.width, height: decoded.height)
            ]
        }
        if ext == "pfm" {
            let img = try V10Formats.decodePFM(try Data(contentsOf: url))
            var rgba = [UInt8](repeating: 255, count: img.width * img.height * 4)
            for i in 0..<(img.width * img.height) {
                if img.isColor {
                    rgba[i * 4 + 0] = UInt8(max(0, min(255, Int((img.pixels[i * 3 + 0] * 255.0).rounded()))))
                    rgba[i * 4 + 1] = UInt8(max(0, min(255, Int((img.pixels[i * 3 + 1] * 255.0).rounded()))))
                    rgba[i * 4 + 2] = UInt8(max(0, min(255, Int((img.pixels[i * 3 + 2] * 255.0).rounded()))))
                } else {
                    let g = UInt8(max(0, min(255, Int((img.pixels[i] * 255.0).rounded()))))
                    rgba[i * 4 + 0] = g
                    rgba[i * 4 + 1] = g
                    rgba[i * 4 + 2] = g
                }
            }
            return [VideoFilterProcessor.makeBGRAFromPackedRGBA(rgba, width: img.width, height: img.height)]
        }
        if let decoded = try? decodePureSwiftImageIfSupported(url: url, ext: ext) {
            return [
                VideoFilterProcessor.makeBGRAFromPackedRGBA(decoded.rgba, width: decoded.width, height: decoded.height)
            ]
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw FFmpegError.inputNotFound(url.path(percentEncoded: false))
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            throw FFmpegError.mediaFailure("No image frames found in \(url.lastPathComponent)")
        }

        var frames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        frames.reserveCapacity(count)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard
            var cgFormat = vImage_CGImageFormat(
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                colorSpace: colorSpace,
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                        | CGBitmapInfo.byteOrder32Little.rawValue)
            )
        else {
            throw FFmpegError.mediaFailure(
                "Failed to construct vImage_CGImageFormat for \(url.lastPathComponent).")
        }

        for i in 0..<count {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            let pb = try vImage.PixelBuffer<vImage.Interleaved8x4>(
                cgImage: cgImage,
                cgImageFormat: &cgFormat
            )
            frames.append(VideoFilterProcessor.unpremultiply(pb))
        }
        return frames
    }

    private static func decodePureSwiftImageIfSupported(
        url: URL, ext: String
    ) throws -> ImageDecoders.DecodedImage? {
        switch ext {
        case "tga", "targa":
            return try ImageDecoders.decodeTGA(try Data(contentsOf: url))
        case "pbm":
            return try ImageDecoders.decodePBM(try Data(contentsOf: url))
        case "hdr":
            return try ImageDecoders.decodeRadianceHDRToRGBA(try Data(contentsOf: url))
        case "phm":
            return try ImageDecoders.decodePHMToRGBA(try Data(contentsOf: url))
        case "xbm":
            return try ImageDecoders.decodeXBM(try Data(contentsOf: url))
        case "wbmp":
            return try ImageDecoders.decodeWBMP(try Data(contentsOf: url))
        case "alias_pix", "pix":
            return try ImageDecoders.decodeAliasPIX(try Data(contentsOf: url))
        case "sgi", "rgb":
            return try ImageDecoders.decodeSGI(try Data(contentsOf: url))
        case "pcx":
            return try ImageDecoders.decodePCX(try Data(contentsOf: url))
        case "ras", "sun", "sunrast":
            return try V17AppleFrameworkCodecs.decodeSunRaster(try Data(contentsOf: url))
        case "xwd":
            return try V17AppleFrameworkCodecs.decodeXWD(try Data(contentsOf: url))
        case "xpm":
            return try V17AppleFrameworkCodecs.decodeXPM(try Data(contentsOf: url))
        case "dpx":
            return try V17AppleFrameworkCodecs.decodeDPX(try Data(contentsOf: url))
        case "pgmyuv":
            return try V17AppleFrameworkCodecs.decodePGMYUV(try Data(contentsOf: url))
        case "fits", "fit":
            let r = try V18FormatsAndContainers.decodeFITS(try Data(contentsOf: url))
            var rgba = [UInt8](repeating: 255, count: r.width * r.height * 4)
            for i in 0..<(r.width * r.height) {
                rgba[i * 4 + 0] = r.bgra[i * 4 + 2]
                rgba[i * 4 + 1] = r.bgra[i * 4 + 1]
                rgba[i * 4 + 2] = r.bgra[i * 4 + 0]
                rgba[i * 4 + 3] = r.bgra[i * 4 + 3]
            }
            return ImageDecoders.DecodedImage(width: r.width, height: r.height, rgba: rgba)
        case "vbn":
            let r = try V18Codecs.decodeVBN(try Data(contentsOf: url))
            var rgba = [UInt8](repeating: 255, count: r.width * r.height * 4)
            for i in 0..<(r.width * r.height) {
                rgba[i * 4 + 0] = r.bgra[i * 4 + 2]
                rgba[i * 4 + 1] = r.bgra[i * 4 + 1]
                rgba[i * 4 + 2] = r.bgra[i * 4 + 0]
                rgba[i * 4 + 3] = r.bgra[i * 4 + 3]
            }
            return ImageDecoders.DecodedImage(width: r.width, height: r.height, rgba: rgba)
        case "ktx":
            let r = try V18FormatsAndContainers.decodeKTX(try Data(contentsOf: url))
            var rgba = [UInt8](repeating: 255, count: r.width * r.height * 4)
            for i in 0..<(r.width * r.height) {
                rgba[i * 4 + 0] = r.bgra[i * 4 + 2]
                rgba[i * 4 + 1] = r.bgra[i * 4 + 1]
                rgba[i * 4 + 2] = r.bgra[i * 4 + 0]
                rgba[i * 4 + 3] = r.bgra[i * 4 + 3]
            }
            return ImageDecoders.DecodedImage(width: r.width, height: r.height, rgba: rgba)
        case "xface":
            let r = V18Codecs.decodeXFace(try Data(contentsOf: url))
            var rgba = [UInt8](repeating: 255, count: r.width * r.height * 4)
            for i in 0..<(r.width * r.height) {
                rgba[i * 4 + 0] = r.bgra[i * 4 + 2]
                rgba[i * 4 + 1] = r.bgra[i * 4 + 1]
                rgba[i * 4 + 2] = r.bgra[i * 4 + 0]
                rgba[i * 4 + 3] = r.bgra[i * 4 + 3]
            }
            return ImageDecoders.DecodedImage(width: r.width, height: r.height, rgba: rgba)
        case "jls", "jpegls":
            let r = try V19VideoCodecs.decodeJPEGLS(try Data(contentsOf: url))
            var rgba = [UInt8](repeating: 255, count: r.width * r.height * 4)
            for i in 0..<(r.width * r.height) {
                rgba[i * 4 + 0] = r.bgra[i * 4 + 2]
                rgba[i * 4 + 1] = r.bgra[i * 4 + 1]
                rgba[i * 4 + 2] = r.bgra[i * 4 + 0]
                rgba[i * 4 + 3] = r.bgra[i * 4 + 3]
            }
            return ImageDecoders.DecodedImage(width: r.width, height: r.height, rgba: rgba)
        default:
            return nil
        }
    }

    public static func encodeAnimatedGIF(
        framesBGRA: [vImage.PixelBuffer<vImage.Interleaved8x4>],
        fps: Double
    ) throws -> Data {
        guard !framesBGRA.isEmpty else {
            throw FFmpegError.mediaFailure("Cannot encode empty GIF.")
        }
        let out = NSMutableData()
        guard
            let dest = CGImageDestinationCreateWithData(
                out, UTType.gif.identifier as CFString, framesBGRA.count, nil)
        else {
            throw FFmpegError.mediaFailure("ImageIO could not initialize GIF encoder.")
        }

        let fileProps =
            [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(dest, fileProps)

        let delay = max(0.02, 1.0 / max(1.0, fps))
        let frameProps =
            [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard
            let cgFormat = vImage_CGImageFormat(
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                colorSpace: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
            )
        else {
            throw FFmpegError.mediaFailure("Failed to construct vImage_CGImageFormat for GIF export.")
        }

        for frame in framesBGRA {
            let rgba = vImage.PixelBuffer<vImage.Interleaved8x4>(width: frame.width, height: frame.height)
            frame.permuteChannels(to: (2, 1, 0, 3), destination: rgba)
            if let cg = rgba.makeCGImage(cgImageFormat: cgFormat) {
                CGImageDestinationAddImage(dest, cg, frameProps)
            }
        }
        guard CGImageDestinationFinalize(dest) else {
            throw FFmpegError.mediaFailure("ImageIO failed to finalize animated GIF.")
        }
        return out as Data
    }

    public static func resolveSequenceInputs(pattern: String, startNumber: Int? = nil) -> [URL] {
        let resolvedPattern =
            pattern.hasPrefix("file://")
            ? RemuxPipeline.makeAssetURL(from: pattern).path(percentEncoded: false)
            : pattern
        guard resolvedPattern.contains("%") else {
            return [RemuxPipeline.makeAssetURL(from: resolvedPattern)]
        }

        let start = startNumber ?? 0
        var urls: [URL] = []
        var foundFirst = false
        for idx in start..<(start + 1_000_000) {
            let candidate = formatSequencePath(pattern: resolvedPattern, index: idx)
            if FileManager.default.fileExists(atPath: candidate) {
                urls.append(RemuxPipeline.makeAssetURL(from: candidate))
                foundFirst = true
            } else if foundFirst {
                break
            } else if startNumber != nil || idx >= 10 {
                break
            }
        }
        return urls
    }

    public static func runImageInputPipeline(job: TranscodeJob) async throws {
        let startNum = job.inputs.first?.startNumber
        let inputURLs = resolveSequenceInputs(pattern: job.inputPath, startNumber: startNum)
        guard !inputURLs.isEmpty else {
            throw FFmpegError.inputNotFound(job.inputPath)
        }
        var allFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        let forcedPipeFmt = job.inputFormat?.lowercased()
        for url in inputURLs {
            if let pf = forcedPipeFmt, V17AppleFrameworkCodecs.pipeFormatNames.contains(pf) {
                let raw = try Data(contentsOf: url)
                allFrames.append(contentsOf: try V17AppleFrameworkCodecs.decodePipeFramesBGRA(data: raw, format: pf))
            } else {
                allFrames.append(contentsOf: try decodeImageFramesBGRA(url: url))
            }
            if let maxF = job.maxVideoFrames, allFrames.count >= maxF {
                allFrames = Array(allFrames.prefix(maxF))
                break
            }
        }
        guard !allFrames.isEmpty else {
            throw FFmpegError.mediaFailure("No image frames decoded.")
        }

        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)
        let fps = processor.targetFPS(defaultFPS: job.outputFrameRate ?? job.inputFrameRate) ?? 25.0
        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()

        // Image / GIF / sequence output
        if imageExtensions.contains(outExt) {
            let limit = min(allFrames.count, job.maxVideoFrames ?? allFrames.count)
            if outExt == "gif" && limit > 1 && !job.outputPath.contains("%") {
                let processed = (0..<limit).map { idx in
                    processor.processBuffer(allFrames[idx], timeSeconds: Double(idx) / fps, frameIndex: idx)
                }
                let data = try encodeAnimatedGIF(framesBGRA: processed, fps: fps)
                try await writeOutputData(data, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
            if outExt == "apng" && !job.outputPath.contains("%") {
                let processed = (0..<limit).map { idx in
                    processor.processBuffer(allFrames[idx], timeSeconds: Double(idx) / fps, frameIndex: idx)
                }
                let data = try V17AppleFrameworkCodecs.encodeAPNG(framesBGRA: processed, fps: fps)
                try await writeOutputData(data, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
            if job.outputPath.contains("%") {
                for idx in 0..<limit {
                    let processed = processor.processBuffer(
                        allFrames[idx], timeSeconds: Double(idx) / fps, frameIndex: idx)
                    let data = try processor.encodeImage(from: processed, formatExtension: outExt)
                    let framePath = formatSequencePath(pattern: job.outputPath, index: idx + 1)
                    try await writeOutputData(data, to: framePath, overwrite: job.overwriteExisting)
                }
                return
            }
            let processed = processor.processBuffer(allFrames[0], timeSeconds: 0, frameIndex: 0)
            let data = try processor.encodeImage(from: processed, formatExtension: outExt)
            try await writeOutputData(data, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        if outExt == "rawvideo" {
            let outFormat = job.outputPixelFormat ?? .rgba
            let firstProcessed = processor.processBuffer(allFrames[0], timeSeconds: 0, frameIndex: 0)
            let dims = try VideoDimensions(width: firstProcessed.width, height: firstProcessed.height)
            var bgraBytes = [UInt8](repeating: 0, count: dims.width * dims.height * 4)
            var outBytes = [UInt8](
                repeating: 0, count: outFormat.frameByteCount(width: dims.width, height: dims.height))
            var combined = Data()
            for (idx, frame) in allFrames.enumerated() {
                if let maxF = job.maxVideoFrames, idx >= maxF { break }
                let proc = processor.processBuffer(frame, timeSeconds: Double(idx) / fps, frameIndex: idx)
                let rowBytes = dims.width * 4
                proc.withUnsafeVImageBuffer { srcBuf in
                    bgraBytes.withUnsafeMutableBytes { dstRaw in
                        guard let sBase = srcBuf.data, let dBase = dstRaw.baseAddress else { return }
                        for y in 0..<dims.height {
                            memcpy(
                                dBase.advanced(by: y * rowBytes), sBase.advanced(by: y * srcBuf.rowBytes), rowBytes)
                        }
                    }
                }
                try RawPixelPipeline.convertFrame(
                    src: bgraBytes.span, srcFormat: .bgra, srcDims: dims, dst: &outBytes,
                    dstFormat: outFormat, dstDims: dims)
                combined.append(contentsOf: outBytes)
            }
            try await writeOutputData(combined, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        // Image / sequence -> MP4 / MOV container
        guard
            let destination = try OutputStaging.prepareDestination(
                path: job.outputPath,
                overwrite: job.overwriteExisting,
                allowPipe: false
            )
        else {
            throw FFmpegError.outputCancelledExisting(job.outputPath)
        }
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        let firstProcessed = processor.processBuffer(allFrames[0], timeSeconds: 0, frameIndex: 0)
        let outDims = try VideoDimensions(width: firstProcessed.width, height: firstProcessed.height)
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
        let repeatFrames =
            (allFrames.count == 1 && job.durationSeconds != nil)
            ? max(1, Int(((job.durationSeconds ?? 1.0) * fps).rounded()))
            : allFrames.count

        try await OutputStaging.stageAndPublish(to: destination, overwrite: job.overwriteExisting) {
            staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            writer.shouldOptimizeForNetworkUse = !job.fragmentedMP4
            if job.fragmentedMP4 {
                writer.movieFragmentInterval = CMTime(seconds: 2.0, preferredTimescale: 600)
            }
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            let pbAttrs = MediaWriterConfig.buildPixelBufferAttributes(
                width: outDims.width, height: outDims.height, allowIOSurface: true)
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: pbAttrs)
            try writer.start()
            writer.startSession(atSourceTime: .zero)

            let timescale: Int32 = 60_000
            let step = Int64((Double(timescale) / fps).rounded())
            for idx in 0..<repeatFrames {
                if let maxF = job.maxVideoFrames, idx >= maxF { break }
                let src = allFrames[min(idx, allFrames.count - 1)]
                let proc = processor.processBuffer(src, timeSeconds: Double(idx) / fps, frameIndex: idx)
                let mutablePB = try MediaWriterConfig.buildMutablePixelBuffer(
                    width: outDims.width, height: outDims.height)
                mutablePB.withUnsafeBuffer { dstBuf in
                    processor.render(proc, into: dstBuf)
                }
                let ro = CVReadOnlyPixelBuffer(mutablePB)
                try await receiver.append(ro, with: CMTime(value: Int64(idx) * step, timescale: timescale))
            }
            receiver.finish()
            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error
                    ?? FFmpegError.mediaFailure("AVAssetWriter failed encoding image sequence.")
            }
        }
    }

    private static func writeOutputData(_ data: Data, to path: String, overwrite: Bool?) async throws {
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
}
