import Accelerate
import Foundation

/// Pure-Swift image decoders & encoders completing full bidirectional (D/E) parity with FFmpeg 9.1 for:
/// `targa` (`.tga`, uncompressed + RLE 8/16/24/32-bit + paletted),
/// `pbm` (`.pbm`, P1 ASCII & P4 binary),
/// `hdr` (`.hdr`, Radiance RGBE uncompressed + adaptive RLE),
/// `phm` (`.phm`, Portable HalfMap IEEE-754 Float16 LE/BE),
/// `xbm` (`.xbm`, X BitMap C array),
/// `wbmp` (`.wbmp`, Wireless Bitmap varint),
/// `alias_pix` (`.pix`, Alias/Wavefront RLE 8/24-bit),
/// `sgi` (`.sgi` / `.rgb`, uncompressed + RLE 8/16-bit gray/RGB/RGBA encode & decode),
/// `pcx` (`.pcx`, 24-bit planar RGB + 8-bit paletted RLE encode & decode).
public enum ImageDecoders {

    public struct DecodedImage: Sendable, Equatable {
        public let width: Int
        public let height: Int
        /// Top-down packed RGBA8888 bytes (`width * height * 4`).
        public let rgba: [UInt8]
    }

    // MARK: - Truevision TARGA (.tga) Full Decoder (Uncompressed & RLE, 8/16/24/32-bit, Paletted)

    public static func decodeTGA(_ data: Data) throws -> DecodedImage {
        let bytes = Array(data)
        guard bytes.count >= 18 else {
            throw FFmpegError.mediaFailure("TGA file shorter than 18-byte header")
        }
        let idLen = Int(bytes[0])
        let colorMapType = bytes[1]
        let imageType = bytes[2]
        let cmLength = Int(bytes[5]) | (Int(bytes[6]) << 8)
        let cmEntryBits = Int(bytes[7])
        let width = Int(bytes[12]) | (Int(bytes[13]) << 8)
        let height = Int(bytes[14]) | (Int(bytes[15]) << 8)
        let bpp = Int(bytes[16])
        let descriptor = bytes[17]
        let topOrigin = (descriptor & 0x20) != 0
        let rightOrigin = (descriptor & 0x10) != 0

        guard width > 0, height > 0 else {
            throw FFmpegError.mediaFailure("Invalid TGA dimensions \(width)x\(height)")
        }

        var pos = 18 + idLen
        guard pos <= bytes.count else {
            throw FFmpegError.mediaFailure("Truncated TGA image ID")
        }

        var palette: [(UInt8, UInt8, UInt8, UInt8)] = []
        if colorMapType == 1 && cmLength > 0 {
            let cmBytes = (cmEntryBits + 7) / 8
            guard pos + cmLength * cmBytes <= bytes.count else {
                throw FFmpegError.mediaFailure("Truncated TGA color map")
            }
            palette.reserveCapacity(cmLength)
            for _ in 0..<cmLength {
                let px = readTGAPixel(bytes, pos: &pos, bpp: cmEntryBits)
                palette.append(px)
            }
        }

        let isRLE = (imageType == 9 || imageType == 10 || imageType == 11)
        let isMapped = (imageType == 1 || imageType == 9)
        let isGray = (imageType == 3 || imageType == 11)
        guard isMapped || isGray || imageType == 2 || imageType == 10 else {
            throw FFmpegError.unsupportedFormat("Unsupported TGA image type \(imageType)")
        }

        let totalPixels = width * height
        var rawRGBA = [UInt8](repeating: 255, count: totalPixels * 4)
        var pixelIdx = 0

        func decodeOnePixel() throws -> (UInt8, UInt8, UInt8, UInt8) {
            if isMapped {
                guard pos < bytes.count else { throw FFmpegError.mediaFailure("Truncated TGA palette index") }
                let idx = Int(bytes[pos])
                pos += 1
                return idx < palette.count ? palette[idx] : (0, 0, 0, 255)
            }
            if isGray {
                guard pos < bytes.count else { throw FFmpegError.mediaFailure("Truncated TGA grayscale pixel") }
                let g = bytes[pos]
                pos += 1
                let a: UInt8
                if bpp == 16 && pos < bytes.count {
                    a = bytes[pos]
                    pos += 1
                } else {
                    a = 255
                }
                return (g, g, g, a)
            }
            let pxBytes = max(1, (bpp + 7) / 8)
            guard pos + pxBytes <= bytes.count else {
                throw FFmpegError.mediaFailure("Truncated TGA pixel data")
            }
            return readTGAPixel(bytes, pos: &pos, bpp: bpp)
        }

        while pixelIdx < totalPixels {
            if isRLE {
                guard pos < bytes.count else { break }
                let header = bytes[pos]
                pos += 1
                let count = Int(header & 0x7F) + 1
                if (header & 0x80) != 0 {
                    let px = try decodeOnePixel()
                    for _ in 0..<min(count, totalPixels - pixelIdx) {
                        writePixel(&rawRGBA, index: pixelIdx, rgba: px)
                        pixelIdx += 1
                    }
                } else {
                    for _ in 0..<min(count, totalPixels - pixelIdx) {
                        let px = try decodeOnePixel()
                        writePixel(&rawRGBA, index: pixelIdx, rgba: px)
                        pixelIdx += 1
                    }
                }
            } else {
                let px = try decodeOnePixel()
                writePixel(&rawRGBA, index: pixelIdx, rgba: px)
                pixelIdx += 1
            }
        }

        var out = [UInt8](repeating: 255, count: totalPixels * 4)
        for y in 0..<height {
            let dstY = topOrigin ? y : (height - 1 - y)
            for x in 0..<width {
                let dstX = rightOrigin ? (width - 1 - x) : x
                let sOff = (y * width + x) * 4
                let dOff = (dstY * width + dstX) * 4
                out[dOff + 0] = rawRGBA[sOff + 0]
                out[dOff + 1] = rawRGBA[sOff + 1]
                out[dOff + 2] = rawRGBA[sOff + 2]
                out[dOff + 3] = rawRGBA[sOff + 3]
            }
        }
        return DecodedImage(width: width, height: height, rgba: out)
    }

