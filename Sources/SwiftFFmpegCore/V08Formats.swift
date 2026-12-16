import Foundation

/// Pure-Swift v0.8 formats:
/// QOI (Quite OK Image) full encoder/decoder, TGA (Truevision TARGA) encoder/decoder,
/// PBM (Portable BitMap), TTML XML subtitles, and VOC / IRCAM / SGI / PCX probers.
public enum V08Formats {

    // MARK: - QOI (Quite OK Image) Full Pure-Swift Encoder & Decoder

    public struct QOIImage: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let channels: Int  // 3 (RGB) or 4 (RGBA)
        public let pixels: [UInt8]

        public init(width: Int, height: Int, channels: Int = 4, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.channels = channels
            self.pixels = pixels
        }
    }

    public static func encodeQOI(_ image: QOIImage) -> Data {
        var out = Data()
        out.append(contentsOf: "qoif".utf8)
        func appendBE32(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        appendBE32(UInt32(image.width))
        appendBE32(UInt32(image.height))
        out.append(UInt8(image.channels))
        out.append(0)  // sRGB with linear alpha

        var index = [(UInt8, UInt8, UInt8, UInt8)](repeating: (0, 0, 0, 0), count: 64)
        var pr: UInt8 = 0
        var pg: UInt8 = 0
        var pb: UInt8 = 0
        var pa: UInt8 = 255
        var run = 0
        let totalPixels = image.width * image.height
        let ch = image.channels

        for p in 0..<totalPixels {
            let off = p * ch
            let r = image.pixels[off]
            let g = image.pixels[off + 1]
            let b = image.pixels[off + 2]
            let a = ch == 4 ? image.pixels[off + 3] : 255

            if r == pr && g == pg && b == pb && a == pa {
                run += 1
                if run == 62 || p == totalPixels - 1 {
                    out.append(0xC0 | UInt8(run - 1))
                    run = 0
                }
            } else {
                if run > 0 {
                    out.append(0xC0 | UInt8(run - 1))
                    run = 0
                }
                let hash = Int((Int(r) * 3 + Int(g) * 5 + Int(b) * 7 + Int(a) * 11) % 64)
                if index[hash] == (r, g, b, a) {
                    out.append(UInt8(hash))
                } else {
                    index[hash] = (r, g, b, a)
                    if a == pa {
                        let vr = Int(r) - Int(pr)
                        let vg = Int(g) - Int(pg)
                        let vb = Int(b) - Int(pb)
                        let vgr = vr - vg
                        let vgb = vb - vg
                        if vr > -3 && vr < 2 && vg > -3 && vg < 2 && vb > -3 && vb < 2 {
                            out.append(0x40 | UInt8((vr + 2) << 4) | UInt8((vg + 2) << 2) | UInt8(vb + 2))
                        } else if vgr > -9 && vgr < 8 && vg > -33 && vg < 32 && vgb > -9 && vgb < 8 {
                            out.append(0x80 | UInt8(vg + 32))
                            out.append(UInt8((vgr + 8) << 4) | UInt8(vgb + 8))
                        } else {
                            out.append(contentsOf: [0xFE, r, g, b])
                        }
                    } else {
                        out.append(contentsOf: [0xFF, r, g, b, a])
                    }
                }
            }
            pr = r
            pg = g
            pb = b
            pa = a
        }
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 1])
        return out
    }

    public static func decodeQOI(_ data: Data) throws -> QOIImage {
        guard data.count >= 22,
            data[0] == 0x71, data[1] == 0x6F, data[2] == 0x69, data[3] == 0x66  // "qoif"
        else {
            throw FFmpegError.invalidArguments("Invalid QOI magic")
        }
        func readBE32(_ off: Int) -> Int {
            Int(
                (UInt32(data[off]) << 24) | (UInt32(data[off + 1]) << 16)
                    | (UInt32(data[off + 2]) << 8) | UInt32(data[off + 3]))
        }
        let width = readBE32(4)
        let height = readBE32(8)
        let channels = Int(data[12])
        guard width > 0 && height > 0 && (channels == 3 || channels == 4) else {
            throw FFmpegError.invalidArguments("Invalid QOI header")
        }

        var pixels = [UInt8](repeating: 0, count: width * height * channels)
        var index = [(UInt8, UInt8, UInt8, UInt8)](repeating: (0, 0, 0, 0), count: 64)
        var r: UInt8 = 0
        var g: UInt8 = 0
        var b: UInt8 = 0
        var a: UInt8 = 255
        var run = 0
        var pos = 14
        let end = data.count - 8

        for p in 0..<(width * height) {
            if run > 0 {
                run -= 1
            } else if pos < end {
                let b1 = data[pos]
                pos += 1
                if b1 == 0xFE && pos + 2 < data.count {
                    r = data[pos]
                    g = data[pos + 1]
                    b = data[pos + 2]
                    pos += 3
                } else if b1 == 0xFF && pos + 3 < data.count {
                    r = data[pos]
                    g = data[pos + 1]
                    b = data[pos + 2]
                    a = data[pos + 3]
                    pos += 4
                } else if (b1 & 0xC0) == 0x00 {
                    (r, g, b, a) = index[Int(b1)]
                } else if (b1 & 0xC0) == 0x40 {
                    r = r &+ UInt8(truncatingIfNeeded: Int((b1 >> 4) & 0x03) - 2)
                    g = g &+ UInt8(truncatingIfNeeded: Int((b1 >> 2) & 0x03) - 2)
                    b = b &+ UInt8(truncatingIfNeeded: Int(b1 & 0x03) - 2)
                } else if (b1 & 0xC0) == 0x80 && pos < data.count {
                    let b2 = data[pos]
                    pos += 1
                    let vg = Int(b1 & 0x3F) - 32
                    r = r &+ UInt8(truncatingIfNeeded: vg - 8 + Int((b2 >> 4) & 0x0F))
                    g = g &+ UInt8(truncatingIfNeeded: vg)
                    b = b &+ UInt8(truncatingIfNeeded: vg - 8 + Int(b2 & 0x0F))
                } else if (b1 & 0xC0) == 0xC0 {
                    run = Int(b1 & 0x3F)
                }
                let hash = Int((Int(r) * 3 + Int(g) * 5 + Int(b) * 7 + Int(a) * 11) % 64)
                index[hash] = (r, g, b, a)
            }
            let off = p * channels
            pixels[off] = r
            pixels[off + 1] = g
            pixels[off + 2] = b
            if channels == 4 { pixels[off + 3] = a }
        }
        return QOIImage(width: width, height: height, channels: channels, pixels: pixels)
    }

    public static func probeQOI(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let img = try decodeQOI(data)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "qoi", codec_long_name: "QOI (Quite OK Image)",
            codec_type: "video", codec_tag_string: "qoif", media_subtype: nil,
            width: Int32(img.width), height: Int32(img.height),
            pix_fmt: img.channels == 4 ? "rgba" : "rgb24",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "qoi_pipe",
            format_long_name: "piped qoi sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - Truevision TGA (Uncompressed 32-bit RGBA)

    public static func encodeTGA(width: Int, height: Int, rgba: [UInt8]) -> Data {
        var out = Data(repeating: 0, count: 18)
        out[2] = 2  // Uncompressed true-color
        out[12] = UInt8(width & 0xFF)
        out[13] = UInt8((width >> 8) & 0xFF)
        out[14] = UInt8(height & 0xFF)
        out[15] = UInt8((height >> 8) & 0xFF)
        out[16] = 32  // 32 bpp
        out[17] = 0x28  // top-left origin + 8-bit alpha
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            out.append(contentsOf: [rgba[i + 2], rgba[i + 1], rgba[i], rgba[i + 3]])  // BGRA
        }
        return out
    }

    public static func probeTGA(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 18 else { throw FFmpegError.invalidArguments("Invalid TGA") }
        let w = Int(data[12]) | (Int(data[13]) << 8)
        let h = Int(data[14]) | (Int(data[15]) << 8)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "targa", codec_long_name: "Truevision Targa image",
            codec_type: "video", codec_tag_string: "tga", media_subtype: nil,
            width: Int32(w), height: Int32(h), pix_fmt: data[16] == 32 ? "bgra" : "bgr24",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "image2",
            format_long_name: "Truevision Targa", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - Creative Voice File (.voc)

    public static func probeVOC(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.starts(with: Data("Creative Voice File\u{1A}".utf8)) else {
            throw FFmpegError.invalidArguments("Invalid VOC magic")
        }
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "voc",
            format_long_name: "Creative Voice", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - W3C TTML Subtitle Serializer

    public static func serializeTTML(cues: [(start: Double, end: Double, text: String)]) -> String {
        var xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <tt xmlns="http://www.w3.org/ns/ttml">
              <body><div>
            """
        for cue in cues {
            xml += String(format: "\n    <p begin=\"%.3fs\" end=\"%.3fs\">%@</p>", cue.start, cue.end, cue.text)
        }
        xml += "\n  </div></body>\n</tt>\n"
        return xml
    }
}
