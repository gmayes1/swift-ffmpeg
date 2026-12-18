import Accelerate
import AudioToolbox
import CoreGraphics
import Foundation
import ImageIO

/// SwiftFFmpeg v1.7 — Apple-framework native codecs (`ImageIO` & `AudioToolbox`),
/// pure-Swift image codecs (`sunrast`, `xwd`, `xpm`, `dpx`, `pgmyuv`),
/// multi-frame `*_pipe` image sequence demuxing, and planar/broadcast PCM codecs.
public enum V17AppleFrameworkCodecs {

    // MARK: - 1. Apple ImageIO Native Codecs (JPEG2000, OpenEXR, APNG, JPEG XL, PSD, DDS, ASTC, ICO, QDraw)

    public static func utiForImageExtension(_ ext: String) -> String? {
        switch ext.lowercased() {
        case "jp2", "j2k", "j2c", "jpeg2000", "j2k_pipe": return "public.jpeg-2000"
        case "exr", "exr_pipe": return "com.ilm.openexr-image"
        case "apng": return "public.png"
        case "jxl", "jpegxl", "jpegxl_pipe": return "public.jpeg-xl"
        case "psd", "psd_pipe": return "com.adobe.photoshop-image"
        case "dds", "dds_pipe": return "com.microsoft.dds"
        case "astc": return "org.khronos.astc"
        case "ico": return "com.microsoft.ico"
        case "pict", "pct", "qdraw", "qdraw_pipe": return "com.apple.pict"
        case "rw2", "rw2_pipe": return "com.panasonic.rw2-raw-image"
        default: return nil
        }
    }

    public static func encodeWithImageIO(
        bgra: vImage.PixelBuffer<vImage.Interleaved8x4>,
        typeIdentifier: String,
        quality: Double = 0.92
    ) throws -> Data {
        let rgba = vImage.PixelBuffer<vImage.Interleaved8x4>(width: bgra.width, height: bgra.height)
        bgra.permuteChannels(to: (2, 1, 0, 3), destination: rgba)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard
            let cgFormat = vImage_CGImageFormat(
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                colorSpace: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
            ),
            let cgImage = rgba.makeCGImage(cgImageFormat: cgFormat)
        else {
            throw FFmpegError.mediaFailure("Failed to create CGImage for ImageIO encode (\(typeIdentifier)).")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, typeIdentifier as CFString, 1, nil) else {
            throw FFmpegError.unsupportedCodec("ImageIO encoder unavailable for \(typeIdentifier)")
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw FFmpegError.mediaFailure("ImageIO failed to finalize \(typeIdentifier) output.")
        }
        return out as Data
    }

