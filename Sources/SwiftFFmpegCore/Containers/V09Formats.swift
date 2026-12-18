import Foundation

/// Pure-Swift v0.9 formats:
/// Farbfeld 16-bit RGBA (`farbfeld`), PBM (`pbm`), SGI (`sgi`), PCX (`pcx`),
/// IFF/8SVX (`iff`), Lego Mindstorms RSO (`rso`), and MicroDVD (`microdvd`) subtitles.
public enum V09Formats {

    // MARK: - Farbfeld 16-bit RGBA Image

    public struct FarbfeldImage: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let rgba16: [UInt16]

        public init(width: Int, height: Int, rgba16: [UInt16]) {
            self.width = width
            self.height = height
            self.rgba16 = rgba16
        }
    }

    public static func encodeFarbfeld(_ img: FarbfeldImage) -> Data {
        var out = Data()
        out.append(contentsOf: "farbfeld".utf8)
        func appendBE32(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        appendBE32(UInt32(img.width))
        appendBE32(UInt32(img.height))
        for sample in img.rgba16 {
            var be = sample.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        return out
    }

    public static func decodeFarbfeld(_ data: Data) throws -> FarbfeldImage {
        guard data.count >= 16, data.starts(with: Data("farbfeld".utf8)) else {
            throw FFmpegError.invalidArguments("Invalid Farbfeld magic")
        }
        func readBE32(_ off: Int) -> Int {
            Int(
                (UInt32(data[off]) << 24) | (UInt32(data[off + 1]) << 16)
                    | (UInt32(data[off + 2]) << 8) | UInt32(data[off + 3]))
        }
        let w = readBE32(8)
        let h = readBE32(12)
        let expected = 16 + w * h * 8
        guard w > 0 && h > 0 && data.count >= expected else {
            throw FFmpegError.invalidArguments("Truncated Farbfeld image")
        }
        var samples = [UInt16](repeating: 0, count: w * h * 4)
        for i in 0..<samples.count {
            let off = 16 + i * 2
            samples[i] = (UInt16(data[off]) << 8) | UInt16(data[off + 1])
        }
        return FarbfeldImage(width: w, height: h, rgba16: samples)
    }

    public static func probeFarbfeld(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let img = try decodeFarbfeld(data)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "farbfeld", codec_long_name: "Farbfeld 16-bit RGBA image",
            codec_type: "video", codec_tag_string: "ff", media_subtype: nil,
            width: Int32(img.width), height: Int32(img.height), pix_fmt: "rgba64be",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "farbfeld",
            format_long_name: "Farbfeld image", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - PBM (Portable BitMap P4 Binary)

    public static func encodePBM(width: Int, height: Int, bits: [Bool]) -> Data {
        var out = Data("P4\n\(width) \(height)\n".utf8)
        let rowBytes = (width + 7) / 8
        for y in 0..<height {
            for bx in 0..<rowBytes {
                var byte: UInt8 = 0
                for bit in 0..<8 {
                    let x = bx * 8 + bit
                    if x < width && bits[y * width + x] {
                        byte |= (1 << (7 - bit))
                    }
                }
                out.append(byte)
            }
        }
        return out
    }

    public static func probePBM(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.starts(with: Data("P4".utf8)) || data.starts(with: Data("P1".utf8)) else {
            throw FFmpegError.invalidArguments("Invalid PBM magic")
        }
        let headerText = String(decoding: data.prefix(64), as: UTF8.self)
        let tokens = headerText.split(whereSeparator: { $0.isWhitespace })
        let w = tokens.count > 1 ? (Int(tokens[1]) ?? 0) : 0
        let h = tokens.count > 2 ? (Int(tokens[2]) ?? 0) : 0
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "pbm", codec_long_name: "PBM (Portable BitMap) image",
            codec_type: "video", codec_tag_string: "pbm", media_subtype: nil,
            width: Int32(w), height: Int32(h), pix_fmt: "monob",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "pbm_pipe",
            format_long_name: "piped pbm sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - SGI, PCX, IFF, RSO Probers

    public static func probeSGI(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 12, data[0] == 0x01, data[1] == 0xDA else {
            throw FFmpegError.invalidArguments("Invalid SGI magic")
        }
        let w = (Int(data[6]) << 8) | Int(data[7])
        let h = (Int(data[8]) << 8) | Int(data[9])
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "sgi", codec_long_name: "SGI image",
            codec_type: "video", codec_tag_string: "sgi", media_subtype: nil,
            width: Int32(w), height: Int32(h), pix_fmt: "rgb24",
            r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
            duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "sgi_pipe",
            format_long_name: "piped sgi sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    public static func probePCX(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 128, data[0] == 0x0A else {
            throw FFmpegError.invalidArguments("Invalid PCX magic")
        }
        let xMin = Int(data[4]) | (Int(data[5]) << 8)
        let yMin = Int(data[6]) | (Int(data[7]) << 8)
        let xMax = Int(data[8]) | (Int(data[9]) << 8)
        let yMax = Int(data[10]) | (Int(data[11]) << 8)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "pcx", codec_long_name: "PC Paintbrush PCX image",
            codec_type: "video", codec_tag_string: "pcx", media_subtype: nil,
            width: Int32(max(0, xMax - xMin + 1)), height: Int32(max(0, yMax - yMin + 1)),
            pix_fmt: "rgb24", r_frame_rate: "25/1", avg_frame_rate: "25/1",
            start_time: "0.000000", duration: nil, bit_rate: nil, sample_fmt: nil,
            sample_rate: nil, channels: nil, bits_per_sample: nil,
            nb_read_frames: "1", nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "pcx_pipe",
            format_long_name: "piped pcx sequence", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    public static func probeIFF(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 12, data.starts(with: Data("FORM".utf8)) else {
            throw FFmpegError.invalidArguments("Invalid IFF FORM magic")
        }
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "iff",
            format_long_name: "IFF (Interchange File Format)", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - MicroDVD (.sub) Subtitle Parser & Serializer

    public struct MicroDVDCue: Sendable, Equatable {
        public let startFrame: Int
        public let endFrame: Int
        public let text: String
    }

    public static func parseMicroDVD(_ content: String) -> [MicroDVDCue] {
        var cues: [MicroDVDCue] = []
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("{"),
                let c1 = line.firstIndex(of: "}"),
                let sFrame = Int(line[line.index(after: line.startIndex)..<c1])
            else { continue }
            let rest = line[line.index(after: c1)...]
            guard rest.hasPrefix("{"),
                let c2 = rest.firstIndex(of: "}"),
                let eFrame = Int(rest[rest.index(after: rest.startIndex)..<c2])
            else { continue }
            let text = String(rest[rest.index(after: c2)...])
            cues.append(MicroDVDCue(startFrame: sFrame, endFrame: eFrame, text: text))
        }
        return cues
    }

    public static func serializeMicroDVD(_ cues: [MicroDVDCue]) -> String {
        cues.map { "{\($0.startFrame)}{\($0.endFrame)}\($0.text)" }.joined(separator: "\n") + "\n"
    }
}