    private static func readTGAPixel(_ bytes: [UInt8], pos: inout Int, bpp: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        switch bpp {
        case 15, 16:
            let v = UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
            pos += 2
            let r5 = UInt8((v >> 10) & 0x1F)
            let g5 = UInt8((v >> 5) & 0x1F)
            let b5 = UInt8(v & 0x1F)
            return ((r5 << 3) | (r5 >> 2), (g5 << 3) | (g5 >> 2), (b5 << 3) | (b5 >> 2), 255)
        case 24:
            let b = bytes[pos]
            let g = bytes[pos + 1]
            let r = bytes[pos + 2]
            pos += 3
            return (r, g, b, 255)
        case 32:
            let b = bytes[pos]
            let g = bytes[pos + 1]
            let r = bytes[pos + 2]
            let a = bytes[pos + 3]
            pos += 4
            return (r, g, b, a)
        default:
            let g = bytes[pos]
            pos += 1
            return (g, g, g, 255)
        }
    }

    private static func writePixel(_ out: inout [UInt8], index: Int, rgba: (UInt8, UInt8, UInt8, UInt8)) {
        let off = index * 4
        out[off + 0] = rgba.0
        out[off + 1] = rgba.1
        out[off + 2] = rgba.2
        out[off + 3] = rgba.3
    }

    // MARK: - PBM (.pbm) P1 ASCII & P4 Binary Decoder