    /// Encodes a sequence of BGRA frames as an Animated PNG (APNG) using native macOS `ImageIO`.
    public static func encodeAPNG(
        framesBGRA: [vImage.PixelBuffer<vImage.Interleaved8x4>],
        fps: Double
    ) throws -> Data {
        guard !framesBGRA.isEmpty else {
            throw FFmpegError.mediaFailure("Cannot encode empty APNG.")
        }
        let out = NSMutableData()
        guard
            let dest = CGImageDestinationCreateWithData(
                out, "public.png" as CFString, framesBGRA.count, nil)
        else {
            throw FFmpegError.mediaFailure("ImageIO could not initialize APNG encoder.")
        }
        let fileProps: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        let delay = max(0.01, 1.0 / max(1.0, fps))
        let frameProps: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGUnclampedDelayTime: delay]
        ]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard
            let cgFormat = vImage_CGImageFormat(
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                colorSpace: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
            )
        else {
            throw FFmpegError.mediaFailure("Failed to construct vImage_CGImageFormat for APNG.")
        }
        for frame in framesBGRA {
            let rgba = vImage.PixelBuffer<vImage.Interleaved8x4>(width: frame.width, height: frame.height)
            frame.permuteChannels(to: (2, 1, 0, 3), destination: rgba)
            if let cg = rgba.makeCGImage(cgImageFormat: cgFormat) {
                CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(dest) else {
            throw FFmpegError.mediaFailure("ImageIO failed to finalize APNG.")
        }
        return out as Data
    }

    public static func decodeImageIOData(_ data: Data) throws -> [vImage.PixelBuffer<vImage.Interleaved8x4>] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw FFmpegError.mediaFailure("ImageIO could not create image source from data.")
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            throw FFmpegError.mediaFailure("No image frames decoded by ImageIO.")
        }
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
            throw FFmpegError.mediaFailure("Failed to construct vImage_CGImageFormat.")
        }
        var frames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            let pb = try vImage.PixelBuffer<vImage.Interleaved8x4>(cgImage: cg, cgImageFormat: &cgFormat)
            frames.append(VideoFilterProcessor.unpremultiply(pb))
        }
        guard !frames.isEmpty else {
            throw FFmpegError.mediaFailure("ImageIO decoded zero frames.")
        }
        return frames
    }

    // MARK: - 2. Pure-Swift Bit-Exact Image Codecs (Sun Raster, XWD, XPM, DPX, PGMYUV)

    private static func readU16BE(_ b: [UInt8], _ o: Int) -> UInt16 {
        (UInt16(b[o]) << 8) | UInt16(b[o + 1])
    }

    private static func readU32BE(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }

    private static func readU32LE(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    private static func appendU32BE(_ data: inout Data, _ v: UInt32) {
        data.append(contentsOf: [
            UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF),
        ])
    }

    private static func appendU16BE(_ data: inout Data, _ v: UInt16) {
        data.append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    }

    // 2a. Sun Rasterfile (sunrast, .ras / .sun)

    public static func encodeSunRaster(rgba: [UInt8], width: Int, height: Int) -> Data {
        let rowStride = (width * 3 + 1) & ~1
        let dataLen = rowStride * height
        var out = Data(capacity: 32 + dataLen)
        appendU32BE(&out, 0x59A6_6A95)  // RAS_MAGIC
        appendU32BE(&out, UInt32(width))
        appendU32BE(&out, UInt32(height))
        appendU32BE(&out, 24)  // depth
        appendU32BE(&out, UInt32(dataLen))
        appendU32BE(&out, 3)  // RT_FORMAT_RGB (RGB order)
        appendU32BE(&out, 0)  // RMT_NONE
        appendU32BE(&out, 0)  // map length
        let pad = rowStride - width * 3
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                out.append(rgba[o])
                out.append(rgba[o + 1])
                out.append(rgba[o + 2])
            }
            if pad > 0 { out.append(0) }
        }
        return out
    }

    public static func decodeSunRaster(_ data: Data) throws -> ImageDecoders.DecodedImage {
        let b = Array(data)
        guard b.count >= 32, readU32BE(b, 0) == 0x59A6_6A95 else {
            throw FFmpegError.mediaFailure("Invalid Sun Rasterfile header.")
        }
        let width = Int(readU32BE(b, 4))
        let height = Int(readU32BE(b, 8))
        let depth = Int(readU32BE(b, 12))
        let type = readU32BE(b, 20)  // 0=old, 1=standard(BGR), 2=RLE, 3=RGB
        let mapType = readU32BE(b, 24)
        let mapLen = Int(readU32BE(b, 28))
        guard width > 0, height > 0, width <= 32768, height <= 32768 else {
            throw FFmpegError.mediaFailure("Invalid Sun Rasterfile dimensions.")
        }
        guard 32 + mapLen <= b.count else {
            throw FFmpegError.mediaFailure("Truncated Sun Rasterfile palette.")
        }
        var palette: [(UInt8, UInt8, UInt8)] = []
        if mapType == 1 && mapLen >= 3 {
            let n = mapLen / 3
            palette.reserveCapacity(n)
            for i in 0..<n {
                palette.append((b[32 + i], b[32 + n + i], b[32 + 2 * n + i]))
            }
        }

        let rawPayload: [UInt8]
        if type == 2 {
            // RT_BYTE_ENCODED RLE (0x80 escape)
            var dec: [UInt8] = []
            var idx = 32 + mapLen
            while idx < b.count {
                let v = b[idx]
                idx += 1
                if v == 0x80 && idx < b.count {
                    let count = Int(b[idx])
                    idx += 1
                    if count == 0 {
                        dec.append(0x80)
                    } else if idx < b.count {
                        let rep = b[idx]
                        idx += 1
                        dec.append(contentsOf: repeatElement(rep, count: count + 1))
                    }
                } else {
                    dec.append(v)
                }
            }
            rawPayload = dec
        } else {
            rawPayload = Array(b[(32 + mapLen)...])
        }

        let bytesPerRowRaw: Int =
            switch depth {
            case 1: (width + 7) / 8
            case 8: width
            case 24: width * 3
            case 32: width * 4
            default: throw FFmpegError.unsupportedCodec("Sun Raster depth \(depth)")
            }
        let stride = (bytesPerRowRaw + 1) & ~1
        let isRGB = (type == 3)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)

        for y in 0..<height {
            let rowStart = y * stride
            for x in 0..<width {
                let dst = (y * width + x) * 4
                switch depth {
                case 1:
                    let bi = rowStart + (x >> 3)
                    guard bi < rawPayload.count else { continue }
                    let bit = (rawPayload[bi] >> (7 - (x & 7))) & 1
                    let v: UInt8 = bit == 0 ? 255 : 0
                    rgba[dst] = v
                    rgba[dst + 1] = v
                    rgba[dst + 2] = v
                case 8:
                    let bi = rowStart + x
                    guard bi < rawPayload.count else { continue }
                    let idx = Int(rawPayload[bi])
                    if idx < palette.count {
                        let (r, g, bl) = palette[idx]
                        rgba[dst] = r
                        rgba[dst + 1] = g
                        rgba[dst + 2] = bl
                    } else {
                        rgba[dst] = rawPayload[bi]
                        rgba[dst + 1] = rawPayload[bi]
                        rgba[dst + 2] = rawPayload[bi]
                    }
                case 24:
                    let bi = rowStart + x * 3
                    guard bi + 2 < rawPayload.count else { continue }
                    if isRGB {
                        rgba[dst] = rawPayload[bi]
                        rgba[dst + 1] = rawPayload[bi + 1]
                        rgba[dst + 2] = rawPayload[bi + 2]
                    } else {
                        rgba[dst] = rawPayload[bi + 2]
                        rgba[dst + 1] = rawPayload[bi + 1]
                        rgba[dst + 2] = rawPayload[bi]
                    }
                case 32:
                    let bi = rowStart + x * 4
                    guard bi + 3 < rawPayload.count else { continue }
                    if isRGB {
                        rgba[dst] = rawPayload[bi + 1]
                        rgba[dst + 1] = rawPayload[bi + 2]
                        rgba[dst + 2] = rawPayload[bi + 3]
                        rgba[dst + 3] = 255
                    } else {
                        rgba[dst] = rawPayload[bi + 3]
                        rgba[dst + 1] = rawPayload[bi + 2]
                        rgba[dst + 2] = rawPayload[bi + 1]
                        rgba[dst + 3] = 255
                    }
                default: break
                }
            }
        }
        return ImageDecoders.DecodedImage(width: width, height: height, rgba: rgba)
    }

    // 2b. X Window Dump (xwd, XWDv7)

    public static func encodeXWD(rgba: [UInt8], width: Int, height: Int) -> Data {
        let headerSize: UInt32 = 100
        let bpp: UInt32 = 32
        let bpl = UInt32(width * 4)
        var out = Data(capacity: Int(headerSize) + width * height * 4)
        appendU32BE(&out, headerSize)  // 0: header_size
        appendU32BE(&out, 7)  // 4: file_version = XWD_FILE_VERSION (7)
        appendU32BE(&out, 2)  // 8: pixmap_format = ZPixmap (2)
        appendU32BE(&out, 24)  // 12: pixmap_depth = 24
        appendU32BE(&out, UInt32(width))  // 16: pixmap_width
        appendU32BE(&out, UInt32(height))  // 20: pixmap_height
        appendU32BE(&out, 0)  // 24: xoffset
        appendU32BE(&out, 1)  // 28: byte_order (MSBFirst = 1)
        appendU32BE(&out, 32)  // 32: bitmap_unit
        appendU32BE(&out, 1)  // 36: bitmap_bit_order
        appendU32BE(&out, 32)  // 40: bitmap_pad
        appendU32BE(&out, bpp)  // 44: bits_per_pixel
        appendU32BE(&out, bpl)  // 48: bytes_per_line
        appendU32BE(&out, 4)  // 52: visual_class = TrueColor (4)
        appendU32BE(&out, 0x00FF_0000)  // 56: red_mask
        appendU32BE(&out, 0x0000_FF00)  // 60: green_mask
        appendU32BE(&out, 0x0000_00FF)  // 64: blue_mask
        appendU32BE(&out, 8)  // 68: bits_per_rgb
        appendU32BE(&out, 0)  // 72: colormap_entries
        appendU32BE(&out, 0)  // 76: ncolors
        appendU32BE(&out, UInt32(width))  // 80: window_width
        appendU32BE(&out, UInt32(height))  // 84: window_height
        appendU32BE(&out, 0)  // 88: window_x
        appendU32BE(&out, 0)  // 92: window_y
        appendU32BE(&out, 0)  // 96: window_bdrwidth
        // 0x00RRGGBB in MSBFirst -> [0xFF, R, G, B]
        for i in 0..<(width * height) {
            let o = i * 4
            out.append(rgba[o + 3])
            out.append(rgba[o])
            out.append(rgba[o + 1])
            out.append(rgba[o + 2])
        }
        return out
    }

    public static func decodeXWD(_ data: Data) throws -> ImageDecoders.DecodedImage {
        let b = Array(data)
        guard b.count >= 100 else {
            throw FFmpegError.mediaFailure("XWD data shorter than 100-byte header.")
        }
        let headerSize = Int(readU32BE(b, 0))
        let version = readU32BE(b, 4)
        guard version == 7, headerSize >= 100, headerSize <= b.count else {
            throw FFmpegError.mediaFailure("Invalid XWDv7 header.")
        }
        let width = Int(readU32BE(b, 16))
        let height = Int(readU32BE(b, 20))
        let byteOrder = readU32BE(b, 28)  // 0=LSBFirst, 1=MSBFirst
        let bpp = Int(readU32BE(b, 44))
        let bpl = Int(readU32BE(b, 48))
        let redMask = readU32BE(b, 56)
        let greenMask = readU32BE(b, 60)
        let blueMask = readU32BE(b, 64)
        let ncolors = Int(readU32BE(b, 76))
        guard width > 0, height > 0, width <= 32768, height <= 32768 else {
            throw FFmpegError.mediaFailure("Invalid XWD dimensions.")
        }
        let pixOffset = headerSize + ncolors * 12
        guard pixOffset <= b.count else {
            throw FFmpegError.mediaFailure("Truncated XWD colormap.")
        }

        // Parse optional colormap (12 bytes per XWDColor: pixel(4), r(2), g(2), b(2), flags(1), pad(1))
        var cmap: [(UInt8, UInt8, UInt8)] = []
        if ncolors > 0 {
            cmap.reserveCapacity(ncolors)
            for i in 0..<ncolors {
                let co = headerSize + i * 12
                let r = UInt8(readU16BE(b, co + 4) >> 8)
                let g = UInt8(readU16BE(b, co + 6) >> 8)
                let bl = UInt8(readU16BE(b, co + 8) >> 8)
                cmap.append((r, g, bl))
            }
        }

        let rShift = redMask == 0 ? 16 : redMask.trailingZeroBitCount
        let gShift = greenMask == 0 ? 8 : greenMask.trailingZeroBitCount
        let bShift = blueMask == 0 ? 0 : blueMask.trailingZeroBitCount

        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let row = pixOffset + y * bpl
            for x in 0..<width {
                let dst = (y * width + x) * 4
                if bpp == 32 {
                    let o = row + x * 4
                    guard o + 3 < b.count else { continue }
                    let word = byteOrder == 0 ? readU32LE(b, o) : readU32BE(b, o)
                    rgba[dst] = UInt8((word >> rShift) & 0xFF)
                    rgba[dst + 1] = UInt8((word >> gShift) & 0xFF)
                    rgba[dst + 2] = UInt8((word >> bShift) & 0xFF)
                    rgba[dst + 3] = 255
                } else if bpp == 24 {
                    let o = row + x * 3
                    guard o + 2 < b.count else { continue }
                    if byteOrder == 0 {
                        rgba[dst] = b[o + 2]
                        rgba[dst + 1] = b[o + 1]
                        rgba[dst + 2] = b[o]
                    } else {
                        rgba[dst] = b[o]
                        rgba[dst + 1] = b[o + 1]
                        rgba[dst + 2] = b[o + 2]
                    }
                } else if bpp == 8 {
                    let o = row + x
                    guard o < b.count else { continue }
                    let idx = Int(b[o])
                    if idx < cmap.count {
                        rgba[dst] = cmap[idx].0
                        rgba[dst + 1] = cmap[idx].1
                        rgba[dst + 2] = cmap[idx].2
                    } else {
                        rgba[dst] = b[o]
                        rgba[dst + 1] = b[o]
                        rgba[dst + 2] = b[o]
                    }
                }
            }
        }
        return ImageDecoders.DecodedImage(width: width, height: height, rgba: rgba)
    }

    // 2c. X PixMap (xpm, ASCII C-string array)

    public static func decodeXPM(_ data: Data) throws -> ImageDecoders.DecodedImage {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw FFmpegError.mediaFailure("Invalid XPM text encoding.")
        }
        // Extract all double-quoted strings in order
        var strings: [String] = []
        var inQuote = false
        var current = ""
        for ch in text {
            if ch == "\"" {
                if inQuote {
                    strings.append(current)
                    current.removeAll(keepingCapacity: true)
                    inQuote = false
                } else {
                    inQuote = true
                }
            } else if inQuote {
                current.append(ch)
            }
        }
        guard let headerLine = strings.first else {
            throw FFmpegError.mediaFailure("XPM missing header string.")
        }
        let headerParts = headerLine.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard headerParts.count >= 4 else {
            throw FFmpegError.mediaFailure("XPM header must contain width, height, ncolors, cpp.")
        }
        let width = headerParts[0]
        let height = headerParts[1]
        let ncolors = headerParts[2]
        let cpp = headerParts[3]
        guard width > 0, height > 0, ncolors > 0, cpp > 0, strings.count >= 1 + ncolors + height else {
            throw FFmpegError.mediaFailure("Truncated XPM image.")
        }

        var palette: [String: (UInt8, UInt8, UInt8, UInt8)] = [:]
        palette.reserveCapacity(ncolors)
        for i in 0..<ncolors {
            let entry = strings[1 + i]
            guard entry.count >= cpp else { continue }
            let key = String(entry.prefix(cpp))
            let rest = entry.dropFirst(cpp).trimmingCharacters(in: .whitespaces)
            let tokens = rest.split(whereSeparator: \.isWhitespace).map(String.init)
            // Find color after "c" key (or fallback to last token)
            var colorToken = tokens.last ?? "#000000"
            if let cIdx = tokens.firstIndex(of: "c"), cIdx + 1 < tokens.count {
                colorToken = tokens[cIdx + 1]
            }
            palette[key] = parseXPMColor(colorToken)
        }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = strings[1 + ncolors + y]
            var idx = row.startIndex
            for x in 0..<width {
                guard let nextIdx = row.index(idx, offsetBy: cpp, limitedBy: row.endIndex) else { break }
                let sym = String(row[idx..<nextIdx])
                idx = nextIdx
                let (r, g, b, a) = palette[sym] ?? (0, 0, 0, 255)
                let o = (y * width + x) * 4
                rgba[o] = r
                rgba[o + 1] = g
                rgba[o + 2] = b
                rgba[o + 3] = a
            }
        }
        return ImageDecoders.DecodedImage(width: width, height: height, rgba: rgba)
    }

    private static func parseXPMColor(_ raw: String) -> (UInt8, UInt8, UInt8, UInt8) {
        let lower = raw.lowercased()
        if lower == "none" { return (0, 0, 0, 0) }
        if lower.hasPrefix("#") {
            let hex = String(lower.dropFirst())
            if hex.count == 6, let v = UInt32(hex, radix: 16) {
                return (UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF), 255)
            } else if hex.count == 12 {
                let r = UInt8(hex.prefix(2), radix: 16) ?? 0
                let g = UInt8(hex.dropFirst(4).prefix(2), radix: 16) ?? 0
                let b = UInt8(hex.dropFirst(8).prefix(2), radix: 16) ?? 0
                return (r, g, b, 255)
            }
        }
        switch lower {
        case "black": return (0, 0, 0, 255)
        case "white": return (255, 255, 255, 255)
        case "red": return (255, 0, 0, 255)
        case "green": return (0, 128, 0, 255)
        case "lime": return (0, 255, 0, 255)
        case "blue": return (0, 0, 255, 255)
        case "yellow": return (255, 255, 0, 255)
        case "cyan": return (0, 255, 255, 255)
        case "magenta": return (255, 0, 255, 255)
        case "gray", "grey": return (128, 128, 128, 255)
        default: return (0, 0, 0, 255)
        }
    }

    // 2d. SMPTE 268M DPX (Digital Picture Exchange, .dpx)

    public static func encodeDPX(rgba: [UInt8], width: Int, height: Int) -> Data {
        let headerSize = 1664  // Standard DPX file + image + orientation header
        let pixelBytes = width * height * 3
        let fileSize = headerSize + pixelBytes
        var buf = [UInt8](repeating: 0, count: fileSize)

        func putU32BE(_ off: Int, _ val: UInt32) {
            buf[off] = UInt8((val >> 24) & 0xFF)
            buf[off + 1] = UInt8((val >> 16) & 0xFF)
            buf[off + 2] = UInt8((val >> 8) & 0xFF)
            buf[off + 3] = UInt8(val & 0xFF)
        }
        func putU16BE(_ off: Int, _ val: UInt16) {
            buf[off] = UInt8((val >> 8) & 0xFF)
            buf[off + 1] = UInt8(val & 0xFF)
        }

        // Magic "SDPX" (big-endian)
        buf[0] = 0x53
        buf[1] = 0x44
        buf[2] = 0x50
        buf[3] = 0x58
        putU32BE(4, UInt32(headerSize))  // offset to image data
        let ver = Array("V1.0".utf8)
        for i in 0..<ver.count { buf[8 + i] = ver[i] }
        putU32BE(16, UInt32(fileSize))
        putU32BE(20, 1)  // ditto key (new)
        putU32BE(24, 1664)  // generic header length

        // Image Information Header (starts at offset 768)
        putU16BE(768, 0)  // orientation = L->R, T->B
        putU16BE(770, 1)  // number of image elements = 1
        putU32BE(772, UInt32(width))  // pixels per line
        putU32BE(776, UInt32(height))  // lines per image element

        // Image Element 0 (starts at offset 780)
        putU32BE(780, 0)  // data sign (unsigned)
        putU32BE(784, 0)  // ref low data
        putU32BE(788, 0)  // ref low qty
        putU32BE(792, 255)  // ref high data
        putU32BE(796, Float(1.0).bitPattern)
        buf[800] = 50  // descriptor = RGB (50)
        buf[801] = 2  // transfer = linear
        buf[802] = 2  // colorimetric = linear
        buf[803] = 8  // bit size = 8
        putU16BE(804, 0)  // packing = packed (0)
        putU16BE(806, 0)  // encoding = none (0)
        putU32BE(808, UInt32(headerSize))  // data offset

        var dst = headerSize
        for i in 0..<(width * height) {
            let o = i * 4
            buf[dst] = rgba[o]
            buf[dst + 1] = rgba[o + 1]
            buf[dst + 2] = rgba[o + 2]
            dst += 3
        }
        return Data(buf)
    }

    public static func decodeDPX(_ data: Data) throws -> ImageDecoders.DecodedImage {
        let b = Array(data)
        guard b.count >= 820 else {
            throw FFmpegError.mediaFailure("DPX file too short.")
        }
        let isBE: Bool
        if b[0] == 0x53 && b[1] == 0x44 && b[2] == 0x50 && b[3] == 0x58 {
            isBE = true  // "SDPX"
        } else if b[0] == 0x58 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x53 {
            isBE = false  // "XPDS"
        } else {
            throw FFmpegError.mediaFailure("Invalid DPX magic.")
        }
        func u32(_ off: Int) -> UInt32 { isBE ? readU32BE(b, off) : readU32LE(b, off) }
        func u16(_ off: Int) -> UInt16 {
            isBE ? readU16BE(b, off) : (UInt16(b[off]) | (UInt16(b[off + 1]) << 8))
        }

        let offset = Int(u32(4))
        let width = Int(u32(772))
        let height = Int(u32(776))
        let descriptor = b[800]  // 6=luma, 50=RGB, 51=RGBA, 52=ABGR
        let bitDepth = Int(b[803])
        let packing = Int(u16(804))
        let elemOffset = Int(u32(808))
        let dataOffset = elemOffset > 0 && elemOffset < b.count ? elemOffset : offset
        guard width > 0, height > 0, width <= 32768, height <= 32768, dataOffset < b.count else {
            throw FFmpegError.mediaFailure("Invalid DPX dimensions or offset.")
        }

        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let numComponents: Int =
            switch descriptor {
            case 6: 1
            case 51, 52: 4
            default: 3
            }

        if bitDepth == 8 {
            var src = dataOffset
            for i in 0..<(width * height) {
                guard src + numComponents <= b.count else { break }
                let dst = i * 4
                switch descriptor {
                case 6:
                    let v = b[src]
                    rgba[dst] = v
                    rgba[dst + 1] = v
                    rgba[dst + 2] = v
                case 51:
                    rgba[dst] = b[src]
                    rgba[dst + 1] = b[src + 1]
                    rgba[dst + 2] = b[src + 2]
                    rgba[dst + 3] = b[src + 3]
                case 52:
                    rgba[dst + 3] = b[src]
                    rgba[dst + 2] = b[src + 1]
                    rgba[dst + 1] = b[src + 2]
                    rgba[dst] = b[src + 3]
                default:
                    rgba[dst] = b[src]
                    rgba[dst + 1] = b[src + 1]
                    rgba[dst + 2] = b[src + 2]
                }
                src += numComponents
            }
        } else if bitDepth == 10 && packing == 1 && numComponents == 3 {
            // 10-bit RGB filled to 32-bit word (Method A: R[31:22], G[21:12], B[11:2])
            var src = dataOffset
            for i in 0..<(width * height) {
                guard src + 4 <= b.count else { break }
                let w = u32(src)
                let dst = i * 4
                rgba[dst] = UInt8((w >> 24) & 0xFF)
                rgba[dst + 1] = UInt8((w >> 14) & 0xFF)
                rgba[dst + 2] = UInt8((w >> 4) & 0xFF)
                src += 4
            }
        } else if bitDepth == 16 {
            var src = dataOffset
            for i in 0..<(width * height) {
                guard src + numComponents * 2 <= b.count else { break }
                let dst = i * 4
                let c0 = UInt8(u16(src) >> 8)
                if numComponents == 1 {
                    rgba[dst] = c0
                    rgba[dst + 1] = c0
                    rgba[dst + 2] = c0
                } else {
                    rgba[dst] = c0
                    rgba[dst + 1] = UInt8(u16(src + 2) >> 8)
                    rgba[dst + 2] = UInt8(u16(src + 4) >> 8)
                    if numComponents == 4 {
                        rgba[dst + 3] = UInt8(u16(src + 6) >> 8)
                    }
                }
                src += numComponents * 2
            }
        } else {
            throw FFmpegError.unsupportedCodec("DPX bitDepth=\(bitDepth) packing=\(packing)")
        }
        return ImageDecoders.DecodedImage(width: width, height: height, rgba: rgba)
    }

    // 2e. PGMYUV (FFmpeg P5 planar YUV420p)

    public static func encodePGMYUV(rgba: [UInt8], width: Int, height: Int) throws -> Data {
        let evenW = width & ~1
        let evenH = height & ~1
        guard evenW > 0, evenH > 0 else {
            throw FFmpegError.invalidDimensions("\(width)x\(height)")
        }
        let dims = try VideoDimensions(width: evenW, height: evenH)
        var yuv = [UInt8](repeating: 0, count: evenW * evenH * 3 / 2)
        try RawPixelPipeline.convertFrame(
            src: rgba.span, srcFormat: .rgba, srcDims: dims, dst: &yuv, dstFormat: .yuv420p, dstDims: dims)
        let yPlaneSize = evenW * evenH
        let uvW = evenW / 2
        let uvH = evenH / 2
        // PGMYUV interleaves U and V horizontally on each chroma row: [U_row(uvW), V_row(uvW)]
        var out = Data("P5\n\(evenW) \(evenH * 3 / 2)\n255\n".utf8)
        out.append(contentsOf: yuv[0..<yPlaneSize])
        for row in 0..<uvH {
            let uStart = yPlaneSize + row * uvW
            let vStart = yPlaneSize + uvW * uvH + row * uvW
            out.append(contentsOf: yuv[uStart..<(uStart + uvW)])
            out.append(contentsOf: yuv[vStart..<(vStart + uvW)])
        }
        return out
    }

    public static func decodePGMYUV(_ data: Data) throws -> ImageDecoders.DecodedImage {
        let header = try NetpbmImage.parseHeader(data: data)
        guard header.magic == "P5", header.height % 3 == 0 else {
            throw FFmpegError.mediaFailure("Invalid PGMYUV header.")
        }
        let w = header.width
        let h = (header.height * 2) / 3
        let uvW = w / 2
        let uvH = h / 2
        let payload = Array(data.dropFirst(header.headerByteCount))
        guard payload.count >= w * header.height else {
            throw FFmpegError.incompletePixelData
        }
        let ySize = w * h
        var yuv = [UInt8](repeating: 128, count: ySize + uvW * uvH * 2)
        yuv.replaceSubrange(0..<ySize, with: payload[0..<ySize])
        for row in 0..<uvH {
            let srcRow = ySize + row * w
            let uDst = ySize + row * uvW
            let vDst = ySize + uvW * uvH + row * uvW
            yuv.replaceSubrange(uDst..<(uDst + uvW), with: payload[srcRow..<(srcRow + uvW)])
            yuv.replaceSubrange(vDst..<(vDst + uvW), with: payload[(srcRow + uvW)..<(srcRow + w)])
        }
        let dims = try VideoDimensions(width: w, height: h)
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        try RawPixelPipeline.convertFrame(
            src: yuv.span, srcFormat: .yuv420p, srcDims: dims, dst: &rgba, dstFormat: .rgba, dstDims: dims)
        return ImageDecoders.DecodedImage(width: w, height: h, rgba: rgba)
    }

    // MARK: - 3. Concatenated Image-Pipe Multi-Frame Demuxer (*_pipe)

    public static let pipeFormatNames: Set<String> = [
        "bmp_pipe", "gif_pipe", "jpeg_pipe", "png_pipe", "tiff_pipe", "webp_pipe",
        "ppm_pipe", "pgm_pipe", "pam_pipe", "pgmyuv_pipe", "pbm_pipe", "pfm_pipe", "phm_pipe",
        "qoi_pipe", "hdr_pipe", "sgi_pipe", "pcx_pipe", "xbm_pipe", "wbmp_pipe",
        "j2k_pipe", "exr_pipe", "jpegxl_pipe", "psd_pipe", "dds_pipe", "qdraw_pipe", "rw2_pipe",
        "sunrast_pipe", "xwd_pipe", "xpm_pipe", "dpx_pipe",
    ]

    /// Splits a concatenated `*_pipe` stream into individual encoded image frame blobs.
    public static func splitImagePipeFrames(_ data: Data, format: String) -> [Data] {
        let fmt = format.lowercased()
        let b = Array(data)
        guard !b.isEmpty else { return [] }

        switch fmt {
        case "png_pipe":
            // PNG frames start with 89 50 4E 47 0D 0A 1A 0A and end with IEND chunk
            let sig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            return splitBySignature(b, sig: sig)

        case "jpeg_pipe":
            // JPEG frames start with FF D8 and end with FF D9 (respecting entropy segments via SOI..EOI scan)
            var frames: [Data] = []
            var i = 0
            while i + 1 < b.count {
                if b[i] == 0xFF && b[i + 1] == 0xD8 {
                    let start = i
                    i += 2
                    while i + 1 < b.count {
                        if b[i] == 0xFF && b[i + 1] == 0xD9 {
                            i += 2
                            frames.append(Data(b[start..<i]))
                            break
                        }
                        i += 1
                    }
                } else {
                    i += 1
                }
            }
            return frames.isEmpty ? [data] : frames

        case "bmp_pipe":
            // BMP header: "BM" + 4-byte LE file size at offset 2
            var frames: [Data] = []
            var off = 0
            while off + 6 <= b.count, b[off] == 0x42, b[off + 1] == 0x4D {
                let sz = Int(readU32LE(b, off + 2))
                guard sz >= 14, off + sz <= b.count else { break }
                frames.append(Data(b[off..<(off + sz)]))
                off += sz
            }
            return frames.isEmpty ? [data] : frames

        case "webp_pipe":
            // RIFF <size> WEBP
            var frames: [Data] = []
            var off = 0
            while off + 12 <= b.count, b[off] == 0x52, b[off + 1] == 0x49, b[off + 2] == 0x46, b[off + 3] == 0x46 {
                let sz = Int(readU32LE(b, off + 4)) + 8
                guard sz >= 12, off + sz <= b.count else { break }
                frames.append(Data(b[off..<(off + sz)]))
                off += sz
            }
            return frames.isEmpty ? [data] : frames

        case "gif_pipe":
            return splitBySignature(b, sig: [0x47, 0x49, 0x46, 0x38])

        case "ppm_pipe", "pgm_pipe", "pam_pipe", "pgmyuv_pipe":
            var frames: [Data] = []
            var off = 0
            while off < b.count {
                let slice = Data(b[off...])
                guard let hdr = try? NetpbmImage.parseHeader(data: slice) else { break }
                let bodySize =
                    hdr.pixelFormat == .gray
                    ? (hdr.width * hdr.height)
                    : (hdr.pixelFormat == .rgb24 ? hdr.width * hdr.height * 3 : hdr.width * hdr.height * 4)
                let frameSize = hdr.headerByteCount + bodySize
                guard off + frameSize <= b.count else { break }
                frames.append(Data(b[off..<(off + frameSize)]))
                off += frameSize
            }
            return frames.isEmpty ? [data] : frames

        case "sunrast_pipe":
            return splitBySignature(b, sig: [0x59, 0xA6, 0x6A, 0x95])

        case "exr_pipe":
            return splitBySignature(b, sig: [0x76, 0x2F, 0x31, 0x01])

        case "dds_pipe":
            return splitBySignature(b, sig: [0x44, 0x44, 0x53, 0x20])

        case "psd_pipe":
            return splitBySignature(b, sig: [0x38, 0x42, 0x50, 0x53])

        case "dpx_pipe":
            let be = splitBySignature(b, sig: [0x53, 0x44, 0x50, 0x58])
            return be.count > 1 ? be : splitBySignature(b, sig: [0x58, 0x50, 0x44, 0x53])

        case "j2k_pipe":
            let jp2 = splitBySignature(b, sig: [0x00, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20])
            return jp2.count > 1 ? jp2 : splitBySignature(b, sig: [0xFF, 0x4F, 0xFF, 0x51])

        default:
            return [data]
        }
    }

    private static func splitBySignature(_ b: [UInt8], sig: [UInt8]) -> [Data] {
        guard sig.count <= b.count else { return b.isEmpty ? [] : [Data(b)] }
        var starts: [Int] = []
        var i = 0
        while i + sig.count <= b.count {
            var match = true
            for j in 0..<sig.count where b[i + j] != sig[j] {
                match = false
                break
            }
            if match {
                starts.append(i)
                i += sig.count
            } else {
                i += 1
            }
        }
        guard !starts.isEmpty else { return [Data(b)] }
        var out: [Data] = []
        out.reserveCapacity(starts.count)
        for idx in 0..<starts.count {
            let s = starts[idx]
            let e = (idx + 1 < starts.count) ? starts[idx + 1] : b.count
            out.append(Data(b[s..<e]))
        }
        return out
    }

    public static func decodePipeFramesBGRA(
        data: Data, format: String
    ) throws -> [vImage.PixelBuffer<vImage.Interleaved8x4>] {
        let chunks = splitImagePipeFrames(data, format: format)
        let fmt = format.lowercased()
        var out: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        for chunk in chunks {
            switch fmt {
            case "sunrast_pipe":
                let img = try decodeSunRaster(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "xwd_pipe":
                let img = try decodeXWD(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "xpm_pipe":
                let img = try decodeXPM(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "dpx_pipe":
                let img = try decodeDPX(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "pgmyuv_pipe":
                let img = try decodePGMYUV(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "ppm_pipe", "pgm_pipe", "pam_pipe":
                let dir = FileManager.default.temporaryDirectory
                let tmp = dir.appending(
                    component: "pipe-\(UUID().uuidString).\(fmt.replacingOccurrences(of: "_pipe", with: ""))")
                defer { try? FileManager.default.removeItem(at: tmp) }
                try chunk.write(to: tmp)
                out.append(try NetpbmImage.decodeBGRA(url: tmp))
            case "pbm_pipe":
                let img = try ImageDecoders.decodePBM(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "qoi_pipe":
                let img = try V08Formats.decodeQOI(chunk)
                var rgba = img.pixels
                if img.channels == 3 {
                    rgba = [UInt8](repeating: 255, count: img.width * img.height * 4)
                    for i in 0..<(img.width * img.height) {
                        rgba[i * 4] = img.pixels[i * 3]
                        rgba[i * 4 + 1] = img.pixels[i * 3 + 1]
                        rgba[i * 4 + 2] = img.pixels[i * 3 + 2]
                    }
                }
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(rgba, width: img.width, height: img.height))
            case "hdr_pipe":
                let img = try ImageDecoders.decodeRadianceHDRToRGBA(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "phm_pipe":
                let img = try ImageDecoders.decodePHMToRGBA(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "sgi_pipe":
                let img = try ImageDecoders.decodeSGI(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "pcx_pipe":
                let img = try ImageDecoders.decodePCX(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "xbm_pipe":
                let img = try ImageDecoders.decodeXBM(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            case "wbmp_pipe":
                let img = try ImageDecoders.decodeWBMP(chunk)
                out.append(VideoFilterProcessor.makeBGRAFromPackedRGBA(img.rgba, width: img.width, height: img.height))
            default:
                out.append(contentsOf: try decodeImageIOData(chunk))
            }
        }
        return out
    }

    // MARK: - 4. Apple AudioToolbox Native Codecs (iLBC, MP1, MP2, AMR-NB, AMR-WB, GSM-MS, IMA4)

    private final class PacketFeedContext {
        let packets: [Data]
        var index: Int = 0
        var packetDesc = AudioStreamPacketDescription()
        var currentPtr: UnsafeMutableRawPointer?

        init(packets: [Data]) { self.packets = packets }
        deinit { currentPtr?.deallocate() }
    }

    /// Decodes compressed audio packets into Float32 interleaved PCM using Apple's native `AudioConverter`.
    public static func decodePacketsWithAudioToolbox(
        packets: [Data],
        formatID: AudioFormatID,
        sampleRate: Double,
        channels: UInt32,
        framesPerPacket: UInt32,
        bytesPerPacket: UInt32 = 0
    ) throws -> [Float] {
        guard !packets.isEmpty else { return [] }
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: formatID,
            mFormatFlags: 0,
            mBytesPerPacket: bytesPerPacket,
            mFramesPerPacket: framesPerPacket,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var outDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: channels * 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: channels * 4,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var converterRef: AudioConverterRef?
        let status = AudioConverterNew(&inDesc, &outDesc, &converterRef)
        guard status == noErr, let converter = converterRef else {
            throw FFmpegError.unsupportedCodec("AudioToolbox converter init failed (OSStatus \(status))")
        }
        defer { AudioConverterDispose(converter) }

        let ctx = PacketFeedContext(packets: packets)
        let unmanaged = Unmanaged.passRetained(ctx)
        defer { unmanaged.release() }

        let inputProc: AudioConverterComplexInputDataProc = {
            _, ioNumberDataPackets, ioData, outDataPacketDescription, inUserData in
            guard let inUserData else { return -50 }
            let c = Unmanaged<PacketFeedContext>.fromOpaque(inUserData).takeUnretainedValue()
            if c.index >= c.packets.count {
                ioNumberDataPackets.pointee = 0
                ioData.pointee.mNumberBuffers = 1
                ioData.pointee.mBuffers.mData = nil
                ioData.pointee.mBuffers.mDataByteSize = 0
                return noErr
            }
            let pkt = c.packets[c.index]
            c.index += 1
            c.currentPtr?.deallocate()
            let ptr = UnsafeMutableRawPointer.allocate(byteCount: max(1, pkt.count), alignment: 8)
            pkt.withUnsafeBytes { raw in
                if let base = raw.baseAddress, pkt.count > 0 {
                    ptr.copyMemory(from: base, byteCount: pkt.count)
                }
            }
            c.currentPtr = ptr
            ioNumberDataPackets.pointee = 1
            ioData.pointee.mNumberBuffers = 1
            ioData.pointee.mBuffers.mNumberChannels = 1
            ioData.pointee.mBuffers.mData = ptr
            ioData.pointee.mBuffers.mDataByteSize = UInt32(pkt.count)
            if let descPtr = outDataPacketDescription {
                c.packetDesc = AudioStreamPacketDescription(
                    mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(pkt.count))
                descPtr.pointee = withUnsafeMutablePointer(to: &c.packetDesc) { $0 }
            }
            return noErr
        }

        let chunkFrames: UInt32 = max(framesPerPacket, 1024)
        var outPCM: [Float] = []
        var chunk = [Float](repeating: 0, count: Int(chunkFrames * channels))

        while true {
            var ioPackets = chunkFrames
            let err: OSStatus = chunk.withUnsafeMutableBytes { raw in
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: channels,
                        mDataByteSize: UInt32(raw.count),
                        mData: raw.baseAddress
                    )
                )
                return AudioConverterFillComplexBuffer(
                    converter, inputProc, unmanaged.toOpaque(), &ioPackets, &abl, nil)
            }
            if ioPackets > 0 {
                outPCM.append(contentsOf: chunk[0..<Int(ioPackets * channels)])
            }
            if ioPackets == 0 || err != noErr {
                break
            }
        }
        return outPCM
    }

    private final class PCMFeedContext {
        let samples: [Float]
        let channels: UInt32
        var frameOffset: Int = 0
        var scratchPtr: UnsafeMutableRawPointer?

        init(samples: [Float], channels: UInt32) {
            self.samples = samples
            self.channels = channels
        }
        deinit { scratchPtr?.deallocate() }
    }

    /// Encodes Float32 interleaved PCM using Apple's native `AudioConverter` (supports `ilbc`, `adpcm_ima_qt`).
    public static func encodePCMWithAudioToolbox(
        samples: [Float],
        formatID: AudioFormatID,
        sampleRate: Double,
        channels: UInt32,
        framesPerPacket: UInt32,
        bytesPerPacket: UInt32
    ) throws -> [Data] {
        guard !samples.isEmpty else { return [] }
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: channels * 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: channels * 4,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var outDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: formatID,
            mFormatFlags: 0,
            mBytesPerPacket: bytesPerPacket,
            mFramesPerPacket: framesPerPacket,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var converterRef: AudioConverterRef?
        let status = AudioConverterNew(&inDesc, &outDesc, &converterRef)
        guard status == noErr, let converter = converterRef else {
            throw FFmpegError.unsupportedCodec("AudioToolbox encoder init failed (OSStatus \(status))")
        }
        defer { AudioConverterDispose(converter) }

        let ctx = PCMFeedContext(samples: samples, channels: channels)
        let unmanaged = Unmanaged.passRetained(ctx)
        defer { unmanaged.release() }

        let inputProc: AudioConverterComplexInputDataProc = {
            _, ioNumberDataPackets, ioData, _, inUserData in
            guard let inUserData else { return -50 }
            let c = Unmanaged<PCMFeedContext>.fromOpaque(inUserData).takeUnretainedValue()
            let totalFrames = c.samples.count / Int(c.channels)
            let rem = totalFrames - c.frameOffset
            if rem <= 0 {
                ioNumberDataPackets.pointee = 0
                ioData.pointee.mNumberBuffers = 1
                ioData.pointee.mBuffers.mData = nil
                ioData.pointee.mBuffers.mDataByteSize = 0
                return noErr
            }
            let take = min(rem, Int(ioNumberDataPackets.pointee))
            let byteCount = take * Int(c.channels) * 4
            c.scratchPtr?.deallocate()
            let ptr = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 8)
            c.samples.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    let srcOff = c.frameOffset * Int(c.channels) * 4
                    ptr.copyMemory(from: base.advanced(by: srcOff), byteCount: byteCount)
                }
            }
            c.scratchPtr = ptr
            c.frameOffset += take
            ioNumberDataPackets.pointee = UInt32(take)
            ioData.pointee.mNumberBuffers = 1
            ioData.pointee.mBuffers.mNumberChannels = c.channels
            ioData.pointee.mBuffers.mData = ptr
            ioData.pointee.mBuffers.mDataByteSize = UInt32(byteCount)
            return noErr
        }

        var packets: [Data] = []
        let maxPktBytes = max(Int(bytesPerPacket), 512)
        var outBuf = [UInt8](repeating: 0, count: maxPktBytes)
        var pktDesc = AudioStreamPacketDescription()

        while true {
            var ioPackets: UInt32 = 1
            let err: OSStatus = outBuf.withUnsafeMutableBytes { raw in
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: channels,
                        mDataByteSize: UInt32(raw.count),
                        mData: raw.baseAddress
                    )
                )
                return AudioConverterFillComplexBuffer(
                    converter, inputProc, unmanaged.toOpaque(), &ioPackets, &abl, &pktDesc)
            }
            if ioPackets > 0 {
                let sz = pktDesc.mDataByteSize > 0 ? Int(pktDesc.mDataByteSize) : Int(bytesPerPacket)
                packets.append(Data(outBuf[0..<min(sz, outBuf.count)]))
            }
            if ioPackets == 0 || err != noErr {
                break
            }
        }
        return packets
    }

    // 4a. iLBC RFC 3952 (#!iLBC20\n / #!iLBC30\n) via native AudioToolbox kAudioFormatiLBC

    public static func encodeILBCFile(samples: [Float], modeMs: Int = 20) throws -> Data {
        let is30 = (modeMs == 30)
        let fpp: UInt32 = is30 ? 240 : 160
        let bpp: UInt32 = is30 ? 50 : 38
        let pkts = try encodePCMWithAudioToolbox(
            samples: samples, formatID: kAudioFormatiLBC, sampleRate: 8000,
            channels: 1, framesPerPacket: fpp, bytesPerPacket: bpp)
        var out = Data((is30 ? "#!iLBC30\n" : "#!iLBC20\n").utf8)
        for p in pkts { out.append(p) }
        return out
    }

    public static func decodeILBCFile(_ data: Data) throws -> (samples: [Float], sampleRate: Int, channels: Int) {
        let header20 = Data("#!iLBC20\n".utf8)
        let header30 = Data("#!iLBC30\n".utf8)
        let is30: Bool
        let payload: Data
        if data.starts(with: header30) {
            is30 = true
            payload = data.dropFirst(header30.count)
        } else if data.starts(with: header20) {
            is30 = false
            payload = data.dropFirst(header20.count)
        } else {
            throw FFmpegError.mediaFailure("Invalid iLBC header (expected #!iLBC20 or #!iLBC30).")
        }
        let bpp = is30 ? 50 : 38
        let fpp: UInt32 = is30 ? 240 : 160
        let bytes = Array(payload)
        var pkts: [Data] = []
        var off = 0
        while off + bpp <= bytes.count {
            pkts.append(Data(bytes[off..<(off + bpp)]))
            off += bpp
        }
        let pcm = try decodePacketsWithAudioToolbox(
            packets: pkts, formatID: kAudioFormatiLBC, sampleRate: 8000,
            channels: 1, framesPerPacket: fpp, bytesPerPacket: UInt32(bpp))
        return (pcm, 8000, 1)
    }

    // 4b. AMR-NB (#!AMR\n) & AMR-WB (#!AMR-WB\n) via native AudioToolbox

    private static let amrNBBlockSizes: [Int] = [12, 13, 15, 17, 19, 20, 26, 31, 5, 0, 0, 0, 0, 0, 0, 0]
    private static let amrWBBlockSizes: [Int] = [17, 23, 32, 36, 40, 46, 50, 58, 60, 5, 0, 0, 0, 0, 0, 0]

    public static func decodeAMRFile(_ data: Data) throws -> (samples: [Float], sampleRate: Int, channels: Int) {
        let nbMagic = Data("#!AMR\n".utf8)
        let wbMagic = Data("#!AMR-WB\n".utf8)
        let isWB: Bool
        let payload: Data
        if data.starts(with: wbMagic) {
            isWB = true
            payload = data.dropFirst(wbMagic.count)
        } else if data.starts(with: nbMagic) {
            isWB = false
            payload = data.dropFirst(nbMagic.count)
        } else {
            throw FFmpegError.mediaFailure("Invalid AMR magic header.")
        }
        let bytes = Array(payload)
        let table = isWB ? amrWBBlockSizes : amrNBBlockSizes
        var pkts: [Data] = []
        var off = 0
        while off < bytes.count {
            let ft = Int((bytes[off] >> 3) & 0x0F)
            let frameBody = table[ft]
            let frameLen = 1 + frameBody
            guard off + frameLen <= bytes.count else { break }
            pkts.append(Data(bytes[off..<(off + frameLen)]))
            off += frameLen
        }
        let sr = isWB ? 16000 : 8000
        let fpp: UInt32 = isWB ? 320 : 160
        let fid: AudioFormatID = isWB ? kAudioFormatAMR_WB : kAudioFormatAMR
        let pcm = try decodePacketsWithAudioToolbox(
            packets: pkts, formatID: fid, sampleRate: Double(sr), channels: 1, framesPerPacket: fpp)
        return (pcm, sr, 1)
    }

    // 4c. MPEG Audio Layer 1 & Layer 2 (.mp1 / .mp2) frame parser + AudioToolbox decode

    private static let mp1Bitrates = [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448, 0]
    private static let mp2Bitrates = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 0]
    private static let mpeg1SampleRates = [44100, 48000, 32000, 0]

    public static func decodeMPEGAudioLayer1Or2(_ data: Data) throws -> (
        samples: [Float], sampleRate: Int, channels: Int, layer: Int
    ) {
        let b = Array(data)
        var pkts: [Data] = []
        var detectedSR = 44100
        var detectedCh = 2
        var detectedLayer = 2
        var off = 0
        while off + 4 <= b.count {
            guard b[off] == 0xFF && (b[off + 1] & 0xE0) == 0xE0 else {
                off += 1
                continue
            }
            let versionID = (b[off + 1] >> 3) & 0x03  // 3 = MPEG1, 2 = MPEG2
            let layerBits = (b[off + 1] >> 1) & 0x03  // 3 = Layer I, 2 = Layer II
            let brIdx = Int((b[off + 2] >> 4) & 0x0F)
            let srIdx = Int((b[off + 2] >> 2) & 0x03)
            let padding = Int((b[off + 2] >> 1) & 0x01)
            let chanMode = (b[off + 3] >> 6) & 0x03
            guard layerBits == 2 || layerBits == 3, brIdx > 0, brIdx < 15, srIdx < 3 else {
                off += 1
                continue
            }
            let baseSR = mpeg1SampleRates[srIdx]
            let sr = versionID == 3 ? baseSR : (baseSR / 2)
            let layer = layerBits == 3 ? 1 : 2
            let br = (layer == 1 ? mp1Bitrates[brIdx] : mp2Bitrates[brIdx]) * 1000
            let frameSize =
                layer == 1
                ? ((12 * br / sr + padding) * 4)
                : (144 * br / sr + padding)
            guard frameSize >= 4, off + frameSize <= b.count else { break }
            detectedSR = sr
            detectedCh = (chanMode == 3) ? 1 : 2
            detectedLayer = layer
            pkts.append(Data(b[off..<(off + frameSize)]))
            off += frameSize
        }
        guard !pkts.isEmpty else {
            throw FFmpegError.mediaFailure("No valid MPEG Layer 1/2 audio frames found.")
        }
        let fid: AudioFormatID = detectedLayer == 1 ? kAudioFormatMPEGLayer1 : kAudioFormatMPEGLayer2
        let fpp: UInt32 = detectedLayer == 1 ? 384 : 1152
        let pcm = try decodePacketsWithAudioToolbox(
            packets: pkts, formatID: fid, sampleRate: Double(detectedSR),
            channels: UInt32(detectedCh), framesPerPacket: fpp)
        return (pcm, detectedSR, detectedCh, detectedLayer)
    }

    // 4d. GSM Microsoft Variant (gsm_ms) & Apple IMA4 (adpcm_ima_qt) via AudioToolbox

    public static func decodeGSMMS(_ data: Data, sampleRate: Int = 8000) throws -> [Float] {
        let b = Array(data)
        var pkts: [Data] = []
        var off = 0
        while off + 65 <= b.count {
            pkts.append(Data(b[off..<(off + 65)]))
            off += 65
        }
        return try decodePacketsWithAudioToolbox(
            packets: pkts, formatID: kAudioFormatMicrosoftGSM, sampleRate: Double(sampleRate),
            channels: 1, framesPerPacket: 320, bytesPerPacket: 65)
    }

    public static func encodeIMAQT(samples: [Float], sampleRate: Double = 44100, channels: UInt32 = 1) throws -> Data {
        let pkts = try encodePCMWithAudioToolbox(
            samples: samples, formatID: kAudioFormatAppleIMA4, sampleRate: sampleRate,
            channels: channels, framesPerPacket: 64, bytesPerPacket: 34 * channels)
        var out = Data()
        for p in pkts { out.append(p) }
        return out
    }

    public static func decodeIMAQT(_ data: Data, sampleRate: Double = 44100, channels: UInt32 = 1) throws -> [Float] {
        let bpp = Int(34 * channels)
        let b = Array(data)
        var pkts: [Data] = []
        var off = 0
        while off + bpp <= b.count {
            pkts.append(Data(b[off..<(off + bpp)]))
            off += bpp
        }
        return try decodePacketsWithAudioToolbox(
            packets: pkts, formatID: kAudioFormatAppleIMA4, sampleRate: sampleRate,
            channels: channels, framesPerPacket: 64, bytesPerPacket: UInt32(bpp))
    }

    // MARK: - 5. Pure-Swift Planar & Broadcast PCM Codecs

    /// Archimedes VIDC 8-bit logarithmic PCM (bit-exact with FFmpeg `pcm_vidc`).
    public static func encodePCMVIDC(_ samples: [Int16]) -> Data {
        var out = Data(capacity: samples.count)
        for s in samples {
            let neg = s < 0
            let mag = min(32767, abs(Int(s))) >> 3  // 12-bit magnitude
            var exp = 0
            var m = mag
            while m >= 32 && exp < 7 {
                m >>= 1
                exp += 1
            }
            let mantissa = (exp == 0) ? (mag >> 1) & 0x0F : ((mag >> exp) & 0x0F)
            let code = UInt8(((exp & 0x07) << 5) | ((mantissa & 0x0F) << 1) | (neg ? 1 : 0))
            out.append(code)
        }
        return out
    }

    public static func decodePCMVIDC(_ data: Data) -> [Int16] {
        var out: [Int16] = []
        out.reserveCapacity(data.count)
        for byte in data {
            let sign = (byte & 1) != 0
            let mantissa = Int((byte >> 1) & 0x0F)
            let exp = Int((byte >> 5) & 0x07)
            let val = ((mantissa << 1) + 1) << (exp + 3)
            let shifted = exp > 0 ? (val + (1 << (exp + 7))) : val
            let signedVal = sign ? -shifted : shifted
            out.append(Int16(clamping: signedVal))
        }
        return out
    }

    /// Planar PCM encode/decode helpers (`pcm_s8_planar`, `pcm_s16le_planar`, `pcm_s24le_planar`, `pcm_s32le_planar`).
    public static func encodePlanarPCM(
        interleaved: [Float], channels: Int, bitsPerSample: Int
    ) -> Data {
        let ch = max(1, channels)
        let frames = interleaved.count / ch
        let bytesPerSample = bitsPerSample / 8
        var out = Data(capacity: frames * ch * bytesPerSample)
        for c in 0..<ch {
            for f in 0..<frames {
                let s = max(-1.0, min(1.0, interleaved[f * ch + c]))
                switch bitsPerSample {
                case 8:
                    let v = Int8(clamping: Int((s * 127.0).rounded()))
                    out.append(UInt8(bitPattern: v))
                case 16:
                    let v = Int16(clamping: Int((s * 32767.0).rounded()))
                    out.append(UInt8(truncatingIfNeeded: v))
                    out.append(UInt8(truncatingIfNeeded: v >> 8))
                case 24:
                    let v = Int32(clamping: Int64((Double(s) * 8_388_607.0).rounded()))
                    out.append(UInt8(truncatingIfNeeded: v))
                    out.append(UInt8(truncatingIfNeeded: v >> 8))
                    out.append(UInt8(truncatingIfNeeded: v >> 16))
                default:
                    let v = Int32(clamping: Int64((Double(s) * 2_147_483_647.0).rounded()))
                    var le = v.littleEndian
                    withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
                }
            }
        }
        return out
    }

    public static func decodePlanarPCM(
        _ data: Data, channels: Int, bitsPerSample: Int
    ) -> [Float] {
        let ch = max(1, channels)
        let bytesPerSample = max(1, bitsPerSample / 8)
        let frames = data.count / (ch * bytesPerSample)
        let b = Array(data)
        var out = [Float](repeating: 0, count: frames * ch)
        for c in 0..<ch {
            let planeOff = c * frames * bytesPerSample
            for f in 0..<frames {
                let o = planeOff + f * bytesPerSample
                let val: Float
                switch bitsPerSample {
                case 8:
                    val = Float(Int8(bitPattern: b[o])) / 128.0
                case 16:
                    let v = Int16(bitPattern: UInt16(b[o]) | (UInt16(b[o + 1]) << 8))
                    val = Float(v) / 32768.0
                case 24:
                    let u = UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16)
                    let signed = (u & 0x800000) != 0 ? Int32(bitPattern: u | 0xFF00_0000) : Int32(u)
                    val = Float(signed) / 8_388_608.0
                default:
                    let v = Int32(bitPattern: readU32LE(b, o))
                    val = Float(Double(v) / 2_147_483_648.0)
                }
                out[f * ch + c] = val
            }
        }
        return out
    }

    /// BDAV Blu-ray LPCM (`pcm_bluray`: 4-byte header + big-endian 16/24-bit PCM).
    public static func encodePCMBluRay(samples: [Int16], sampleRate: Int = 48000, channels: Int = 2) -> Data {
        let payloadLen = samples.count * 2
        var out = Data(capacity: 4 + payloadLen)
        appendU16BE(&out, UInt16(min(65535, payloadLen)))
        let chCode: UInt8 = channels == 1 ? 1 : (channels == 2 ? 3 : 9)
        let srCode: UInt8 = sampleRate == 96000 ? 4 : (sampleRate == 192000 ? 5 : 1)
        out.append((chCode << 4) | srCode)
        out.append(0x40)  // 16-bit depth (code 1 << 6)
        for s in samples {
            let u = UInt16(bitPattern: s)
            out.append(UInt8(u >> 8))
            out.append(UInt8(u & 0xFF))
        }
        return out
    }

    public static func decodePCMBluRay(_ data: Data) throws -> (samples: [Int16], sampleRate: Int, channels: Int) {
        let b = Array(data)
        guard b.count >= 4 else { throw FFmpegError.mediaFailure("Truncated pcm_bluray packet.") }
        let chCode = (b[2] >> 4) & 0x0F
        let srCode = b[2] & 0x0F
        let depthCode = (b[3] >> 6) & 0x03
        let sr = srCode == 4 ? 96000 : (srCode == 5 ? 192000 : 48000)
        let ch = chCode == 1 ? 1 : (chCode == 3 ? 2 : 6)
        var out: [Int16] = []
        if depthCode == 1 {
            // 16-bit BE
            var i = 4
            while i + 1 < b.count {
                out.append(Int16(bitPattern: readU16BE(b, i)))
                i += 2
            }
        } else {
            // 24-bit BE -> top 16 bits
            var i = 4
            while i + 2 < b.count {
                out.append(Int16(bitPattern: readU16BE(b, i)))
                i += 3
            }
        }
        return (out, sr, ch)
    }

    /// DVD-Video LPCM (`pcm_dvd`: 3-byte header + big-endian 16-bit PCM).
    public static func encodePCMDVD(samples: [Int16], sampleRate: Int = 48000, channels: Int = 2) -> Data {
        var out = Data(capacity: 3 + samples.count * 2)
        out.append(0x00)  // flags
        let srBit: UInt8 = sampleRate == 96000 ? 0x10 : 0x00
        out.append(srBit | UInt8(max(0, channels - 1) & 0x07))
        out.append(0x80)  // dynamic range control
        for s in samples {
            let u = UInt16(bitPattern: s)
            out.append(UInt8(u >> 8))
            out.append(UInt8(u & 0xFF))
        }
        return out
    }

    public static func decodePCMDVD(_ data: Data) throws -> (samples: [Int16], sampleRate: Int, channels: Int) {
        let b = Array(data)
        guard b.count >= 3 else { throw FFmpegError.mediaFailure("Truncated pcm_dvd packet.") }
        let sr = ((b[1] >> 4) & 0x03) == 1 ? 96000 : 48000
        let ch = Int(b[1] & 0x07) + 1
        var out: [Int16] = []
        var i = 3
        while i + 1 < b.count {
            out.append(Int16(bitPattern: readU16BE(b, i)))
            i += 2
        }
        return (out, sr, ch)
    }
}
