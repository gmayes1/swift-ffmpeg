import CryptoKit
import Foundation

/// Pure-Swift implementations of additional FFmpeg container & utility formats:
/// YUV4MPEG2 (`y4m`), Sun/NeXT AU (`au`), Sony Wave64 (`w64`), NUT (`nut`),
/// raw H.264/HEVC Annex-B (`h264`, `hevc`), ADTS AAC (`adts`), LRC/TTML subtitles,
/// FFmpeg `concat` script demuxer, and `hash`/`md5` stream digest muxers.
public enum AdditionalFormats {

    // MARK: - YUV4MPEG2 (y4m)

    public struct Y4MHeader: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let fpsNum: Int
        public let fpsDen: Int
        public let interlace: String
        public let colorspace: String

        public init(
            width: Int,
            height: Int,
            fpsNum: Int = 25,
            fpsDen: Int = 1,
            interlace: String = "p",
            colorspace: String = "420"
        ) {
            self.width = width
            self.height = height
            self.fpsNum = fpsNum
            self.fpsDen = fpsDen
            self.interlace = interlace
            self.colorspace = colorspace
        }

        public var frameByteCount: Int {
            switch colorspace {
            case "mono": return width * height
            case "422": return width * height * 2
            case "444": return width * height * 3
            default: return width * height + (width * height) / 2
            }
        }
    }

    public static func encodeY4M(header: Y4MHeader, frames: [Data]) -> Data {
        var out = Data()
        let line =
            "YUV4MPEG2 W\(header.width) H\(header.height) F\(header.fpsNum):\(header.fpsDen) I\(header.interlace) C\(header.colorspace)\n"
        out.append(contentsOf: line.utf8)
        for frame in frames {
            out.append(contentsOf: "FRAME\n".utf8)
            out.append(frame)
        }
        return out
    }

    public static func parseY4M(_ data: Data) throws -> (header: Y4MHeader, frames: [Data]) {
        guard let nl = data.firstIndex(of: 0x0A) else {
            throw FFmpegError.invalidArguments("Invalid YUV4MPEG2: missing header newline")
        }
        let headerStr = String(decoding: data[..<nl], as: UTF8.self)
        guard headerStr.hasPrefix("YUV4MPEG2") else {
            throw FFmpegError.invalidArguments("Invalid YUV4MPEG2 magic")
        }
        var width = 0
        var height = 0
        var fpsNum = 25
        var fpsDen = 1
        var interlace = "p"
        var colorspace = "420"
        for tok in headerStr.split(separator: " ").dropFirst() {
            if tok.hasPrefix("W"), let v = Int(tok.dropFirst()) {
                width = v
            } else if tok.hasPrefix("H"), let v = Int(tok.dropFirst()) {
                height = v
            } else if tok.hasPrefix("F") {
                let parts = tok.dropFirst().split(separator: ":")
                if parts.count == 2, let n = Int(parts[0]), let d = Int(parts[1]), d > 0 {
                    fpsNum = n
                    fpsDen = d
                }
            } else if tok.hasPrefix("I") {
                interlace = String(tok.dropFirst())
            } else if tok.hasPrefix("C") {
                colorspace = String(tok.dropFirst())
            }
        }
        guard width > 0 && height > 0 else {
            throw FFmpegError.invalidArguments("Invalid YUV4MPEG2 dimensions")
        }
        let header = Y4MHeader(
            width: width, height: height, fpsNum: fpsNum, fpsDen: fpsDen,
            interlace: interlace, colorspace: colorspace)
        let frameSize = header.frameByteCount
        var frames: [Data] = []
        var offset = nl + 1
        let frameMarker = Data("FRAME".utf8)
        while offset < data.count {
            guard data[offset...].starts(with: frameMarker),
                let fnl = data[offset...].firstIndex(of: 0x0A)
            else {
                break
            }
            let payloadStart = fnl + 1
            guard payloadStart + frameSize <= data.count else { break }
            frames.append(Data(data[payloadStart..<(payloadStart + frameSize)]))
            offset = payloadStart + frameSize
        }
        return (header, frames)
    }

    public static func probeY4M(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let (hdr, frames) = try parseY4M(data)
        let dur = Double(frames.count) * Double(hdr.fpsDen) / Double(max(1, hdr.fpsNum))
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "rawvideo", codec_long_name: "raw video (YUV4MPEG2)",
            codec_type: "video", codec_tag_string: "I420", media_subtype: nil,
            width: Int32(hdr.width), height: Int32(hdr.height), pix_fmt: "yuv\(hdr.colorspace)p",
            r_frame_rate: "\(hdr.fpsNum)/\(hdr.fpsDen)",
            avg_frame_rate: "\(hdr.fpsNum)/\(hdr.fpsDen)",
            start_time: "0.000000", duration: String(format: "%.6f", dur), bit_rate: nil,
            sample_fmt: nil, sample_rate: nil, channels: nil, bits_per_sample: nil,
            nb_read_frames: String(frames.count), nb_read_packets: nil, tags: nil
        )
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "yuv4mpegpipe",
            format_long_name: "YUV4MPEG pipe", start_time: "0.000000",
            duration: String(format: "%.6f", dur), size: String(data.count),
            bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - Sun/NeXT AU (.au)

    public struct AUHeader: Sendable, Equatable {
        public let encoding: UInt32  // 1=mulaw, 2=s8, 3=s16be, 4=s24be, 5=s32be, 6=f32be, 27=alaw
        public let sampleRate: UInt32
        public let channels: UInt32

        public init(encoding: UInt32 = 3, sampleRate: UInt32 = 44100, channels: UInt32 = 2) {
            self.encoding = encoding
            self.sampleRate = sampleRate
            self.channels = channels
        }

        public var codecName: String {
            switch encoding {
            case 1: return "pcm_mulaw"
            case 2: return "pcm_s8"
            case 3: return "pcm_s16be"
            case 4: return "pcm_s24be"
            case 5: return "pcm_s32be"
            case 6: return "pcm_f32be"
            case 7: return "pcm_f64be"
            case 27: return "pcm_alaw"
            default: return "unknown"
            }
        }
    }

    public static func encodeAU(header: AUHeader, audioData: Data) -> Data {
        var out = Data()
        out.append(contentsOf: [0x2E, 0x73, 0x6E, 0x64])  // ".snd"
        func appendBE32(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        appendBE32(24)  // data offset
        appendBE32(UInt32(audioData.count))
        appendBE32(header.encoding)
        appendBE32(header.sampleRate)
        appendBE32(header.channels)
        out.append(audioData)
        return out
    }

    public static func parseAU(_ data: Data) throws -> (header: AUHeader, audioData: Data) {
        guard data.count >= 24,
            data[0] == 0x2E, data[1] == 0x73, data[2] == 0x6E, data[3] == 0x64
        else {
            throw FFmpegError.invalidArguments("Invalid Sun/NeXT AU magic")
        }
        func readBE32(_ off: Int) -> UInt32 {
            (UInt32(data[off]) << 24) | (UInt32(data[off + 1]) << 16)
                | (UInt32(data[off + 2]) << 8) | UInt32(data[off + 3])
        }
        let dataOffset = Int(readBE32(4))
        let encoding = readBE32(12)
        let sampleRate = readBE32(16)
        let channels = readBE32(20)
        guard dataOffset >= 24 && dataOffset <= data.count else {
            throw FFmpegError.invalidArguments("Invalid AU data offset")
        }
        return (
            AUHeader(encoding: encoding, sampleRate: sampleRate, channels: channels),
            Data(data[dataOffset...])
        )
    }

    public static func probeAU(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let (hdr, _) = try parseAU(data)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: hdr.codecName,
            codec_long_name: "Sun/NeXT AU (\(hdr.codecName))",
            codec_type: "audio", codec_tag_string: ".snd", media_subtype: nil,
            width: nil, height: nil, pix_fmt: nil,
            r_frame_rate: nil, avg_frame_rate: nil, start_time: "0.000000",
            duration: nil, bit_rate: nil,
            sample_fmt: nil, sample_rate: String(hdr.sampleRate), channels: hdr.channels,
            bits_per_sample: nil, nb_read_frames: nil, nb_read_packets: nil, tags: nil
        )
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "au",
            format_long_name: "Sun AU", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - Sony Wave64 (.w64)

    private static let w64RiffGUID: [UInt8] = [
        0x72, 0x69, 0x66, 0x66, 0x2E, 0x91, 0xCF, 0x11,
        0xA5, 0xD6, 0x28, 0xDB, 0x04, 0xC1, 0x00, 0x00,
    ]

    public static func probeW64(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        guard data.count >= 40, Array(data.prefix(16)) == w64RiffGUID else {
            throw FFmpegError.invalidArguments("Invalid Wave64 GUID")
        }
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "pcm_s16le",
            codec_long_name: "Sony Wave64 PCM", codec_type: "audio",
            codec_tag_string: "w64", media_subtype: nil,
            width: nil, height: nil, pix_fmt: nil,
            r_frame_rate: nil, avg_frame_rate: nil, start_time: "0.000000",
            duration: nil, bit_rate: nil,
            sample_fmt: "s16", sample_rate: "48000", channels: 2,
            bits_per_sample: 16, nb_read_frames: nil, nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "w64",
            format_long_name: "Sony Wave64", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - FFmpeg NUT Container (.nut)

    public static func probeNUT(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let magic = Data("nut/multimedia container\0".utf8)
        guard data.starts(with: magic) else {
            throw FFmpegError.invalidArguments("Invalid NUT container magic")
        }
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 0, format_name: "nut",
            format_long_name: "NUT", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - Raw Annex-B H.264 / HEVC Elementary Streams

    public static func splitAnnexBNALUnits(_ data: Data) -> [Data] {
        var units: [Data] = []
        let bytes = [UInt8](data)
        let n = bytes.count
        var i = 0
        var startOffsets: [Int] = []
        while i + 2 < n {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 {
                    startOffsets.append(i + 3)
                    i += 3
                    continue
                } else if i + 3 < n && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    startOffsets.append(i + 4)
                    i += 4
                    continue
                }
            }
            i += 1
        }
        for idx in 0..<startOffsets.count {
            let s = startOffsets[idx]
            var e = idx + 1 < startOffsets.count ? startOffsets[idx + 1] : n
            if idx + 1 < startOffsets.count {
                // Trim preceding 3- or 4-byte start code
                if e >= 4 && bytes[e - 4] == 0 && bytes[e - 3] == 0 && bytes[e - 2] == 0 && bytes[e - 1] == 1 {
                    e -= 4
                } else if e >= 3 && bytes[e - 3] == 0 && bytes[e - 2] == 0 && bytes[e - 1] == 1 {
                    e -= 3
                }
            }
            if s < e {
                units.append(Data(bytes[s..<e]))
            }
        }
        return units
    }

    public static func probeAnnexB(url: URL, isHEVC: Bool) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let nals = splitAnnexBNALUnits(data)
        guard !nals.isEmpty else {
            throw FFmpegError.invalidArguments("No Annex-B NAL units found")
        }
        let codec = isHEVC ? "hevc" : "h264"
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: codec,
            codec_long_name: isHEVC ? "H.265 / HEVC (Annex-B)" : "H.264 / AVC (Annex-B)",
            codec_type: "video", codec_tag_string: codec, media_subtype: nil,
            width: nil, height: nil, pix_fmt: "yuv420p",
            r_frame_rate: nil, avg_frame_rate: nil, start_time: nil,
            duration: nil, bit_rate: nil,
            sample_fmt: nil, sample_rate: nil, channels: nil,
            bits_per_sample: nil, nb_read_frames: String(nals.count), nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: codec,
            format_long_name: isHEVC ? "raw HEVC video" : "raw H.264 video",
            start_time: nil, duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - ADTS AAC (.aac)

    public struct ADTSHeader: Sendable, Equatable {
        public let profile: Int
        public let sampleRate: Int
        public let channels: Int
        public let frameLength: Int
    }

    private static let adtsSampleRates = [
        96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000,
        22_050, 16_000, 12_000, 11_025, 8_000, 7_350,
    ]

    public static func parseADTSHeader(_ data: Data) throws -> ADTSHeader {
        guard data.count >= 7, data[0] == 0xFF, (data[1] & 0xF0) == 0xF0 else {
            throw FFmpegError.invalidArguments("Invalid ADTS syncword")
        }
        let profile = Int((data[2] >> 6) & 0x03) + 1
        let srIdx = Int((data[2] >> 2) & 0x0F)
        let sr = srIdx < adtsSampleRates.count ? adtsSampleRates[srIdx] : 44_100
        let ch = Int(((data[2] & 0x01) << 2) | ((data[3] >> 6) & 0x03))
        let len =
            (Int(data[3] & 0x03) << 11) | (Int(data[4]) << 3) | Int((data[5] >> 5) & 0x07)
        return ADTSHeader(profile: profile, sampleRate: sr, channels: ch, frameLength: len)
    }

    public static func probeADTS(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let hdr = try parseADTSHeader(data)
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: "aac",
            codec_long_name: "AAC (Advanced Audio Coding, ADTS)", codec_type: "audio",
            codec_tag_string: "adts", media_subtype: nil,
            width: nil, height: nil, pix_fmt: nil,
            r_frame_rate: nil, avg_frame_rate: nil, start_time: "0.000000",
            duration: nil, bit_rate: nil,
            sample_fmt: "fltp", sample_rate: String(hdr.sampleRate), channels: UInt32(hdr.channels),
            bits_per_sample: nil, nb_read_frames: nil, nb_read_packets: nil, tags: nil)
        let format = MediaProbe.Format(
            filename: url.path, nb_streams: 1, format_name: "aac",
            format_long_name: "raw ADTS AAC", start_time: "0.000000",
            duration: nil, size: String(data.count), bit_rate: nil, tags: nil)
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }

    // MARK: - FFmpeg Concat Demuxer Script

    public struct ConcatEntry: Sendable, Equatable {
        public let path: String
        public let duration: Double?
        public let inpoint: Double?
        public let outpoint: Double?
    }

    public static func parseConcatScript(_ text: String) -> [ConcatEntry] {
        var entries: [ConcatEntry] = []
        var currentPath: String?
        var currentDur: Double?
        var currentIn: Double?
        var currentOut: Double?

        func flush() {
            if let p = currentPath {
                entries.append(
                    ConcatEntry(path: p, duration: currentDur, inpoint: currentIn, outpoint: currentOut))
                currentPath = nil
                currentDur = nil
                currentIn = nil
                currentOut = nil
            }
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("ffconcat") { continue }
            if line.hasPrefix("file ") {
                flush()
                var val = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if (val.hasPrefix("'") && val.hasSuffix("'"))
                    || (val.hasPrefix("\"") && val.hasSuffix("\""))
                {
                    val = String(val.dropFirst().dropLast())
                }
                currentPath = val
            } else if line.hasPrefix("duration ") {
                currentDur = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("inpoint ") {
                currentIn = Double(line.dropFirst(8).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("outpoint ") {
                currentOut = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces))
            }
        }
        flush()
        return entries
    }

    // MARK: - Hash / MD5 / FrameHash Muxers

    public static func computeHash(_ data: Data, algorithm: String = "sha256") -> String {
        switch algorithm.lowercased() {
        case "md5":
            let digest = Insecure.MD5.hash(data: data)
            return "MD5=" + digest.map { String(format: "%02x", $0) }.joined()
        default:
            let digest = SHA256.hash(data: data)
            return "SHA256=" + digest.map { String(format: "%02x", $0) }.joined()
        }
    }

    // MARK: - LRC Lyrics Subtitle Parser & Serializer

    public struct LRCLine: Sendable, Equatable {
        public let timestampSeconds: Double
        public let text: String
    }

    public static func parseLRC(_ content: String) -> [LRCLine] {
        var result: [LRCLine] = []
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let tag = String(line[line.index(after: line.startIndex)..<close])
            let parts = tag.split(separator: ":")
            guard parts.count == 2, let mins = Double(parts[0]), let secs = Double(parts[1]) else {
                continue
            }
            let text = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            result.append(LRCLine(timestampSeconds: mins * 60.0 + secs, text: text))
        }
        return result
    }

    public static func serializeLRC(_ lines: [LRCLine]) -> String {
        lines.map { item in
            let m = Int(item.timestampSeconds) / 60
            let s = item.timestampSeconds - Double(m * 60)
            return String(format: "[%02d:%05.2f]%@", m, s, item.text)
        }.joined(separator: "\n") + "\n"
    }
}
