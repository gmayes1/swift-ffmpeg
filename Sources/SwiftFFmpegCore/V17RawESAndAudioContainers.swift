import AVFoundation
import Accelerate
import AudioToolbox
import CoreMedia
import Foundation

/// SwiftFFmpeg v1.7 — Pure-Swift simple audio containers (`w64`, `sox`, `ircam`, `nist`, `voc`, `avr`, `pvf`, `ilbc`, `amr`/`amrnb`/`amrwb`, `vidc`)
/// and raw elementary stream (ES) muxers/demuxers (`h264`, `hevc`, `av1`, `obu`, `mjpeg`, `mpjpeg`, `adts`, `ac3`, `eac3`, `g726`, `data`).
public enum V17RawESAndAudioContainers {

    public struct DecodedAudio: Sendable {
        public let samples: [Int16]
        public let sampleRate: Int
        public let channels: Int

        public init(samples: [Int16], sampleRate: Int, channels: Int) {
            self.samples = samples
            self.sampleRate = sampleRate
            self.channels = channels
        }

        public func toWAVData() -> Data {
            let numChannels = UInt16(max(1, channels))
            let sr = UInt32(max(1, sampleRate))
            let dataBytes = UInt32(samples.count * 2)
            var out = Data(capacity: 44 + Int(dataBytes))
            out.append(contentsOf: "RIFF".utf8)
            var riffSize = (36 + dataBytes).littleEndian
            withUnsafeBytes(of: &riffSize) { out.append(contentsOf: $0) }
            out.append(contentsOf: "WAVEfmt ".utf8)
            var fmtSize = UInt32(16).littleEndian
            withUnsafeBytes(of: &fmtSize) { out.append(contentsOf: $0) }
            var audioFmt = UInt16(1).littleEndian
            withUnsafeBytes(of: &audioFmt) { out.append(contentsOf: $0) }
            var chLE = numChannels.littleEndian
            withUnsafeBytes(of: &chLE) { out.append(contentsOf: $0) }
            var srLE = sr.littleEndian
            withUnsafeBytes(of: &srLE) { out.append(contentsOf: $0) }
            var byteRate = (sr * UInt32(numChannels) * 2).littleEndian
            withUnsafeBytes(of: &byteRate) { out.append(contentsOf: $0) }
            var blockAlign = (numChannels * 2).littleEndian
            withUnsafeBytes(of: &blockAlign) { out.append(contentsOf: $0) }
            var bps = UInt16(16).littleEndian
            withUnsafeBytes(of: &bps) { out.append(contentsOf: $0) }
            out.append(contentsOf: "data".utf8)
            var dataLE = dataBytes.littleEndian
            withUnsafeBytes(of: &dataLE) { out.append(contentsOf: $0) }
            for s in samples {
                var le = s.littleEndian
                withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
            }
            return out
        }
    }

    // MARK: - Byte Helpers

