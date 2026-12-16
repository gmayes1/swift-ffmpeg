import Foundation

/// Pure-Swift v1.0 formats:
/// PFM (Portable FloatMap HDR), PSD (Photoshop), DDS (DirectDraw Surface),
/// OpenEXR, SMPTE DPX, FITS, XBM, GXF, and YouTube SBV subtitles.
public enum V10Formats {

    // MARK: - PFM (Portable FloatMap 32-bit Float HDR)

    public struct PFMImage: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let isColor: Bool
        public let pixels: [Float]

        public init(width: Int, height: Int, isColor: Bool = true, pixels: [Float]) {
            self.width = width
            self.height = height
            self.isColor = isColor
            self.pixels = pixels
        }
    }

    public static func encodePFM(_ img: PFMImage) -> Data {
        let magic = img.isColor ? "PF" : "Pf"
        var out = Data("\(magic)\n\(img.width) \(img.height)\n-1.0\n".utf8)
        for v in img.pixels {
            var bits = v.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        }
        return out
    }

    public static func decodePFM(_ data: Data) throws -> PFMImage {
        let bytes = [UInt8](data)
        var nlIndices: [Int] = []
        for (i, b) in bytes.enumerated() where b == 0x0A {
            nlIndices.append(i)
            if nlIndices.count == 3 { break }
        }
        guard nlIndices.count == 3 else {
            throw FFmpegError.invalidArguments("Invalid PFM header")
        }
        let magic = String(decoding: bytes[0..<nlIndices[0]], as: UTF8.self)
        guard magic == "PF" || magic == "Pf" else {
            throw FFmpegError.invalidArguments("Invalid PFM magic")
        }
        let dims = String(decoding: bytes[(nlIndices[0] + 1)..<nlIndices[1]], as: UTF8.self)
            .split(separator: " ")
        guard dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]), w > 0, h > 0 else {
            throw FFmpegError.invalidArguments("Invalid PFM dimensions")
        }
        let scaleStr = String(decoding: bytes[(nlIndices[1] + 1)..<nlIndices[2]], as: UTF8.self)
        let scale = Double(scaleStr) ?? -1.0
        let littleEndian = scale < 0
        let isColor = magic == "PF"
        let count = w * h * (isColor ? 3 : 1)
        let start = nlIndices[2] + 1
        guard start + count * 4 <= bytes.count else {
            throw FFmpegError.invalidArguments("Truncated PFM payload")
        }
        var pixels = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let off = start + i * 4
            let raw: UInt32
            if littleEndian {
                raw =
                    UInt32(bytes[off]) | (UInt32(bytes[off + 1]) << 8)
                    | (UInt32(bytes[off + 2]) << 16) | (UInt32(bytes[off + 3]) << 24)
            } else {
                raw =
                    (UInt32(bytes[off]) << 24) | (UInt32(bytes[off + 1]) << 16)
                    | (UInt32(bytes[off + 2]) << 8) | UInt32(bytes[off + 3])
            }
            pixels[i] = Float(bitPattern: raw)
        }
        return PFMImage(width: w, height: h, isColor: isColor, pixels: pixels)
    }

    public static func probePFM(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let img = try decodePFM(data)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "pfm", codec_long_name: "PFM (Portable FloatMap) image",
            codec_type: "video", codec_tag_string: "pfm", media_subtype: nil,
            width: Int32(img.width), height: Int32(img.height),
            pix_fmt: img.isColor ? "gbrpf32le" : "grayf32le",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "pfm_pipe",
            format_long_name: "piped pfm sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - PSD, DDS, OpenEXR, DPX, FITS Probers

    public static func probePSD(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 26, data.starts(with: Data("8BPS".utf8)) else {
            throw FFmpegError.invalidArguments("Invalid PSD magic")
        }
        let h = (Int(data[14]) << 24) | (Int(data[15]) << 16) | (Int(data[16]) << 8) | Int(data[17])
        let w = (Int(data[18]) << 24) | (Int(data[19]) << 16) | (Int(data[20]) << 8) | Int(data[21])
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "psd", codec_long_name: "Photoshop PSD file",
            codec_type: "video", codec_tag_string: "8BPS", media_subtype: nil,
            width: Int32(w), height: Int32(h), pix_fmt: "rgba",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "psd_pipe",
            format_long_name: "piped psd sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    public static func probeDDS(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 128, data.starts(with: Data("DDS ".utf8)) else {
            throw FFmpegError.invalidArguments("Invalid DDS magic")
        }
        let h = Int(data[12]) | (Int(data[13]) << 8) | (Int(data[14]) << 16) | (Int(data[15]) << 24)
        let w = Int(data[16]) | (Int(data[17]) << 8) | (Int(data[18]) << 16) | (Int(data[19]) << 24)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "dds", codec_long_name: "DirectDraw Surface image",
            codec_type: "video", codec_tag_string: "DDS ", media_subtype: nil,
            width: Int32(w), height: Int32(h), pix_fmt: "rgba",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "dds_pipe",
            format_long_name: "piped dds sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    public static func probeEXR(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 8, data[0] == 0x76, data[1] == 0x2F, data[2] == 0x31, data[3] == 0x01 else {
            throw FFmpegError.invalidArguments("Invalid OpenEXR magic")
        }
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "exr_pipe",
            format_long_name: "piped exr sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [], format: format, chapters: nil, packets: nil, frames: nil)
    }

    public static func probeDPX(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 16,
            data.starts(with: Data("SDPX".utf8)) || data.starts(with: Data("XPDS".utf8))
        else {
            throw FFmpegError.invalidArguments("Invalid DPX magic")
        }
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "dpx_pipe",
            format_long_name: "piped dpx sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [], format: format, chapters: nil, packets: nil, frames: nil)
    }

    public static func probeFITS(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 80, data.starts(with: Data("SIMPLE  =".utf8)) else {
            throw FFmpegError.invalidArguments("Invalid FITS header")
        }
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "fits",
            format_long_name: "Flexible Image Transport System", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - YouTube SBV Subtitle Parser & Serializer

    public struct SBVCue: Sendable, Equatable {
        public let startSeconds: Double
        public let endSeconds: Double
        public let text: String
    }

    public static func serializeSBV(_ cues: [SBVCue]) -> String {
        func fmt(_ sec: Double) -> String {
            let totalMs = Int((sec * 1000.0).rounded())
            let h = totalMs / 3_600_000
            let m = (totalMs % 3_600_000) / 60_000
            let s = (totalMs % 60_000) / 1000
            let ms = totalMs % 1000
            return String(format: "%d:%02d:%02d.%03d", h, m, s, ms)
        }
        return cues.map { "\(fmt($0.startSeconds)),\(fmt($0.endSeconds))\n\($0.text)" }
            .joined(separator: "\n\n") + "\n"
    }
}
