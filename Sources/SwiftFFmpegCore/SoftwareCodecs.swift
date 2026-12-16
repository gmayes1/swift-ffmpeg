import Foundation

/// Pure-Swift software codec bitstream parsers & container/frame utilities for codecs not natively
/// provided by Apple's frameworks: VP8, VP9, AV1 (OBU), Vorbis, Theora, DTS, TrueHD, and IVF.
public enum SoftwareCodecs {
    // MARK: - IVF Container (VP8 / VP9 / AV1)

    public struct IVFHeader: Sendable, Equatable {
        public let fourCC: String
        public let width: Int
        public let height: Int
        public let timebaseDen: UInt32
        public let timebaseNum: UInt32
        public let frameCount: UInt32
    }

    public static func encodeIVF(header: IVFHeader, frames: [(pts: UInt64, data: Data)]) -> Data {
        var out = Data(capacity: 32 + frames.reduce(0) { $0 + 12 + $1.data.count })
        out.append(contentsOf: "DKIF".utf8)
        appendLE16(&out, 0)  // version
        appendLE16(&out, 32)  // header length
        let fcc = String(header.fourCC.prefix(4)).padding(toLength: 4, withPad: " ", startingAt: 0)
        out.append(contentsOf: fcc.utf8)
        appendLE16(&out, UInt16(clamping: header.width))
        appendLE16(&out, UInt16(clamping: header.height))
        appendLE32(&out, header.timebaseDen)
        appendLE32(&out, header.timebaseNum)
        appendLE32(&out, UInt32(frames.count))
        appendLE32(&out, 0)

        for frame in frames {
            appendLE32(&out, UInt32(frame.data.count))
            appendLE64(&out, frame.pts)
            out.append(frame.data)
        }
        return out
    }

    public static func parseIVF(url: URL) throws -> (header: IVFHeader, frameCount: Int) {
        let data = try Data(contentsOf: url)
        let b = Array(data)
        guard b.count >= 32, String(decoding: b[0..<4], as: UTF8.self) == "DKIF" else {
            throw FFmpegError.mediaFailure("Invalid IVF (DKIF) header.")
        }
        let fourCC = String(decoding: b[8..<12], as: UTF8.self)
        let width = Int(UInt16(b[12]) | (UInt16(b[13]) << 8))
        let height = Int(UInt16(b[14]) | (UInt16(b[15]) << 8))
        let tbDen = readLE32(b, 16)
        let tbNum = readLE32(b, 20)
        let declaredFrames = readLE32(b, 24)

        var pos = 32
        var count = 0
        while pos + 12 <= b.count {
            let sz = Int(readLE32(b, pos))
            pos += 12 + sz
            if pos <= b.count { count += 1 }
        }
        return (
            IVFHeader(
                fourCC: fourCC, width: width, height: height,
                timebaseDen: tbDen, timebaseNum: tbNum, frameCount: declaredFrames
            ),
            count
        )
    }