    private static func u16LE(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }
    private static func u16BE(_ b: [UInt8], _ o: Int) -> UInt16 {
        (UInt16(b[o]) << 8) | UInt16(b[o + 1])
    }
    private static func u32LE(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }
    private static func u32BE(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }
    private static func u64LE(_ b: [UInt8], _ o: Int) -> UInt64 {
        UInt64(u32LE(b, o)) | (UInt64(u32LE(b, o + 4)) << 32)
    }
    private static func u64BE(_ b: [UInt8], _ o: Int) -> UInt64 {
        (UInt64(u32BE(b, o)) << 32) | UInt64(u32BE(b, o + 4))
    }
    private static func appendLE<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }
    private static func appendBE<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
    }

    // MARK: - 1. Sony Wave64 (w64)

    public static let w64RIFFGUID: [UInt8] = [
        0x72, 0x69, 0x66, 0x66, 0x2E, 0x91, 0xCF, 0x11, 0xA5, 0xD6, 0x28, 0xDB, 0x04, 0xC1, 0x00, 0x00,
    ]
    public static let w64WAVEGUID: [UInt8] = [
        0x77, 0x61, 0x76, 0x65, 0xF3, 0xAC, 0xD3, 0x11, 0x8C, 0xD1, 0x00, 0xC0, 0x4F, 0x8E, 0xDB, 0x8A,
    ]
    public static let w64FMTGUID: [UInt8] = [
        0x66, 0x6D, 0x74, 0x20, 0xF3, 0xAC, 0xD3, 0x11, 0x8C, 0xD1, 0x00, 0xC0, 0x4F, 0x8E, 0xDB, 0x8A,
    ]
    public static let w64DATAGUID: [UInt8] = [
        0x64, 0x61, 0x74, 0x61, 0xF3, 0xAC, 0xD3, 0x11, 0x8C, 0xD1, 0x00, 0xC0, 0x4F, 0x8E, 0xDB, 0x8A,
    ]

    public static func encodeW64(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let ch = UInt16(max(1, channels))
        let sr = UInt32(max(1, sampleRate))
        let fmtChunkSize: UInt64 = 24 + 16  // 16-byte GUID + 8-byte size + 16-byte WAVEFORMATEX
        let payloadBytes = UInt64(samples.count * 2)
        let dataChunkSize: UInt64 = 24 + payloadBytes
        let totalSize: UInt64 = 40 + fmtChunkSize + ((dataChunkSize + 7) & ~7)

        var out = Data(capacity: Int(totalSize))
        out.append(contentsOf: w64RIFFGUID)
        appendLE(&out, totalSize)
        out.append(contentsOf: w64WAVEGUID)
        // fmt chunk (40 bytes, already 8-byte aligned)
        out.append(contentsOf: w64FMTGUID)
        appendLE(&out, fmtChunkSize)
        appendLE(&out, UInt16(1))  // PCM
        appendLE(&out, ch)
        appendLE(&out, sr)
        appendLE(&out, sr * UInt32(ch) * 2)
        appendLE(&out, ch * 2)
        appendLE(&out, UInt16(16))
        // data chunk
        out.append(contentsOf: w64DATAGUID)
        appendLE(&out, dataChunkSize)
        for s in samples { appendLE(&out, s) }
        while out.count % 8 != 0 { out.append(0) }
        return out
    }

    public static func decodeW64(_ data: Data) throws -> DecodedAudio {
        let b = Array(data)
        guard b.count >= 40, Array(b[0..<16]) == w64RIFFGUID, Array(b[24..<40]) == w64WAVEGUID else {
            throw FFmpegError.mediaFailure("Invalid Sony Wave64 header.")
        }
        var sampleRate = 44100
        var channels = 1
        var bitsPerSample = 16
        var audioFormat: UInt16 = 1
        var samples: [Int16] = []

        var off = 40
        while off + 24 <= b.count {
            let guid = Array(b[off..<(off + 16)])
            let chunkSize = Int(u64LE(b, off + 16))
            guard chunkSize >= 24 else { break }
            let bodyStart = off + 24
            let bodyEnd = min(b.count, off + chunkSize)
            if guid == w64FMTGUID && bodyEnd - bodyStart >= 16 {
                audioFormat = u16LE(b, bodyStart)
                channels = Int(u16LE(b, bodyStart + 2))
                sampleRate = Int(u32LE(b, bodyStart + 4))
                bitsPerSample = Int(u16LE(b, bodyStart + 14))
            } else if guid == w64DATAGUID {
                let slice = b[bodyStart..<bodyEnd]
                samples = decodePCMToInt16(
                    Array(slice), bitsPerSample: bitsPerSample, isFloat: audioFormat == 3, isBigEndian: false)
            }
            off += (chunkSize + 7) & ~7
        }
        return DecodedAudio(samples: samples, sampleRate: sampleRate, channels: max(1, channels))
    }

    // MARK: - 2. SoX Native (sox)

    public static func encodeSoX(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let headerSize: UInt32 = 28  // bytes after 4-byte magic (includes hdrSize field itself: 4+8+8+4+4 = 28)
        var out = Data(capacity: 32 + samples.count * 4)
        out.append(contentsOf: ".SoX".utf8)
        appendLE(&out, headerSize)
        appendLE(&out, UInt64(samples.count))
        appendLE(&out, Double(sampleRate).bitPattern)
        appendLE(&out, UInt32(max(1, channels)))
        appendLE(&out, UInt32(0))  // comment size
        for s in samples {
            let s32 = Int32(s) << 16
            appendLE(&out, s32)
        }
        return out
    }

    public static func decodeSoX(_ data: Data) throws -> DecodedAudio {
        let b = Array(data)
        guard b.count >= 32 else { throw FFmpegError.mediaFailure("Truncated SoX header.") }
        let magic = String(decoding: b[0..<4], as: UTF8.self)
        let isBE: Bool
        if magic == ".SoX" {
            isBE = false
        } else if magic == "XoS." {
            isBE = true
        } else {
            throw FFmpegError.mediaFailure("Invalid SoX magic '\(magic)'.")
        }
        let hdrSize = Int(isBE ? u32BE(b, 4) : u32LE(b, 4))
        let srBits = isBE ? u64BE(b, 16) : u64LE(b, 16)
        let sampleRate = max(1, Int(Double(bitPattern: srBits).rounded()))
        let channels = max(1, Int(isBE ? u32BE(b, 24) : u32LE(b, 24)))
        let dataOffset = 4 + hdrSize
        guard dataOffset >= 32, dataOffset <= b.count else {
            throw FFmpegError.mediaFailure("Invalid SoX header size.")
        }
        let count = (b.count - dataOffset) / 4
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let raw = isBE ? u32BE(b, dataOffset + i * 4) : u32LE(b, dataOffset + i * 4)
            samples[i] = Int16(truncatingIfNeeded: Int32(bitPattern: raw) >> 16)
        }
        return DecodedAudio(samples: samples, sampleRate: sampleRate, channels: channels)
    }

    // MARK: - 3. Berkeley/IRCAM/CARL Sound Format (ircam)

    public static func encodeIRCAM(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        var out = Data(count: 1024)
        out.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var magic = UInt32(0x0001_A364).littleEndian  // SF_IRCAM_VAX (LE)
            var sr = Float(sampleRate).bitPattern.littleEndian
            var ch = UInt32(max(1, channels)).littleEndian
            var mode = UInt32(0x0000_0002).littleEndian  // SF_SHORT (16-bit signed PCM)
            memcpy(base, &magic, 4)
            memcpy(base.advanced(by: 4), &sr, 4)
            memcpy(base.advanced(by: 8), &ch, 4)
            memcpy(base.advanced(by: 12), &mode, 4)
        }
        for s in samples { appendLE(&out, s) }
        return out
    }

    public static func decodeIRCAM(_ data: Data) throws -> DecodedAudio {
        let b = Array(data)
        guard b.count >= 1024 else { throw FFmpegError.mediaFailure("IRCAM file shorter than 1024-byte header.") }
        let mLE = u32LE(b, 0)
        let isBE: Bool
        if mLE == 0x0001_A364 || mLE == 0x0003_A364 || mLE == 0x0004_A364 {
            isBE = false
        } else if u32BE(b, 0) == 0x0002_A364 || u32BE(b, 0) == 0x0003_A364 || u32BE(b, 0) == 0x0004_A364 {
            isBE = true
        } else {
            throw FFmpegError.mediaFailure("Invalid IRCAM magic.")
        }
        let srBits = isBE ? u32BE(b, 4) : u32LE(b, 4)
        let sampleRate = max(1, Int(Float(bitPattern: srBits).rounded()))
        let channels = max(1, Int(isBE ? u32BE(b, 8) : u32LE(b, 8)))
        let mode = isBE ? u32BE(b, 12) : u32LE(b, 12)
        let payload = Array(b[1024...])

        let samples: [Int16]
        switch mode {
        case 0x0000_0004:
            samples = decodePCMToInt16(payload, bitsPerSample: 32, isFloat: true, isBigEndian: isBE)
        case 0x0004_0004:
            samples = decodePCMToInt16(payload, bitsPerSample: 32, isFloat: false, isBigEndian: isBE)
        case 0x0001_0001:
            samples = PureSwiftAudioCodecs.decodeALaw(Data(payload))
        case 0x0002_0001:
            samples = PureSwiftAudioCodecs.decodeMuLaw(Data(payload))
        default:
            samples = decodePCMToInt16(payload, bitsPerSample: 16, isFloat: false, isBigEndian: isBE)
        }
        return DecodedAudio(samples: samples, sampleRate: sampleRate, channels: channels)
    }

    // MARK: - 4. NIST SPHERE (nist)

    public static func decodeNIST(_ data: Data) throws -> DecodedAudio {
        guard data.count >= 16,
            let prefix = String(data: data.prefix(16), encoding: .ascii),
            prefix.hasPrefix("NIST_1A")
        else {
            throw FFmpegError.mediaFailure("Invalid NIST SPHERE header.")
        }
        let lines = prefix.split(whereSeparator: \.isNewline)
        let hdrSize = lines.count >= 2 ? (Int(lines[1].trimmingCharacters(in: .whitespaces)) ?? 1024) : 1024
        guard hdrSize >= 16, hdrSize <= data.count else {
            throw FFmpegError.mediaFailure("Invalid NIST header size.")
        }
        let headerText = String(decoding: data.prefix(hdrSize), as: UTF8.self)
        var sampleRate = 16000
        var channels = 1
        var bytesPerSample = 2
        var isBE = false
        var coding = "pcm"

        for rawLine in headerText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "end_head" { break }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 3 else { continue }
            switch parts[0] {
            case "sample_rate": sampleRate = Int(parts[2]) ?? sampleRate
            case "channel_count": channels = Int(parts[2]) ?? channels
            case "sample_n_bytes": bytesPerSample = Int(parts[2]) ?? bytesPerSample
            case "sample_byte_format": isBE = (parts[2] == "10" || parts[2] == "3210")
            case "sample_coding": coding = parts[2].lowercased()
            default: break
            }
        }
        let payload = Array(data.dropFirst(hdrSize))
        let samples: [Int16]
        if coding.contains("ulaw") || coding.contains("mu-law") {
            samples = PureSwiftAudioCodecs.decodeMuLaw(Data(payload))
        } else if coding.contains("alaw") {
            samples = PureSwiftAudioCodecs.decodeALaw(Data(payload))
        } else {
            samples = decodePCMToInt16(
                payload, bitsPerSample: bytesPerSample * 8, isFloat: false, isBigEndian: isBE)
        }
        return DecodedAudio(samples: samples, sampleRate: sampleRate, channels: max(1, channels))
    }

    // MARK: - 5. Creative Voice (voc)

    public static func encodeVOC(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        var out = Data()
        out.append(contentsOf: "Creative Voice File\u{1A}".utf8)
        appendLE(&out, UInt16(26))  // header size
        appendLE(&out, UInt16(0x0114))  // version 1.20 (supports block type 9)
        appendLE(&out, UInt16(0x111F))  // ~0x0114 + 0x1234
        // Block type 9 (Extended Sound Data)
        let blockPayloadLen = 12 + samples.count * 2
        out.append(9)
        out.append(UInt8(blockPayloadLen & 0xFF))
        out.append(UInt8((blockPayloadLen >> 8) & 0xFF))
        out.append(UInt8((blockPayloadLen >> 16) & 0xFF))
        appendLE(&out, UInt32(max(1, sampleRate)))
        out.append(16)  // bits per sample
        out.append(UInt8(max(1, channels)))
        appendLE(&out, UInt16(0x0004))  // format = 16-bit signed PCM
        appendLE(&out, UInt32(0))  // reserved
        for s in samples { appendLE(&out, s) }
        out.append(0)  // Terminator block
        return out
    }

    public static func decodeVOC(_ data: Data) throws -> DecodedAudio {
        let b = Array(data)
        guard b.count >= 26, String(decoding: b[0..<19], as: UTF8.self) == "Creative Voice File" else {
            throw FFmpegError.mediaFailure("Invalid Creative Voice (VOC) header.")
        }
        var off = Int(u16LE(b, 20))
        var sampleRate = 8000
        var channels = 1
        var samples: [Int16] = []

        while off < b.count {
            let blockType = b[off]
            off += 1
            if blockType == 0 { break }
            guard off + 3 <= b.count else { break }
            let sz = Int(b[off]) | (Int(b[off + 1]) << 8) | (Int(b[off + 2]) << 16)
            off += 3
            let end = min(b.count, off + sz)
            if blockType == 1 && end - off >= 2 {
                let srDiv = Int(b[off])
                sampleRate = max(1, 1_000_000 / max(1, 256 - srDiv))
                let codec = b[off + 1]
                let body = Array(b[(off + 2)..<end])
                if codec == 0 {
                    samples.append(contentsOf: body.map { Int16((Int($0) - 128) << 8) })
                } else if codec == 6 {
                    samples.append(contentsOf: PureSwiftAudioCodecs.decodeALaw(Data(body)))
                } else if codec == 7 {
                    samples.append(contentsOf: PureSwiftAudioCodecs.decodeMuLaw(Data(body)))
                }
            } else if blockType == 9 && end - off >= 12 {
                sampleRate = max(1, Int(u32LE(b, off)))
                let bps = Int(b[off + 4])
                channels = max(1, Int(b[off + 5]))
                let fmt = u16LE(b, off + 6)
                let body = Array(b[(off + 12)..<end])
                if fmt == 6 {
                    samples.append(contentsOf: PureSwiftAudioCodecs.decodeALaw(Data(body)))
                } else if fmt == 7 {
                    samples.append(contentsOf: PureSwiftAudioCodecs.decodeMuLaw(Data(body)))
                } else if bps == 16 || fmt == 4 {
                    samples.append(
                        contentsOf: decodePCMToInt16(body, bitsPerSample: 16, isFloat: false, isBigEndian: false))
                } else {
                    samples.append(contentsOf: body.map { Int16((Int($0) - 128) << 8) })
                }
            }
            off = end
        }
        return DecodedAudio(samples: samples, sampleRate: sampleRate, channels: channels)
    }

    // MARK: - 6. Audio Visual Research (avr)

    public static func decodeAVR(_ data: Data) throws -> DecodedAudio {
        let b = Array(data)
        guard b.count >= 128, String(decoding: b[0..<4], as: UTF8.self) == "2BIT" else {
            throw FFmpegError.mediaFailure("Invalid AVR magic (expected 2BIT).")
        }
        let channels = u16BE(b, 12) == 0xFFFF ? 2 : 1
        let bits = Int(u16BE(b, 14))
        let isSigned = u16BE(b, 16) == 0xFFFF
        let sr = max(1, Int(u32BE(b, 22) & 0x00FF_FFFF))
        let payload = Array(b[128...])
        let samples: [Int16]
        if bits == 16 {
            samples = decodePCMToInt16(payload, bitsPerSample: 16, isFloat: false, isBigEndian: true)
        } else if isSigned {
            samples = payload.map { Int16(Int8(bitPattern: $0)) << 8 }
        } else {
            samples = payload.map { Int16((Int($0) - 128) << 8) }
        }
        return DecodedAudio(samples: samples, sampleRate: sr, channels: channels)
    }

    // MARK: - 7. Portable Voice Format (pvf)

    public static func decodePVF(_ data: Data) throws -> DecodedAudio {
        let b = Array(data)
        guard b.count >= 12, String(decoding: b[0..<4], as: UTF8.self) == "PVF1" else {
            throw FFmpegError.mediaFailure("Invalid PVF1 magic.")
        }
        // Header is two lines: "PVF1\n<channels> <sampleRate> <bits>\n"
        var newlines = 0
        var hdrEnd = 0
        for i in 0..<min(b.count, 128) {
            if b[i] == 0x0A {
                newlines += 1
                if newlines == 2 {
                    hdrEnd = i + 1
                    break
                }
            }
        }
        guard hdrEnd > 5 else { throw FFmpegError.mediaFailure("Malformed PVF header.") }
        let hdrStr = String(decoding: b[0..<hdrEnd], as: UTF8.self)
        let lines = hdrStr.split(whereSeparator: \.isNewline)
        guard lines.count >= 2 else { throw FFmpegError.mediaFailure("Missing PVF parameter line.") }
        let parts = lines[1].split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard parts.count >= 3 else { throw FFmpegError.mediaFailure("Invalid PVF parameters.") }
        let ch = max(1, parts[0])
        let sr = max(1, parts[1])
        let bits = parts[2]
        let payload = Array(b[hdrEnd...])
        let samples = decodePCMToInt16(payload, bitsPerSample: bits, isFloat: false, isBigEndian: true)
        return DecodedAudio(samples: samples, sampleRate: sr, channels: ch)
    }

    private static func decodePCMToInt16(
        _ b: [UInt8], bitsPerSample: Int, isFloat: Bool, isBigEndian: Bool
    ) -> [Int16] {
        switch bitsPerSample {
        case 8:
            return b.map { Int16((Int($0) - 128) << 8) }
        case 16:
            let n = b.count / 2
            return (0..<n).map { i in
                let u = isBigEndian ? u16BE(b, i * 2) : u16LE(b, i * 2)
                return Int16(bitPattern: u)
            }
        case 24:
            let n = b.count / 3
            return (0..<n).map { i in
                let o = i * 3
                let u: UInt32 =
                    isBigEndian
                    ? ((UInt32(b[o]) << 16) | (UInt32(b[o + 1]) << 8) | UInt32(b[o + 2]))
                    : (UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16))
                let s24 = (u & 0x800000) != 0 ? Int32(bitPattern: u | 0xFF00_0000) : Int32(u)
                return Int16(clamping: s24 >> 8)
            }
        case 32:
            let n = b.count / 4
            return (0..<n).map { i in
                let raw = isBigEndian ? u32BE(b, i * 4) : u32LE(b, i * 4)
                if isFloat {
                    let f = max(-1.0, min(1.0, Float(bitPattern: raw)))
                    return Int16(clamping: Int((f * 32767.0).rounded()))
                }
                return Int16(truncatingIfNeeded: Int32(bitPattern: raw) >> 16)
            }
        default:
            return []
        }
    }

    // MARK: - 8. Raw H.264 & HEVC Annex B Elementary Stream Demuxer & Muxer

    public struct AnnexBNALUnit: Sendable {
        public let nalType: UInt8
        public let data: Data
    }

    /// Splits an Annex B bitstream (`00 00 01` / `00 00 00 01`) into raw NAL units.
    public static func splitAnnexBNALUnits(_ data: Data, isHEVC: Bool) -> [AnnexBNALUnit] {
        let b = Array(data)
        var starts: [(start: Int, payloadStart: Int)] = []
        var i = 0
        while i + 3 <= b.count {
            if b[i] == 0 && b[i + 1] == 0 {
                if b[i + 2] == 1 {
                    starts.append((i, i + 3))
                    i += 3
                    continue
                } else if i + 3 < b.count && b[i + 2] == 0 && b[i + 3] == 1 {
                    starts.append((i, i + 4))
                    i += 4
                    continue
                }
            }
            i += 1
        }
        var out: [AnnexBNALUnit] = []
        out.reserveCapacity(starts.count)
        for idx in 0..<starts.count {
            let pStart = starts[idx].payloadStart
            let pEnd = (idx + 1 < starts.count) ? starts[idx + 1].start : b.count
            guard pStart < pEnd else { continue }
            let first = b[pStart]
            let nType: UInt8 = isHEVC ? ((first >> 1) & 0x3F) : (first & 0x1F)
            out.append(AnnexBNALUnit(nalType: nType, data: Data(b[pStart..<pEnd])))
        }
        return out
    }

    /// Extracts raw Annex B H.264 or HEVC elementary stream from an MP4/MOV asset via AVFoundation.
    public static func muxRawAnnexBFromAsset(inputURL: URL, outputURL: URL, isHEVC: Bool, overwrite: Bool) async throws
    {
        let asset = AVURLAsset(url: inputURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw FFmpegError.mediaFailure("No video track found in \(inputURL.lastPathComponent).")
        }
        let formatDescs = try await track.load(.formatDescriptions)
        guard let desc = formatDescs.first else {
            throw FFmpegError.mediaFailure("Missing video format description.")
        }

        // Extract parameter sets (SPS/PPS for H.264, VPS/SPS/PPS for HEVC)
        var paramSets: [Data] = []
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
        var paramCount = 0
        var nalHeaderLen: Int32 = 4
        if isHEVC {
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                desc, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLen)
            for idx in 0..<paramCount {
                var ptr: UnsafePointer<UInt8>?
                var sz = 0
                if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    desc, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &sz,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let ptr
                {
                    paramSets.append(Data(bytes: ptr, count: sz))
                }
            }
        } else {
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                desc, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLen)
            for idx in 0..<paramCount {
                var ptr: UnsafePointer<UInt8>?
                var sz = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    desc, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &sz,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let ptr
                {
                    paramSets.append(Data(bytes: ptr, count: sz))
                }
            }
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let provider = reader.outputProvider(for: output)
        try reader.start()
        var annexB = Data()
        var wroteParams = false
        let lenBytes = max(1, min(4, Int(nalHeaderLen)))

        while let sb = try await provider.next() {
            if !wroteParams {
                for ps in paramSets {
                    annexB.append(contentsOf: startCode)
                    annexB.append(ps)
                }
                wroteParams = true
            }
            let payload: Data = sb.withUnsafeSampleBuffer { cmBuf in
                guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return Data() }
                var totalLen = 0
                var ptr: UnsafeMutablePointer<Int8>?
                guard
                    CMBlockBufferGetDataPointer(
                        block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &ptr
                    ) == kCMBlockBufferNoErr,
                    let ptr, totalLen > 0
                else { return Data() }
                return Data(bytes: ptr, count: totalLen)
            }
            guard !payload.isEmpty else { continue }
            let raw = Array(payload)
            var off = 0
            while off + lenBytes <= raw.count {
                var nalLen = 0
                for j in 0..<lenBytes { nalLen = (nalLen << 8) | Int(raw[off + j]) }
                off += lenBytes
                guard nalLen > 0, off + nalLen <= raw.count else { break }
                annexB.append(contentsOf: startCode)
                annexB.append(contentsOf: raw[off..<(off + nalLen)])
                off += nalLen
            }
        }
        try await OutputStaging.stageAndPublish(to: outputURL, overwrite: overwrite) { staged in
            try annexB.write(to: staged, options: .atomic)
        }
    }

    /// Wraps a raw Annex B H.264 or HEVC elementary stream into a temporary MOV file for AVFoundation decoding/remuxing.
    public static func demuxAnnexBToMOV(
        annexBData: Data, outputMOV: URL, isHEVC: Bool, fps: Double = 25.0
    ) async throws {
        let nals = splitAnnexBNALUnits(annexBData, isHEVC: isHEVC)
        guard !nals.isEmpty else {
            throw FFmpegError.mediaFailure("No NAL units found in Annex B bitstream.")
        }
        var paramSets: [Data] = []
        var accessUnits: [[Data]] = []
        var currentAU: [Data] = []

        for nal in nals {
            let isParam =
                isHEVC
                ? (nal.nalType == 32 || nal.nalType == 33 || nal.nalType == 34) : (nal.nalType == 7 || nal.nalType == 8)
            if isParam {
                paramSets.append(nal.data)
                continue
            }
            let isSlice = isHEVC ? (nal.nalType <= 31) : (nal.nalType >= 1 && nal.nalType <= 5)
            if isSlice {
                if !currentAU.isEmpty { accessUnits.append(currentAU) }
                currentAU = [nal.data]
            } else if nal.nalType == 9 {  // AUD
                if !currentAU.isEmpty {
                    accessUnits.append(currentAU)
                    currentAU = []
                }
            } else {
                currentAU.append(nal.data)
            }
        }
        if !currentAU.isEmpty { accessUnits.append(currentAU) }
        guard !paramSets.isEmpty, !accessUnits.isEmpty else {
            throw FFmpegError.mediaFailure("Annex B stream missing parameter sets or coded slices.")
        }

        // Build CMVideoFormatDescription
        var formatDesc: CMVideoFormatDescription?
        let count = paramSets.count
        var sizes = paramSets.map { $0.count }
        let status: OSStatus =
            paramSets.withContiguousStorageIfAvailable { storage -> OSStatus in
                var ptrs: [UnsafePointer<UInt8>] = []
                // Copy into contiguous pinned arrays
                let copies = storage.map { Array($0) }
                func withPointers<R>(_ idx: Int, _ body: ([UnsafePointer<UInt8>]) -> R) -> R {
                    if idx == copies.count { return body(ptrs) }
                    return copies[idx].withUnsafeBufferPointer { buf in
                        ptrs.append(buf.baseAddress!)
                        return withPointers(idx + 1, body)
                    }
                }
                return withPointers(0) { p in
                    if isHEVC {
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault, parameterSetCount: count,
                            parameterSetPointers: p, parameterSetSizes: &sizes,
                            nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &formatDesc)
                    } else {
                        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault, parameterSetCount: count,
                            parameterSetPointers: p, parameterSetSizes: &sizes,
                            nalUnitHeaderLength: 4, formatDescriptionOut: &formatDesc)
                    }
                }
            } ?? -1
        guard status == noErr, let desc = formatDesc else {
            throw FFmpegError.mediaFailure(
                "Failed to build CMVideoFormatDescription from Annex B parameter sets (\(status)).")
        }

        let writer = try AVAssetWriter(outputURL: outputMOV, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
        let receiver = writer.inputReceiver(for: input)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let timescale: CMTimeScale = 90_000
        let frameDur = CMTime(value: CMTimeValue((Double(timescale) / max(1.0, fps)).rounded()), timescale: timescale)

        for (idx, au) in accessUnits.enumerated() {
            var avcc = Data()
            for nal in au {
                appendBE(&avcc, UInt32(nal.count))
                avcc.append(nal)
            }
            let pts = CMTime(value: CMTimeValue(idx) * frameDur.value, timescale: timescale)
            if let ready = makeReadyVideoSample(avcc: avcc, desc: desc, pts: pts, duration: frameDur) {
                try await receiver.append(ready)
            }
        }
        receiver.finish()
        await writer.finishWriting()
    }

    private static func makeReadyVideoSample(
        avcc: Data,
        desc: CMVideoFormatDescription,
        pts: CMTime,
        duration: CMTime
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        var blockBuf: CMBlockBuffer?
        let len = avcc.count
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: len,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: len, flags: 0, blockBufferOut: &blockBuf) == noErr,
            let block = blockBuf
        else { return nil }
        let replaced = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: len)
        }
        guard replaced == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sampleSize = len
        var sb: CMSampleBuffer?
        guard
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sb) == noErr,
            let sb
        else { return nil }
        return CMReadySampleBuffer(unsafeBuffer: sb)
    }

    // MARK: - 9. AV1 Low-Overhead OBU (obu) & Annex B (av1)

    public struct AV1OBU: Sendable {
        public let obuType: UInt8
        public let payload: Data
        public let rawBytes: Data
    }

    public static func readLEB128(_ b: [UInt8], offset: inout Int) -> Int? {
        var value = 0
        var shift = 0
        for _ in 0..<8 {
            guard offset < b.count else { return nil }
            let byte = b[offset]
            offset += 1
            value |= Int(byte & 0x7F) << shift
            if (byte & 0x80) == 0 { return value }
            shift += 7
        }
        return value
    }

    public static func encodeLEB128(_ value: Int) -> [UInt8] {
        var v = max(0, value)
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v > 0 { byte |= 0x80 }
            out.append(byte)
        } while v > 0
        return out
    }

    public static func parseLowOverheadOBUs(_ data: Data) -> [AV1OBU] {
        let b = Array(data)
        var out: [AV1OBU] = []
        var off = 0
        while off < b.count {
            let start = off
            let hdr = b[off]
            off += 1
            let obuType = (hdr >> 3) & 0x0F
            let hasExt = (hdr & 0x04) != 0
            let hasSize = (hdr & 0x02) != 0
            if hasExt {
                guard off < b.count else { break }
                off += 1
            }
            let payloadLen: Int
            if hasSize {
                guard let sz = readLEB128(b, offset: &off) else { break }
                payloadLen = sz
            } else {
                payloadLen = b.count - off
            }
            guard off + payloadLen <= b.count else { break }
            let payload = Data(b[off..<(off + payloadLen)])
            off += payloadLen
            out.append(AV1OBU(obuType: obuType, payload: payload, rawBytes: Data(b[start..<off])))
        }
        return out
    }

    /// Parses AV1 Annex B (length-prefixed temporal units -> frame units -> OBUs) into individual OBUs.
    public static func parseAV1AnnexB(_ data: Data) -> [AV1OBU] {
        let b = Array(data)
        var out: [AV1OBU] = []
        var off = 0
        while off < b.count {
            guard let tuSize = readLEB128(b, offset: &off), tuSize > 0, off + tuSize <= b.count else { break }
            let tuEnd = off + tuSize
            while off < tuEnd {
                guard let fuSize = readLEB128(b, offset: &off), fuSize > 0, off + fuSize <= tuEnd else { break }
                let fuEnd = off + fuSize
                while off < fuEnd {
                    guard let obuLen = readLEB128(b, offset: &off), obuLen > 0, off + obuLen <= fuEnd else { break }
                    let raw = Data(b[off..<(off + obuLen)])
                    let hdr = b[off]
                    let obuType = (hdr >> 3) & 0x0F
                    out.append(AV1OBU(obuType: obuType, payload: raw.dropFirst(), rawBytes: raw))
                    off += obuLen
                }
            }
        }
        return out
    }

    // MARK: - 10. Raw MJPEG & MIME Multipart JPEG (mjpeg / mpjpeg)

    public static func encodeMPJPEG(jpegFrames: [Data], boundary: String = "ffserver") -> Data {
        var out = Data()
        for frame in jpegFrames {
            let hdr = "--\(boundary)\r\nContent-type: image/jpeg\r\nContent-length: \(frame.count)\r\n\r\n"
            out.append(contentsOf: hdr.utf8)
            out.append(frame)
            out.append(contentsOf: "\r\n".utf8)
        }
        return out
    }

    public static func decodeMPJPEG(_ data: Data) -> [Data] {
        V17AppleFrameworkCodecs.splitImagePipeFrames(data, format: "jpeg_pipe")
    }

    // MARK: - 11. ADTS AAC (adts) & ATSC A/52 AC-3 / E-AC-3 (ac3 / eac3)

    private static let adtsSampleRates = [
        96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350,
    ]

    public static func makeADTSHeader(
        aacPayloadLength: Int, sampleRate: Int, channels: Int, profile: Int = 2
    ) -> [UInt8] {
        let freqIdx = adtsSampleRates.firstIndex(of: sampleRate) ?? 3  // default 48kHz
        let fullLen = aacPayloadLength + 7
        let profMinus1 = max(0, min(3, profile - 1))
        let ch = max(1, min(7, channels))
        return [
            0xFF,
            0xF1,  // MPEG-4, Layer 0, no CRC
            UInt8((profMinus1 << 6) | (freqIdx << 2) | ((ch >> 2) & 0x01)),
            UInt8(((ch & 0x03) << 6) | ((fullLen >> 11) & 0x03)),
            UInt8((fullLen >> 3) & 0xFF),
            UInt8(((fullLen & 0x07) << 5) | 0x1F),
            0xFC,
        ]
    }

    public static func splitADTSFrames(_ data: Data) -> [(frame: Data, sampleRate: Int, channels: Int)] {
        let b = Array(data)
        var out: [(Data, Int, Int)] = []
        var off = 0
        while off + 7 <= b.count {
            guard b[off] == 0xFF && (b[off + 1] & 0xF0) == 0xF0 else {
                off += 1
                continue
            }
            let freqIdx = Int((b[off + 2] >> 2) & 0x0F)
            let ch = Int(((b[off + 2] & 0x01) << 2) | ((b[off + 3] >> 6) & 0x03))
            let len = Int(((Int(b[off + 3] & 0x03)) << 11) | (Int(b[off + 4]) << 3) | Int((b[off + 5] >> 5) & 0x07))
            guard len >= 7, off + len <= b.count else { break }
            let sr = freqIdx < adtsSampleRates.count ? adtsSampleRates[freqIdx] : 44100
            out.append((Data(b[off..<(off + len)]), sr, max(1, ch)))
            off += len
        }
        return out
    }

    /// Parses raw ATSC A/52 AC-3 or E-AC-3 (`0x0B77`) syncframes and decodes them to Float32 PCM via Apple AudioToolbox.
    private static let ac3FrameSizeTable: [(sr48: Int, sr44: Int, sr32: Int)] = [
        (64, 69, 96), (64, 70, 96), (80, 87, 120), (80, 88, 120), (96, 104, 144), (96, 105, 144),
        (112, 121, 168), (112, 122, 168), (128, 139, 192), (128, 140, 192), (160, 174, 240), (160, 175, 240),
        (192, 208, 288), (192, 209, 288), (224, 243, 336), (224, 244, 336), (256, 278, 384), (256, 279, 384),
        (320, 348, 480), (320, 349, 480), (384, 417, 576), (384, 418, 576), (448, 487, 672), (448, 488, 672),
        (512, 557, 768), (512, 558, 768), (640, 696, 960), (640, 697, 960), (768, 835, 1152), (768, 836, 1152),
        (896, 975, 1344), (896, 976, 1344), (1024, 1114, 1536), (1024, 1115, 1536), (1152, 1253, 1728),
        (1152, 1254, 1728), (1280, 1393, 1920), (1280, 1394, 1920),
    ]

    public static func splitAC3OrEAC3Frames(_ data: Data) -> (
        frames: [Data], sampleRate: Int, channels: Int, isEAC3: Bool
    ) {
        let b = Array(data)
        var frames: [Data] = []
        var sr = 48000
        var ch = 2
        var isEAC3 = false
        var off = 0
        while off + 6 <= b.count {
            guard b[off] == 0x0B && b[off + 1] == 0x77 else {
                off += 1
                continue
            }
            let bsid = (b[off + 5] >> 3) & 0x1F
            if bsid > 10 {
                // E-AC-3
                isEAC3 = true
                let frmsiz = (Int(b[off + 2] & 0x07) << 8) | Int(b[off + 3])
                let frameBytes = (frmsiz + 1) * 2
                let fscod = (b[off + 4] >> 6) & 0x03
                sr = fscod == 0 ? 48000 : (fscod == 1 ? 44100 : 32000)
                let acmod = (b[off + 4] >> 1) & 0x07
                let lfe = (b[off + 4] & 0x01) != 0 ? 1 : 0
                let baseCh = [2, 1, 2, 3, 3, 4, 4, 5][Int(acmod)]
                ch = baseCh + lfe
                guard frameBytes >= 6, off + frameBytes <= b.count else { break }
                frames.append(Data(b[off..<(off + frameBytes)]))
                off += frameBytes
            } else {
                // Standard AC-3
                let fscod = (b[off + 4] >> 6) & 0x03
                let frmsizecod = Int(b[off + 4] & 0x3F)
                guard fscod < 3, frmsizecod < ac3FrameSizeTable.count else {
                    off += 2
                    continue
                }
                let entry = ac3FrameSizeTable[frmsizecod]
                let words = fscod == 0 ? entry.sr48 : (fscod == 1 ? entry.sr44 : entry.sr32)
                let frameBytes = words * 2
                sr = fscod == 0 ? 48000 : (fscod == 1 ? 44100 : 32000)
                guard off + 7 <= b.count, off + frameBytes <= b.count else { break }
                let acmod = (b[off + 6] >> 5) & 0x07
                let baseCh = [2, 1, 2, 3, 3, 4, 4, 5][Int(acmod)]
                ch = baseCh
                frames.append(Data(b[off..<(off + frameBytes)]))
                off += frameBytes
            }
        }
        return (frames, sr, ch, isEAC3)
    }

    public static func decodeAC3OrEAC3(_ data: Data) throws -> (samples: [Float], sampleRate: Int, channels: Int) {
        let parsed = splitAC3OrEAC3Frames(data)
        guard !parsed.frames.isEmpty else {
            throw FFmpegError.mediaFailure("No valid AC-3/E-AC-3 syncframes found.")
        }
        let fid: AudioFormatID = parsed.isEAC3 ? kAudioFormatEnhancedAC3 : kAudioFormatAC3
        let pcm = try V17AppleFrameworkCodecs.decodePacketsWithAudioToolbox(
            packets: parsed.frames, formatID: fid, sampleRate: Double(parsed.sampleRate),
            channels: UInt32(parsed.channels), framesPerPacket: 1536)
        return (pcm, parsed.sampleRate, parsed.channels)
    }
}