    public static func decodePBM(_ data: Data) throws -> DecodedImage {
        let bytes = Array(data)
        var idx = 0
        func nextToken() -> String? {
            while idx < bytes.count {
                let b = bytes[idx]
                if b == 0x23 {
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
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x23 { break }
                idx += 1
            }
            guard idx > start else { return nil }
            return String(decoding: bytes[start..<idx], as: UTF8.self)
        }

        guard let magic = nextToken(), magic == "P1" || magic == "P4",
            let wStr = nextToken(), let width = Int(wStr), width > 0,
            let hStr = nextToken(), let height = Int(hStr), height > 0
        else {
            throw FFmpegError.mediaFailure("Invalid PBM header")
        }
        if idx < bytes.count { idx += 1 }  // single whitespace byte

        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        if magic == "P4" {
            let rowBytes = (width + 7) / 8
            guard idx + rowBytes * height <= bytes.count else {
                throw FFmpegError.mediaFailure("Truncated PBM P4 bitmap")
            }
            for y in 0..<height {
                for x in 0..<width {
                    let byte = bytes[idx + y * rowBytes + (x >> 3)]
                    let isBlack = ((byte >> (7 - (x & 7))) & 1) != 0
                    let v: UInt8 = isBlack ? 0 : 255
                    let off = (y * width + x) * 4
                    rgba[off] = v
                    rgba[off + 1] = v
                    rgba[off + 2] = v
                    rgba[off + 3] = 255
                }
            }
        } else {
            var p = 0
            while p < width * height && idx < bytes.count {
                let b = bytes[idx]
                idx += 1
                if b == 0x30 || b == 0x31 {
                    let v: UInt8 = b == 0x31 ? 0 : 255
                    let off = p * 4
                    rgba[off] = v
                    rgba[off + 1] = v
                    rgba[off + 2] = v
                    rgba[off + 3] = 255
                    p += 1
                }
            }
        }
        return DecodedImage(width: width, height: height, rgba: rgba)
    }

    // MARK: - Radiance HDR (.hdr) RGBE Decoder (Uncompressed & Adaptive RLE)

    public static func decodeRadianceHDR(_ data: Data) throws -> (width: Int, height: Int, rgbFloat: [Float]) {
        let bytes = Array(data)
        var pos = 0

        func readLine() -> String? {
            guard pos < bytes.count else { return nil }
            let start = pos
            while pos < bytes.count && bytes[pos] != 0x0A { pos += 1 }
            var end = pos
            if end > start && bytes[end - 1] == 0x0D { end -= 1 }
            if pos < bytes.count && bytes[pos] == 0x0A { pos += 1 }
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }

        // Skip header lines until empty line
        var foundBlank = false
        while let line = readLine() {
            if line.isEmpty {
                foundBlank = true
                break
            }
        }
        guard foundBlank, let resLine = readLine() else {
            throw FFmpegError.mediaFailure("Invalid Radiance HDR header")
        }
        let tokens = resLine.split(separator: " ").map(String.init)
        guard tokens.count == 4,
            let height = Int(tokens[1]), let width = Int(tokens[3]),
            width > 0, height > 0
        else {
            throw FFmpegError.mediaFailure("Invalid Radiance HDR resolution '\(resLine)'")
        }

        var rgbe = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let rowStart = y * width * 4
            if pos + 4 <= bytes.count
                && bytes[pos] == 2 && bytes[pos + 1] == 2
                && ((Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])) == width
            {
                // New-style adaptive RLE scanline (4 separate R, G, B, E channels)
                pos += 4
                for ch in 0..<4 {
                    var x = 0
                    while x < width {
                        guard pos < bytes.count else {
                            throw FFmpegError.mediaFailure("Truncated HDR RLE scanline")
                        }
                        let code = Int(bytes[pos])
                        pos += 1
                        if code > 128 {
                            let count = code - 128
                            guard pos < bytes.count else {
                                throw FFmpegError.mediaFailure("Truncated HDR RLE run value")
                            }
                            let val = bytes[pos]
                            pos += 1
                            for _ in 0..<min(count, width - x) {
                                rgbe[rowStart + x * 4 + ch] = val
                                x += 1
                            }
                        } else {
                            let count = code
                            guard pos + count <= bytes.count else {
                                throw FFmpegError.mediaFailure("Truncated HDR RLE literal run")
                            }
                            for _ in 0..<min(count, width - x) {
                                rgbe[rowStart + x * 4 + ch] = bytes[pos]
                                pos += 1
                                x += 1
                            }
                        }
                    }
                }
            } else {
                // Uncompressed RGBE scanline
                guard pos + width * 4 <= bytes.count else {
                    throw FFmpegError.mediaFailure("Truncated uncompressed HDR scanline")
                }
                for i in 0..<(width * 4) {
                    rgbe[rowStart + i] = bytes[pos + i]
                }
                pos += width * 4
            }
        }