    public static func probeIVF(url: URL, displayPath: String) throws -> MediaProbe {
        let (hdr, count) = try parseIVF(url: url)
        let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let codecName: String =
            switch hdr.fourCC.uppercased() {
            case "VP80": "vp8"
            case "VP90": "vp9"
            case "AV01": "av1"
            default: hdr.fourCC.lowercased()
            }
        let fps = (hdr.timebaseNum > 0) ? "\(hdr.timebaseDen)/\(hdr.timebaseNum)" : "30/1"
        let stream = MediaProbe.Stream(
            index: 0, id: "0x0", codec_name: codecName, codec_long_name: "IVF \(codecName.uppercased())",
            codec_type: "video", codec_tag_string: hdr.fourCC, media_subtype: hdr.fourCC,
            width: Int32(hdr.width), height: Int32(hdr.height), pix_fmt: "yuv420p",
            r_frame_rate: fps, avg_frame_rate: fps,
            start_time: "0.000000", duration: nil, bit_rate: nil,
            sample_fmt: nil, sample_rate: nil, channels: nil, bits_per_sample: nil,
            nb_read_frames: "\(count)", tags: nil
        )
        return MediaProbe(
            streams: [stream],
            format: MediaProbe.Format(
                filename: displayPath, nb_streams: 1,
                format_name: "ivf", format_long_name: "On2 IVF",
                start_time: "0.000000", duration: nil, size: fileSize.map(String.init),
                bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - VP8 (RFC 6386) Keyframe Header

    public struct VP8FrameInfo: Sendable, Equatable {
        public let isKeyframe: Bool
        public let version: UInt8
        public let width: Int
        public let height: Int
    }

    public static func parseVP8KeyframeHeader(_ data: Data) throws -> VP8FrameInfo {
        let b = Array(data)
        guard b.count >= 10 else { throw FFmpegError.mediaFailure("VP8 frame too short.") }
        let tag = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16)
        let isKeyframe = (tag & 1) == 0
        let version = UInt8((tag >> 1) & 0x07)
        guard isKeyframe, b[3] == 0x9D, b[4] == 0x01, b[5] == 0x2A else {
            throw FFmpegError.mediaFailure("Not a VP8 keyframe (missing 0x9D 0x01 0x2A start code).")
        }
        let width = Int((UInt16(b[6]) | (UInt16(b[7]) << 8)) & 0x3FFF)
        let height = Int((UInt16(b[8]) | (UInt16(b[9]) << 8)) & 0x3FFF)
        return VP8FrameInfo(isKeyframe: true, version: version, width: width, height: height)
    }

    // MARK: - AV1 OBU Header Parser

    public struct AV1OBU: Sendable, Equatable {
        public let type: UInt8
        public let hasExtension: Bool
        public let payload: Data
    }

    public static func parseAV1OBUs(_ data: Data) throws -> [AV1OBU] {
        let b = Array(data)
        var pos = 0
        var obus: [AV1OBU] = []
        while pos < b.count {
            let header = b[pos]
            pos += 1
            let obuType = (header >> 3) & 0x0F
            let hasExt = (header & 0x04) != 0
            let hasSize = (header & 0x02) != 0
            if hasExt {
                guard pos < b.count else { break }
                pos += 1
            }
            let payloadSize: Int
            if hasSize {
                var val = 0
                var shift = 0
                while pos < b.count {
                    let byte = b[pos]
                    pos += 1
                    val |= Int(byte & 0x7F) << shift
                    if (byte & 0x80) == 0 { break }
                    shift += 7
                }
                payloadSize = val
            } else {
                payloadSize = b.count - pos
            }
            let end = min(b.count, pos + payloadSize)
            obus.append(AV1OBU(type: obuType, hasExtension: hasExt, payload: Data(b[pos..<end])))
            pos = end
        }
        return obus
    }

    // MARK: - Vorbis & Theora Identification Headers

    public struct VorbisInfo: Sendable, Equatable {
        public let channels: Int
        public let sampleRate: Int
        public let bitrateNominal: Int
    }

    public static func parseVorbisIDHeader(_ data: Data) throws -> VorbisInfo {
        let b = Array(data)
        guard b.count >= 30, b[0] == 0x01, String(decoding: b[1..<7], as: UTF8.self) == "vorbis" else {
            throw FFmpegError.mediaFailure("Invalid Vorbis identification header.")
        }
        let channels = Int(b[11])
        let sampleRate = Int(readLE32(b, 12))
        let bitrateNom = Int(Int32(bitPattern: readLE32(b, 20)))
        return VorbisInfo(channels: channels, sampleRate: sampleRate, bitrateNominal: bitrateNom)
    }

    public struct TheoraInfo: Sendable, Equatable {
        public let frameWidth: Int
        public let frameHeight: Int
        public let fpsNum: UInt32
        public let fpsDen: UInt32
    }

    public static func parseTheoraIDHeader(_ data: Data) throws -> TheoraInfo {
        let b = Array(data)
        guard b.count >= 30, b[0] == 0x80, String(decoding: b[1..<7], as: UTF8.self) == "theora" else {
            throw FFmpegError.mediaFailure("Invalid Theora identification header.")
        }
        let fw = Int(UInt16(b[10]) << 8 | UInt16(b[11])) * 16
        let fh = Int(UInt16(b[12]) << 8 | UInt16(b[13])) * 16
        let fpsNum = readBE32(b, 22)
        let fpsDen = readBE32(b, 26)
        return TheoraInfo(frameWidth: fw, frameHeight: fh, fpsNum: fpsNum, fpsDen: fpsDen)
    }

    // MARK: - DTS & TrueHD Sync Headers

    public static func detectDTSSync(_ data: Data) -> Bool {
        let b = Array(data.prefix(4))
        return b.count == 4 && b == [0x7F, 0xFE, 0x80, 0x01]
    }

    public static func detectTrueHDSync(_ data: Data) -> Bool {
        let b = Array(data.prefix(8))
        guard b.count >= 8 else { return false }
        return b[4] == 0xF8 && b[5] == 0x72 && b[6] == 0x6F && b[7] == 0xBA
    }

    private static func appendLE16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendLE32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private static func appendLE64(_ data: inout Data, _ v: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) {
            data.append(UInt8((v >> shift) & 0xFF))
        }
    }

    private static func readLE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    private static func readBE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }
}
