import Foundation

/// Pure-Swift extended container probers, `ffmetadata` INI parser/serializer,
/// Adler-32 `crc`/`framecrc` muxer formatter, and extended subtitle parsers.
public enum UniversalContainersAndSubtitles {

    // MARK: - ffmetadata INI Parser & Serializer

    public struct FFMetadataChapter: Sendable, Equatable {
        public let timebase: String
        public let start: Int64
        public let end: Int64
        public let tags: [String: String]
    }

    public struct FFMetadataDocument: Sendable, Equatable {
        public let tags: [String: String]
        public let chapters: [FFMetadataChapter]
    }

    public static func serializeFFMetadata(_ doc: FFMetadataDocument) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "=", with: "\\=")
                .replacingOccurrences(of: ";", with: "\\;")
                .replacingOccurrences(of: "#", with: "\\#")
                .replacingOccurrences(of: "\n", with: "\\\n")
        }
        var lines = [";FFMETADATA1"]
        for (k, v) in doc.tags.sorted(by: { $0.key < $1.key }) {
            lines.append("\(esc(k))=\(esc(v))")
        }
        for ch in doc.chapters {
            lines.append("[CHAPTER]")
            lines.append("TIMEBASE=\(ch.timebase)")
            lines.append("START=\(ch.start)")
            lines.append("END=\(ch.end)")
            for (k, v) in ch.tags.sorted(by: { $0.key < $1.key }) {
                lines.append("\(esc(k))=\(esc(v))")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func parseFFMetadata(_ text: String) -> FFMetadataDocument {
        var globalTags: [String: String] = [:]
        var chapters: [FFMetadataChapter] = []
        var inChapter = false
        var chTimebase = "1/1000"
        var chStart: Int64 = 0
        var chEnd: Int64 = 0
        var chTags: [String: String] = [:]

        func flushChapter() {
            if inChapter {
                chapters.append(
                    FFMetadataChapter(timebase: chTimebase, start: chStart, end: chEnd, tags: chTags))
                chTimebase = "1/1000"
                chStart = 0
                chEnd = 0
                chTags = [:]
            }
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") || line.hasPrefix("#") { continue }
            if line == "[CHAPTER]" {
                flushChapter()
                inChapter = true
                continue
            }
            if let eq = line.firstIndex(of: "=") {
                let k = String(line[..<eq])
                let v = String(line[line.index(after: eq)...])
                if inChapter {
                    switch k {
                    case "TIMEBASE": chTimebase = v
                    case "START": chStart = Int64(v) ?? 0
                    case "END": chEnd = Int64(v) ?? 0
                    default: chTags[k] = v
                    }
                } else {
                    globalTags[k] = v
                }
            }
        }
        flushChapter()
        return FFMetadataDocument(tags: globalTags, chapters: chapters)
    }

    // MARK: - Adler-32 CRC / FrameCRC

    public static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        let mod: UInt32 = 65521
        for byte in data {
            a = (a + UInt32(byte)) % mod
            b = (b + a) % mod
        }
        return (b << 16) | a
    }

    public static func formatCRCLine(_ data: Data) -> String {
        String(format: "CRC=0x%08x", adler32(data))
    }

    public static func formatFrameCRCLine(
        streamIndex: Int, dts: Int64, pts: Int64, duration: Int64, data: Data
    ) -> String {
        String(
            format: "%d, %10lld, %10lld, %8lld, %8d, 0x%08x", streamIndex, dts, pts, duration, data.count, adler32(data)
        )
    }

    // MARK: - Universal Magic-Based Container Prober

    public struct FormatSignature: Sendable {
        public let ext: String
        public let formatName: String
        public let longName: String
        public let magic: [UInt8]
        public let codecName: String
        public let codecType: String
    }

    public static let signatures: [FormatSignature] = [
        .init(
            ext: "ape", formatName: "ape", longName: "Monkey's Audio", magic: Array("MAC ".utf8), codecName: "ape",
            codecType: "audio"),
        .init(
            ext: "wv", formatName: "wv", longName: "raw WavPack", magic: Array("wvpk".utf8), codecName: "wavpack",
            codecType: "audio"),
        .init(
            ext: "tta", formatName: "tta", longName: "TTA (True Audio)", magic: Array("TTA1".utf8), codecName: "tta",
            codecType: "audio"),
        .init(
            ext: "tak", formatName: "tak", longName: "raw TAK", magic: Array("tBaK".utf8), codecName: "tak",
            codecType: "audio"),
        .init(
            ext: "dsf", formatName: "dsf", longName: "DSD Stream File (DSF)", magic: Array("DSD ".utf8),
            codecName: "dsd_lsbf", codecType: "audio"),
        .init(
            ext: "dff", formatName: "iff", longName: "DSDIFF (DSD Interchange File Format)", magic: Array("FRM8".utf8),
            codecName: "dsd_msbf", codecType: "audio"),
        .init(
            ext: "sox", formatName: "sox", longName: "SoX native", magic: Array(".SoX".utf8), codecName: "pcm_s32le",
            codecType: "audio"),
        .init(
            ext: "nist", formatName: "nistsphere", longName: "NIST SPHERE", magic: Array("NIST_1A".utf8),
            codecName: "pcm_s16le", codecType: "audio"),
        .init(
            ext: "amr", formatName: "amr", longName: "3GPP AMR", magic: Array("#!AMR\n".utf8), codecName: "amr_nb",
            codecType: "audio"),
        .init(
            ext: "rm", formatName: "rm", longName: "RealMedia", magic: Array(".RMF".utf8), codecName: "rv40",
            codecType: "video"),
        .init(
            ext: "r3d", formatName: "r3d", longName: "REDCODE R3D", magic: Array("RED1".utf8), codecName: "jpeg2000",
            codecType: "video"),
        .init(
            ext: "bik", formatName: "bink", longName: "Bink", magic: Array("BIK".utf8), codecName: "binkvideo",
            codecType: "video"),
        .init(
            ext: "smk", formatName: "smk", longName: "Smacker", magic: Array("SMK2".utf8), codecName: "smackvideo",
            codecType: "video"),
        .init(
            ext: "hdr", formatName: "hdr_pipe", longName: "Radiance HDR", magic: Array("#?RADIANCE".utf8),
            codecName: "hdr", codecType: "video"),
        .init(
            ext: "phm", formatName: "phm_pipe", longName: "Portable HalfMap", magic: Array("PH\n".utf8),
            codecName: "phm", codecType: "video"),
        .init(
            ext: "ico", formatName: "ico", longName: "Microsoft Windows ICO", magic: [0x00, 0x00, 0x01, 0x00],
            codecName: "bmp", codecType: "video"),
        .init(
            ext: "jp2", formatName: "j2k_pipe", longName: "JPEG 2000",
            magic: [0x00, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20], codecName: "jpeg2000", codecType: "video"),
        .init(
            ext: "sup", formatName: "sup", longName: "raw HDMV Presentation Graphic Stream subtitles",
            magic: [0x50, 0x47], codecName: "hdmv_pgs_subtitle", codecType: "subtitle"),
        .init(
            ext: "scc", formatName: "scc", longName: "Scenarist Closed Captions", magic: Array("Scenarist_SCC".utf8),
            codecName: "eia_608", codecType: "subtitle"),
        .init(
            ext: "smi", formatName: "sami", longName: "SAMI subtitle format", magic: Array("<SAMI>".utf8),
            codecName: "sami", codecType: "subtitle"),
        .init(
            ext: "mpl", formatName: "mpl2", longName: "MPL2 subtitles", magic: Array("[".utf8), codecName: "mpl2",
            codecType: "subtitle"),
        .init(
            ext: "ffmeta", formatName: "ffmetadata", longName: "FFmpeg metadata in text",
            magic: Array(";FFMETADATA1".utf8), codecName: "none", codecType: "data"),
    ]

    public static func probeBySignature(url: URL, ext: String) throws -> MediaProbe? {
        let all = signatures + V12CodecsAndFormats.extendedSignatures + V13CodecsAndFormats.v13Signatures
        guard let sig = all.first(where: { $0.ext == ext }) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.starts(with: sig.magic) else {
            throw FFmpegError.invalidArguments("Invalid \(sig.formatName) magic bytes")
        }
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: sig.codecName, codec_long_name: sig.longName,
            codec_type: sig.codecType, codec_tag_string: sig.ext, media_subtype: nil,
            width: nil, height: nil, pix_fmt: nil, r_frame_rate: nil, avg_frame_rate: nil,
            start_time: "0.000000", duration: nil, bit_rate: nil, sample_fmt: nil,
            sample_rate: nil, channels: nil, bits_per_sample: nil, nb_read_frames: nil,
            nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: sig.formatName,
            format_long_name: sig.longName, start_time: "0.000000", duration: nil,
            size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - MPL2 & SAMI Subtitle Parsers

    public static func parseMPL2(_ text: String) -> [(startSec: Double, endSec: Double, text: String)] {
        var res: [(Double, Double, String)] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["),
                let c1 = line.firstIndex(of: "]"),
                let s = Double(line[line.index(after: line.startIndex)..<c1])
            else { continue }
            let rest = line[line.index(after: c1)...]
            guard rest.hasPrefix("["),
                let c2 = rest.firstIndex(of: "]"),
                let e = Double(rest[rest.index(after: rest.startIndex)..<c2])
            else { continue }
            res.append((s / 10.0, e / 10.0, String(rest[rest.index(after: c2)...])))
        }
        return res
    }
}