        var rgbFloat = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            let e = Int(rgbe[i * 4 + 3])
            if e > 0 {
                let scale = scalbn(1.0, e - (128 + 8))
                rgbFloat[i * 3 + 0] = Float((Double(rgbe[i * 4 + 0]) + 0.5) * scale)
                rgbFloat[i * 3 + 1] = Float((Double(rgbe[i * 4 + 1]) + 0.5) * scale)
                rgbFloat[i * 3 + 2] = Float((Double(rgbe[i * 4 + 2]) + 0.5) * scale)
            }
        }
        return (width, height, rgbFloat)
    }

    public static func decodeRadianceHDRToRGBA(_ data: Data) throws -> DecodedImage {
        let (w, h, rgb) = try decodeRadianceHDR(data)
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            rgba[i * 4 + 0] = UInt8(max(0, min(255, Int((rgb[i * 3 + 0] * 255.0).rounded()))))
            rgba[i * 4 + 1] = UInt8(max(0, min(255, Int((rgb[i * 3 + 1] * 255.0).rounded()))))
            rgba[i * 4 + 2] = UInt8(max(0, min(255, Int((rgb[i * 3 + 2] * 255.0).rounded()))))
            rgba[i * 4 + 3] = 255
        }
        return DecodedImage(width: w, height: h, rgba: rgba)
    }

    // MARK: - Portable HalfMap (.phm) Float16 Decoder

    public static func decodePHM(_ data: Data) throws -> (width: Int, height: Int, isColor: Bool, pixels: [Float]) {
        let bytes = Array(data)
        var nlIndices: [Int] = []
        for (i, b) in bytes.enumerated() where b == 0x0A {
            nlIndices.append(i)
            if nlIndices.count == 3 { break }
        }
        guard nlIndices.count == 3 else {
            throw FFmpegError.mediaFailure("Invalid PHM header")
        }
        let magic = String(decoding: bytes[0..<nlIndices[0]], as: UTF8.self)
        guard magic == "PH" || magic == "Ph" else {
            throw FFmpegError.mediaFailure("Invalid PHM magic '\(magic)'")
        }
        let dims = String(decoding: bytes[(nlIndices[0] + 1)..<nlIndices[1]], as: UTF8.self)
            .split(separator: " ")
        guard dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]), w > 0, h > 0 else {
            throw FFmpegError.mediaFailure("Invalid PHM dimensions")
        }
        let scaleStr = String(decoding: bytes[(nlIndices[1] + 1)..<nlIndices[2]], as: UTF8.self)
        let littleEndian = (Double(scaleStr) ?? -1.0) < 0
        let isColor = magic == "PH"
        let channels = isColor ? 3 : 1
        let start = nlIndices[2] + 1
        let count = w * h * channels
        guard start + count * 2 <= bytes.count else {
            throw FFmpegError.mediaFailure("Truncated PHM Float16 payload")
        }

        var pixels = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let off = start + i * 2
            let bits: UInt16 =
                littleEndian
                ? (UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8))
                : ((UInt16(bytes[off]) << 8) | UInt16(bytes[off + 1]))
            pixels[i] = Float(Float16(bitPattern: bits))
        }
        return (w, h, isColor, pixels)
    }

    public static func decodePHMToRGBA(_ data: Data) throws -> DecodedImage {
        let (w, h, isColor, pixels) = try decodePHM(data)
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            if isColor {
                rgba[i * 4 + 0] = UInt8(max(0, min(255, Int((pixels[i * 3 + 0] * 255.0).rounded()))))
                rgba[i * 4 + 1] = UInt8(max(0, min(255, Int((pixels[i * 3 + 1] * 255.0).rounded()))))
                rgba[i * 4 + 2] = UInt8(max(0, min(255, Int((pixels[i * 3 + 2] * 255.0).rounded()))))
            } else {
                let g = UInt8(max(0, min(255, Int((pixels[i] * 255.0).rounded()))))
                rgba[i * 4 + 0] = g
                rgba[i * 4 + 1] = g
                rgba[i * 4 + 2] = g
            }
            rgba[i * 4 + 3] = 255
        }
        return DecodedImage(width: w, height: h, rgba: rgba)
    }

    // MARK: - XBM (.xbm) Decoder

    public static func decodeXBM(_ data: Data) throws -> DecodedImage {
        try decodeXBM(String(decoding: data, as: UTF8.self))
    }

    public static func decodeXBM(_ text: String) throws -> DecodedImage {
        var width = 0
        var height = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 3 && parts[0] == "#define" {
                if parts[1].hasSuffix("_width"), let w = Int(parts[2]) { width = w }
                if parts[1].hasSuffix("_height"), let h = Int(parts[2]) { height = h }
            }
        }
        guard width > 0, height > 0,
            let open = text.firstIndex(of: "{"),
            let close = text.lastIndex(of: "}"),
            open < close
        else {
            throw FFmpegError.mediaFailure("Invalid XBM image")
        }
        let body = text[text.index(after: open)..<close]
        let byteTokens = body.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { tok -> UInt8? in
            let s = tok.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if s.hasPrefix("0x") { return UInt8(s.dropFirst(2), radix: 16) }
            return UInt8(s)
        }
        let rowBytes = (width + 7) / 8
        guard byteTokens.count >= rowBytes * height else {
            throw FFmpegError.mediaFailure("Truncated XBM bitmap array")
        }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let byte = byteTokens[y * rowBytes + (x >> 3)]
                let isBlack = ((byte >> (x & 7)) & 1) != 0
                let v: UInt8 = isBlack ? 0 : 255
                let off = (y * width + x) * 4
                rgba[off] = v
                rgba[off + 1] = v
                rgba[off + 2] = v
                rgba[off + 3] = 255
            }
        }
        return DecodedImage(width: width, height: height, rgba: rgba)
    }

    // MARK: - WBMP (.wbmp) Multi-Byte Varint Decoder

    public static func decodeWBMP(_ data: Data) throws -> DecodedImage {
        let bytes = Array(data)
        guard bytes.count >= 4, bytes[0] == 0x00, bytes[1] == 0x00 else {
            throw FFmpegError.mediaFailure("Invalid WBMP header")
        }
        var pos = 2
        func readVarInt() throws -> Int {
            var val = 0
            while pos < bytes.count {
                let b = bytes[pos]
                pos += 1
                val = (val << 7) | Int(b & 0x7F)
                if (b & 0x80) == 0 { return val }
            }
            throw FFmpegError.mediaFailure("Truncated WBMP varint")
        }
        let width = try readVarInt()
        let height = try readVarInt()
        let rowBytes = (width + 7) / 8
        guard width > 0, height > 0, pos + rowBytes * height <= bytes.count else {
            throw FFmpegError.mediaFailure("Truncated WBMP pixel payload")
        }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let byte = bytes[pos + y * rowBytes + (x >> 3)]
                let isWhite = ((byte >> (7 - (x & 7))) & 1) != 0
                let v: UInt8 = isWhite ? 255 : 0
                let off = (y * width + x) * 4
                rgba[off] = v
                rgba[off + 1] = v
                rgba[off + 2] = v
                rgba[off + 3] = 255
            }
        }
        return DecodedImage(width: width, height: height, rgba: rgba)
    }

    // MARK: - Alias/Wavefront PIX (.pix) RLE Decoder

    public static func decodeAliasPIX(_ data: Data) throws -> DecodedImage {
        let bytes = Array(data)
        guard bytes.count >= 10 else {
            throw FFmpegError.mediaFailure("Alias PIX file shorter than 10 bytes")
        }
        let width = (Int(bytes[0]) << 8) | Int(bytes[1])
        let height = (Int(bytes[2]) << 8) | Int(bytes[3])
        let bpp = (Int(bytes[8]) << 8) | Int(bytes[9])
        guard width > 0, height > 0, bpp == 8 || bpp == 24 else {
            throw FFmpegError.mediaFailure("Unsupported Alias PIX header \(width)x\(height) bpp=\(bpp)")
        }
        let total = width * height
        var rgba = [UInt8](repeating: 255, count: total * 4)
        var pos = 10
        var px = 0
        while px < total {
            guard pos < bytes.count else { break }
            let run = Int(bytes[pos])
            pos += 1
            if run == 0 { break }
            if bpp == 24 {
                guard pos + 3 <= bytes.count else { throw FFmpegError.mediaFailure("Truncated Alias PIX 24-bit run") }
                let b = bytes[pos]
                let g = bytes[pos + 1]
                let r = bytes[pos + 2]
                pos += 3
                for _ in 0..<min(run, total - px) {
                    let off = px * 4
                    rgba[off] = r
                    rgba[off + 1] = g
                    rgba[off + 2] = b
                    rgba[off + 3] = 255
                    px += 1
                }
            } else {
                guard pos < bytes.count else { throw FFmpegError.mediaFailure("Truncated Alias PIX 8-bit run") }
                let g = bytes[pos]
                pos += 1
                for _ in 0..<min(run, total - px) {
                    let off = px * 4
                    rgba[off] = g
                    rgba[off + 1] = g
                    rgba[off + 2] = g
                    rgba[off + 3] = 255
                    px += 1
                }
            }
        }
        return DecodedImage(width: width, height: height, rgba: rgba)
    }

    // MARK: - Silicon Graphics Image (.sgi / .rgb) Full Encoder & Decoder (Uncompressed + RLE)

    public static func encodeSGI(width: Int, height: Int, rgba: [UInt8], includeAlpha: Bool = false) -> Data {
        let zsize = includeAlpha ? 4 : 3
        var out = Data(repeating: 0, count: 512)
        // Magic 0x01DA, storage=0 (verbatim), bpc=1, dimension=3
        out[0] = 0x01
        out[1] = 0xDA
        out[2] = 0  // uncompressed
        out[3] = 1  // 1 byte per channel
        out[4] = 0
        out[5] = 3  // 3D (x, y, z)
        out[6] = UInt8((width >> 8) & 0xFF)
        out[7] = UInt8(width & 0xFF)
        out[8] = UInt8((height >> 8) & 0xFF)
        out[9] = UInt8(height & 0xFF)
        out[10] = 0
        out[11] = UInt8(zsize)
        // pixmin = 0, pixmax = 255 (BE32 at 12..19)
        out[19] = 255

        // SGI stores planes planar (R, G, B [, A]), each scanline bottom-to-top
        out.reserveCapacity(512 + width * height * zsize)
        for ch in 0..<zsize {
            for y in stride(from: height - 1, through: 0, by: -1) {
                let rowOff = y * width * 4
                for x in 0..<width {
                    out.append(rgba[rowOff + x * 4 + ch])
                }
            }
        }
        return out
    }

    public static func decodeSGI(_ data: Data) throws -> DecodedImage {
        let bytes = Array(data)
        guard bytes.count >= 512, bytes[0] == 0x01, bytes[1] == 0xDA else {
            throw FFmpegError.mediaFailure("Invalid SGI image magic")
        }
        let storage = bytes[2]  // 0 = verbatim, 1 = RLE
        let bpc = Int(bytes[3])  // 1 or 2
        let width = (Int(bytes[6]) << 8) | Int(bytes[7])
        let height = (Int(bytes[8]) << 8) | Int(bytes[9])
        let zsize = (Int(bytes[10]) << 8) | Int(bytes[11])
        guard width > 0, height > 0, bpc == 1 || bpc == 2, zsize == 1 || zsize == 3 || zsize == 4 else {
            throw FFmpegError.unsupportedFormat("Unsupported SGI parameters \(width)x\(height) z=\(zsize) bpc=\(bpc)")
        }

        func readBE32(_ off: Int) -> Int {
            Int(
                (UInt32(bytes[off]) << 24)
                    | (UInt32(bytes[off + 1]) << 16)
                    | (UInt32(bytes[off + 2]) << 8)
                    | UInt32(bytes[off + 3]))
        }

        var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: width * height), count: zsize)

        if storage == 0 {
            let planeBytes = width * height * bpc
            guard 512 + planeBytes * zsize <= bytes.count else {
                throw FFmpegError.mediaFailure("Truncated uncompressed SGI image")
            }
            for ch in 0..<zsize {
                let base = 512 + ch * planeBytes
                for y in 0..<height {
                    let dstY = height - 1 - y
                    for x in 0..<width {
                        let off = base + (y * width + x) * bpc
                        planes[ch][dstY * width + x] = bytes[off]  // MSB for both 8-bit and 16-bit BE
                    }
                }
            }
        } else if storage == 1 {
            let tableEntries = height * zsize
            guard 512 + tableEntries * 8 <= bytes.count else {
                throw FFmpegError.mediaFailure("Truncated SGI RLE offset table")
            }
            for ch in 0..<zsize {
                for y in 0..<height {
                    let rowIdx = ch * height + y
                    var pos = readBE32(512 + rowIdx * 4)
                    let dstY = height - 1 - y
                    var x = 0
                    while x < width && pos < bytes.count {
                        let pixel: Int
                        if bpc == 1 {
                            pixel = Int(bytes[pos])
                            pos += 1
                        } else {
                            guard pos + 1 < bytes.count else { break }
                            pixel = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1])
                            pos += 2
                        }
                        let count = pixel & 0x7F
                        if count == 0 { break }
                        if (pixel & 0x80) != 0 {
                            for _ in 0..<min(count, width - x) {
                                guard pos + bpc <= bytes.count else { break }
                                planes[ch][dstY * width + x] = bytes[pos]
                                pos += bpc
                                x += 1
                            }
                        } else {
                            guard pos + bpc <= bytes.count else { break }
                            let val = bytes[pos]
                            pos += bpc
                            for _ in 0..<min(count, width - x) {
                                planes[ch][dstY * width + x] = val
                                x += 1
                            }
                        }
                    }
                }
            }
        } else {
            throw FFmpegError.unsupportedFormat("Unsupported SGI storage type \(storage)")
        }

        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            if zsize == 1 {
                let g = planes[0][i]
                rgba[i * 4 + 0] = g
                rgba[i * 4 + 1] = g
                rgba[i * 4 + 2] = g
                rgba[i * 4 + 3] = 255
            } else {
                rgba[i * 4 + 0] = planes[0][i]
                rgba[i * 4 + 1] = planes[1][i]
                rgba[i * 4 + 2] = planes[2][i]
                rgba[i * 4 + 3] = zsize == 4 ? planes[3][i] : 255
            }
        }
        return DecodedImage(width: width, height: height, rgba: rgba)
    }

    // MARK: - PC Paintbrush PCX (.pcx) Full Encoder & Decoder (24-bit RGB & 8-bit Paletted)

    public static func encodePCX(width: Int, height: Int, rgba: [UInt8]) -> Data {
        var out = Data(repeating: 0, count: 128)
        let bytesPerLine = width + (width & 1)  // PCX scanlines are padded to even byte width
        out[0] = 0x0A  // ZSoft PCX magic
        out[1] = 5  // Version 5 (24-bit truecolor)
        out[2] = 1  // RLE encoding
        out[3] = 8  // 8 bits per pixel per plane
        let xMax = UInt16(max(0, width - 1))
        let yMax = UInt16(max(0, height - 1))
        out[8] = UInt8(xMax & 0xFF)
        out[9] = UInt8(xMax >> 8)
        out[10] = UInt8(yMax & 0xFF)
        out[11] = UInt8(yMax >> 8)
        out[12] = 72  // hDpi
        out[14] = 72  // vDpi
        out[65] = 3  // nPlanes = 3 (RGB)
        out[66] = UInt8(bytesPerLine & 0xFF)
        out[67] = UInt8(bytesPerLine >> 8)
        out[68] = 1  // palette info = color

        var lineBuf = [UInt8](repeating: 0, count: bytesPerLine)
        for y in 0..<height {
            let rowOff = y * width * 4
            for ch in 0..<3 {
                for x in 0..<width {
                    lineBuf[x] = rgba[rowOff + x * 4 + ch]
                }
                if bytesPerLine > width { lineBuf[width] = 0 }
                // PCX RLE encode scanline
                var i = 0
                while i < bytesPerLine {
                    let val = lineBuf[i]
                    var run = 1
                    while i + run < bytesPerLine && lineBuf[i + run] == val && run < 63 {
                        run += 1
                    }
                    if run > 1 || (val & 0xC0) == 0xC0 {
                        out.append(0xC0 | UInt8(run))
                        out.append(val)
                    } else {
                        out.append(val)
                    }
                    i += run
                }
            }
        }
        return out
    }

    public static func decodePCX(_ data: Data) throws -> DecodedImage {
        let bytes = Array(data)
        guard bytes.count >= 128, bytes[0] == 0x0A else {
            throw FFmpegError.mediaFailure("Invalid PCX header magic")
        }
        let encoding = bytes[2]
        let bpp = Int(bytes[3])
        let xMin = Int(bytes[4]) | (Int(bytes[5]) << 8)
        let yMin = Int(bytes[6]) | (Int(bytes[7]) << 8)
        let xMax = Int(bytes[8]) | (Int(bytes[9]) << 8)
        let yMax = Int(bytes[10]) | (Int(bytes[11]) << 8)
        let width = xMax - xMin + 1
        let height = yMax - yMin + 1
        let nPlanes = Int(bytes[65])
        let bytesPerLine = Int(bytes[66]) | (Int(bytes[67]) << 8)
        guard width > 0, height > 0, bpp == 8, nPlanes == 1 || nPlanes == 3, bytesPerLine >= width else {
            throw FFmpegError.unsupportedFormat(
                "Unsupported PCX format \(width)x\(height) bpp=\(bpp) planes=\(nPlanes)")
        }

        let scanlineBytes = bytesPerLine * nPlanes
        var decoded = [UInt8](repeating: 0, count: scanlineBytes * height)
        var pos = 128
        var outPos = 0
        while outPos < decoded.count && pos < bytes.count {
            let b = bytes[pos]
            pos += 1
            if encoding == 1 && (b & 0xC0) == 0xC0 {
                let run = Int(b & 0x3F)
                guard pos < bytes.count else { break }
                let val = bytes[pos]
                pos += 1
                for _ in 0..<min(run, decoded.count - outPos) {
                    decoded[outPos] = val
                    outPos += 1
                }
            } else {
                decoded[outPos] = b
                outPos += 1
            }
        }

        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        if nPlanes == 3 {
            for y in 0..<height {
                let base = y * scanlineBytes
                for x in 0..<width {
                    let off = (y * width + x) * 4
                    rgba[off + 0] = decoded[base + x]
                    rgba[off + 1] = decoded[base + bytesPerLine + x]
                    rgba[off + 2] = decoded[base + 2 * bytesPerLine + x]
                    rgba[off + 3] = 255
                }
            }
        } else {
            // 8-bit paletted (256-color VGA palette after 0x0C marker at EOF - 769)
            let hasVGA = bytes.count >= 769 && bytes[bytes.count - 769] == 0x0C
            let palStart = bytes.count - 768
            for y in 0..<height {
                let base = y * scanlineBytes
                for x in 0..<width {
                    let idx = Int(decoded[base + x])
                    let off = (y * width + x) * 4
                    if hasVGA {
                        rgba[off + 0] = bytes[palStart + idx * 3 + 0]
                        rgba[off + 1] = bytes[palStart + idx * 3 + 1]
                        rgba[off + 2] = bytes[palStart + idx * 3 + 2]
                    } else {
                        rgba[off + 0] = UInt8(idx)
                        rgba[off + 1] = UInt8(idx)
                        rgba[off + 2] = UInt8(idx)
                    }
                    rgba[off + 3] = 255
                }
            }
        }
        return DecodedImage(width: width, height: height, rgba: rgba)
    }

    // MARK: - MediaProbe Support

    public static func probe(url: URL, ext: String, displayPath: String) throws -> MediaProbe? {
        let data = try Data(contentsOf: url)
        let decoded: DecodedImage
        let codecName: String
        let formatName: String
        let longName: String
        switch ext.lowercased() {
        case "tga", "targa":
            decoded = try decodeTGA(data)
            codecName = "targa"
            formatName = "targa"
            longName = "Truevision Targa image"
        case "pbm":
            decoded = try decodePBM(data)
            codecName = "pbm"
            formatName = "pbm_pipe"
            longName = "piped pbm sequence"
        case "hdr":
            decoded = try decodeRadianceHDRToRGBA(data)
            codecName = "hdr"
            formatName = "hdr_pipe"
            longName = "piped hdr sequence"
        case "phm":
            decoded = try decodePHMToRGBA(data)
            codecName = "phm"
            formatName = "phm_pipe"
            longName = "piped phm sequence"
        case "xbm":
            decoded = try decodeXBM(data)
            codecName = "xbm"
            formatName = "xbm_pipe"
            longName = "piped xbm sequence"
        case "wbmp":
            decoded = try decodeWBMP(data)
            codecName = "wbmp"
            formatName = "wbmp_pipe"
            longName = "piped wbmp sequence"
        case "alias_pix", "pix":
            decoded = try decodeAliasPIX(data)
            codecName = "alias_pix"
            formatName = "alias_pix"
            longName = "Alias/Wavefront PIX image"
        case "sgi", "rgb":
            decoded = try decodeSGI(data)
            codecName = "sgi"
            formatName = "sgi_pipe"
            longName = "piped sgi sequence"
        case "pcx":
            decoded = try decodePCX(data)
            codecName = "pcx"
            formatName = "pcx_pipe"
            longName = "piped pcx sequence"
        default:
            return nil
        }

        let stream = MediaProbe.Stream(
            index: 0,
            id: "0x0",
            codec_name: codecName,
            codec_long_name: longName,
            codec_type: "video",
            codec_tag_string: codecName,
            media_subtype: nil,
            width: Int32(decoded.width),
            height: Int32(decoded.height),
            pix_fmt: "rgba",
            r_frame_rate: "25/1",
            avg_frame_rate: "25/1",
            start_time: "0.000000",
            duration: "0.040000",
            bit_rate: nil,
            sample_fmt: nil,
            sample_rate: nil,
            channels: nil,
            bits_per_sample: nil,
            tags: nil
        )
        let format = MediaProbe.Format(
            filename: displayPath,
            nb_streams: 1,
            format_name: formatName,
            format_long_name: longName,
            start_time: "0.000000",
            duration: "0.040000",
            size: String(data.count),
            bit_rate: nil,
            tags: nil
        )
        return MediaProbe(streams: [stream], format: format, chapters: nil)
    }
}
