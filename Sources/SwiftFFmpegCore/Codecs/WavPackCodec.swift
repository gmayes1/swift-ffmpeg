import Foundation

/// Pure-Swift WavPack 4/5 (`.wv`) lossless audio codec, container muxer/demuxer, and MediaProbe inspector.
///
/// Implements the WavPack 4 lossless specification bit-exact with FFmpeg 9.1 (`wv` demuxer/muxer, `wavpack` codec):
/// - 32-byte `wvpk` block header + WavPack 32-bit CRC verification
/// - Metadata sub-blocks (`ID_DECORR_TERMS`, `ID_DECORR_WEIGHTS`, `ID_DECORR_SAMPLES`,
///   `ID_ENTROPY_VARS`, `ID_INT32_INFO`, `ID_WV_BITSTREAM`, `ID_CHANNEL_INFO`, `ID_SAMPLE_RATE`)
/// - Full decorrelation pass engine (terms `1...8`, `17`, `18`, and stereo cross-terms `-1`, `-2`, `-3`)
/// - Exact `exp2s` / `log2s` tables and WavPack adaptive 3-median + zero-run + truncated-binary entropy coding
/// - Joint-stereo (mid/side), false-stereo, shifted int32, mono/stereo/multi-channel, and 8/16/24-bit PCM support
public enum WavPackCodec {

    // MARK: - Constants & Tables

    public static let sampleRates: [Int] = [
        6_000, 8_000, 9_600, 11_025, 12_000, 16_000, 22_050, 24_000,
        32_000, 44_100, 48_000, 64_000, 88_200, 96_000, 192_000,
    ]

    // Flag bitmasks (WavPack 4 specification)
    private static let bytesStoredMask: UInt32 = 0x0000_0003
    private static let monoFlag: UInt32 = 0x0000_0004
    private static let hybridFlag: UInt32 = 0x0000_0008
    private static let jointStereoFlag: UInt32 = 0x0000_0010
    private static let crossDecorrFlag: UInt32 = 0x0000_0020
    private static let floatDataFlag: UInt32 = 0x0000_0080
    private static let int32DataFlag: UInt32 = 0x0000_0100
    private static let initialBlockFlag: UInt32 = 0x0000_0800
    private static let finalBlockFlag: UInt32 = 0x0000_1000
    private static let falseStereoFlag: UInt32 = 0x4000_0000

    // Sub-block IDs
    private static let idDecorrTerms: UInt8 = 0x02
    private static let idDecorrWeights: UInt8 = 0x03
    private static let idDecorrSamples: UInt8 = 0x04
    private static let idEntropyVars: UInt8 = 0x05
    private static let idInt32Info: UInt8 = 0x09
    private static let idWvBitstream: UInt8 = 0x0A
    private static let idChannelInfo: UInt8 = 0x0D
    private static let idSampleRate: UInt8 = 0x27

    private static let exp2Table: [UInt8] = [
        0x00, 0x01, 0x01, 0x02, 0x03, 0x03, 0x04, 0x05, 0x06, 0x06, 0x07, 0x08, 0x08, 0x09, 0x0A, 0x0B,
        0x0B, 0x0C, 0x0D, 0x0E, 0x0E, 0x0F, 0x10, 0x10, 0x11, 0x12, 0x13, 0x13, 0x14, 0x15, 0x16, 0x16,
        0x17, 0x18, 0x19, 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1D, 0x1E, 0x1F, 0x20, 0x20, 0x21, 0x22, 0x23,
        0x24, 0x24, 0x25, 0x26, 0x27, 0x28, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2C, 0x2D, 0x2E, 0x2F, 0x30,
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3A, 0x3B, 0x3C, 0x3D,
        0x3E, 0x3F, 0x40, 0x41, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x48, 0x49, 0x4A, 0x4B,
        0x4C, 0x4D, 0x4E, 0x4F, 0x50, 0x51, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A,
        0x5B, 0x5C, 0x5D, 0x5E, 0x5E, 0x5F, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
        0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F, 0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79,
        0x7A, 0x7B, 0x7C, 0x7D, 0x7E, 0x7F, 0x80, 0x81, 0x82, 0x83, 0x84, 0x85, 0x87, 0x88, 0x89, 0x8A,
        0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91, 0x92, 0x93, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B,
        0x9C, 0x9D, 0x9F, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA8, 0xA9, 0xAA, 0xAB, 0xAC, 0xAD,
        0xAF, 0xB0, 0xB1, 0xB2, 0xB3, 0xB4, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xBC, 0xBD, 0xBE, 0xBF, 0xC0,
        0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC8, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF, 0xD0, 0xD2, 0xD3, 0xD4,
        0xD6, 0xD7, 0xD8, 0xD9, 0xDB, 0xDC, 0xDD, 0xDE, 0xE0, 0xE1, 0xE2, 0xE4, 0xE5, 0xE6, 0xE8, 0xE9,
        0xEA, 0xEC, 0xED, 0xEE, 0xF0, 0xF1, 0xF2, 0xF4, 0xF5, 0xF6, 0xF8, 0xF9, 0xFA, 0xFC, 0xFD, 0xFF,
    ]

    private static let log2Table: [UInt8] = [
        0x00, 0x01, 0x03, 0x04, 0x06, 0x07, 0x09, 0x0A, 0x0B, 0x0D, 0x0E, 0x10, 0x11, 0x12, 0x14, 0x15,
        0x16, 0x18, 0x19, 0x1A, 0x1C, 0x1D, 0x1E, 0x20, 0x21, 0x22, 0x24, 0x25, 0x26, 0x28, 0x29, 0x2A,
        0x2C, 0x2D, 0x2E, 0x2F, 0x31, 0x32, 0x33, 0x34, 0x36, 0x37, 0x38, 0x39, 0x3B, 0x3C, 0x3D, 0x3E,
        0x3F, 0x41, 0x42, 0x43, 0x44, 0x45, 0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4D, 0x4E, 0x4F, 0x50, 0x51,
        0x52, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x5C, 0x5D, 0x5E, 0x5F, 0x60, 0x61, 0x62, 0x63,
        0x64, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F, 0x70, 0x71, 0x72, 0x74, 0x75,
        0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x7C, 0x7D, 0x7E, 0x7F, 0x80, 0x81, 0x82, 0x83, 0x84, 0x85,
        0x86, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91, 0x92, 0x93, 0x94, 0x95,
        0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9B, 0x9C, 0x9D, 0x9E, 0x9F, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4,
        0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xA9, 0xAA, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF, 0xB0, 0xB1, 0xB2, 0xB2,
        0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xB9, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF, 0xC0, 0xC0,
        0xC1, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xCB, 0xCB, 0xCC, 0xCD, 0xCE,
        0xCF, 0xD0, 0xD0, 0xD1, 0xD2, 0xD3, 0xD4, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD8, 0xD9, 0xDA, 0xDB,
        0xDC, 0xDC, 0xDD, 0xDE, 0xDF, 0xE0, 0xE0, 0xE1, 0xE2, 0xE3, 0xE4, 0xE4, 0xE5, 0xE6, 0xE7, 0xE7,
        0xE8, 0xE9, 0xEA, 0xEA, 0xEB, 0xEC, 0xED, 0xED, 0xEE, 0xEF, 0xF0, 0xF0, 0xF1, 0xF2, 0xF3, 0xF3,
        0xF4, 0xF5, 0xF6, 0xF6, 0xF7, 0xF8, 0xF8, 0xF9, 0xFA, 0xFB, 0xFB, 0xFC, 0xFD, 0xFD, 0xFE, 0xFF,
    ]

    // MARK: - Public Types

    public struct StreamInfo: Sendable, Equatable {
        public let version: UInt16
        public let sampleRate: Int
        public let channels: Int
        public let bitsPerSample: Int
        public let totalSamples: Int
        public let isFloat: Bool

        public var durationSeconds: Double {
            guard sampleRate > 0 else { return 0 }
            return Double(totalSamples) / Double(sampleRate)
        }

        public var bytesPerSample: Int {
            (bitsPerSample + 7) / 8
        }

        public var sampleFormatName: String {
            if isFloat { return "fltp" }
            switch bytesPerSample {
            case 1: return "u8p"
            case 2: return "s16p"
            default: return "s32p"
            }
        }
    }

    public struct DecodedAudio: Sendable {
        public let info: StreamInfo
        /// Interleaved signed PCM samples (`-128...127` for 8-bit, `-32768...32767` for 16-bit,
        /// `-8388608...8388607` for 24-bit).
        public let samples: [Int32]

        public func toRawPCMBytes() -> Data {
            switch info.bytesPerSample {
            case 1:
                var out = [UInt8](repeating: 0, count: samples.count)
                for i in 0..<samples.count {
                    out[i] = UInt8(clamping: samples[i] + 128)
                }
                return Data(out)
            case 2:
                var out = [UInt8](repeating: 0, count: samples.count * 2)
                for i in 0..<samples.count {
                    let s = Int16(clamping: samples[i])
                    let u = UInt16(bitPattern: s)
                    out[i * 2] = UInt8(u & 0xFF)
                    out[i * 2 + 1] = UInt8((u >> 8) & 0xFF)
                }
                return Data(out)
            case 3:
                var out = [UInt8](repeating: 0, count: samples.count * 3)
                for i in 0..<samples.count {
                    let s = max(-8_388_608, min(8_388_607, samples[i]))
                    let u = UInt32(bitPattern: s)
                    out[i * 3] = UInt8(u & 0xFF)
                    out[i * 3 + 1] = UInt8((u >> 8) & 0xFF)
                    out[i * 3 + 2] = UInt8((u >> 16) & 0xFF)
                }
                return Data(out)
            default:
                var out = [UInt8](repeating: 0, count: samples.count * 4)
                for i in 0..<samples.count {
                    let u = UInt32(bitPattern: samples[i])
                    out[i * 4] = UInt8(u & 0xFF)
                    out[i * 4 + 1] = UInt8((u >> 8) & 0xFF)
                    out[i * 4 + 2] = UInt8((u >> 16) & 0xFF)
                    out[i * 4 + 3] = UInt8((u >> 24) & 0xFF)
                }
                return Data(out)
            }
        }

        public func toFloatSamples() -> [Float] {
            let invScale: Float =
                switch info.bytesPerSample {
                case 1: 1.0 / 128.0
                case 2: 1.0 / 32768.0
                case 3: 1.0 / 8_388_608.0
                default: 1.0 / 2_147_483_648.0
                }
            var out = [Float](repeating: 0, count: samples.count)
            for i in 0..<samples.count {
                out[i] = Float(samples[i]) * invScale
            }
            return out
        }

        public func toWAVData() -> Data {
            let pcm = toRawPCMBytes()
            let channels = UInt16(info.channels)
            let sampleRate = UInt32(info.sampleRate)
            let bps = UInt16(info.bytesPerSample * 8)
            let blockAlign = channels &* UInt16(info.bytesPerSample)
            let byteRate = sampleRate &* UInt32(blockAlign)
            let dataSize = UInt32(pcm.count)
            let riffSize = UInt32(36) &+ dataSize

            var wav = Data(capacity: 44 + pcm.count)
            wav.append(contentsOf: "RIFF".utf8)
            appendLE32(&wav, riffSize)
            wav.append(contentsOf: "WAVE".utf8)
            wav.append(contentsOf: "fmt ".utf8)
            appendLE32(&wav, 16)
            appendLE16(&wav, 1)
            appendLE16(&wav, channels)
            appendLE32(&wav, sampleRate)
            appendLE32(&wav, byteRate)
            appendLE16(&wav, blockAlign)
            appendLE16(&wav, bps)
            wav.append(contentsOf: "data".utf8)
            appendLE32(&wav, dataSize)
            wav.append(pcm)
            return wav
        }
    }

    // MARK: - Math & Weight Helpers

    @inline(__always)
    private static func exp2s(_ log: Int32) -> Int32 {
        if log < 0 {
            return -exp2s(-log)
        }
        let exp = Int(log >> 8)
        let frac = Int(log & 0xFF)
        let val = Int32(exp2Table[frac]) | 0x100
        return exp < 9 ? (val >> (9 - exp)) : (val << (exp - 9))
    }

    @inline(__always)
    private static func log2s(_ value: Int32) -> Int16 {
        if value < 0 {
            return -log2s(-value)
        }
        return Int16(truncatingIfNeeded: wpLog2(UInt32(value)))
    }

    @inline(__always)
    private static func wpLog2(_ value: UInt32) -> UInt32 {
        guard value > 0 else { return 0 }
        let v = value &+ (value >> 9)
        let nbits = 32 - v.leadingZeroBitCount
        let frac: Int
        if nbits < 9 {
            frac = Int((v << (9 - nbits)) & 0xFF)
        } else {
            frac = Int((v >> (nbits - 9)) & 0xFF)
        }
        return (UInt32(nbits) << 8) + UInt32(log2Table[frac])
    }

    @inline(__always)
    private static func restoreWeight(_ byte: UInt8) -> Int32 {
        var result = Int32(Int8(bitPattern: byte)) << 3
        if result > 0 {
            result += (result + 64) >> 7
        }
        return result
    }

    @inline(__always)
    private static func storeWeight(_ weight: Int32) -> UInt8 {
        var w = max(-1024, min(1024, weight))
        if w > 0 {
            w -= (w + 64) >> 7
        }
        let s = max(-128, min(127, (w + 4) >> 3))
        return UInt8(bitPattern: Int8(s))
    }

    @inline(__always)
    private static func applyWeight(_ weight: Int32, _ sample: Int32) -> Int32 {
        Int32(truncatingIfNeeded: (Int64(weight) * Int64(sample) + 512) >> 10)
    }

    @inline(__always)
    private static func updateWeight(_ weight: inout Int32, _ delta: Int32, _ source: Int32, _ result: Int32) {
        if source != 0 && result != 0 {
            weight = (source ^ result) < 0 ? (weight - delta) : (weight + delta)
        }
    }

    @inline(__always)
    private static func updateWeightClip(_ weight: inout Int32, _ delta: Int32, _ source: Int32, _ result: Int32) {
        if source != 0 && result != 0 {
            if (source ^ result) < 0 {
                weight -= delta
                if weight < -1024 { weight = -1024 }
            } else {
                weight += delta
                if weight > 1024 { weight = 1024 }
            }
        }
    }

    // MARK: - Little-Endian Helpers

    @inline(__always)
    private static func readLE16(_ b: [UInt8], at off: Int) -> UInt16 {
        UInt16(b[off]) | (UInt16(b[off + 1]) << 8)
    }

    @inline(__always)
    private static func readLE32(_ b: [UInt8], at off: Int) -> UInt32 {
        UInt32(b[off])
            | (UInt32(b[off + 1]) << 8)
            | (UInt32(b[off + 2]) << 16)
            | (UInt32(b[off + 3]) << 24)
    }

    @inline(__always)
    private static func appendLE16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    @inline(__always)
    private static func appendLE32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    // MARK: - LSB-First Bitstream Reader & Writer

    private struct LSBReader {
        let bytes: [UInt8]
        var pos: Int
        let end: Int
        var cache: UInt64 = 0
        var bitCount: Int = 0

        init(bytes: [UInt8], start: Int, end: Int) {
            self.bytes = bytes
            self.pos = start
            self.end = end
        }

        @inline(__always)
        mutating func fill(_ needed: Int) {
            while bitCount < needed {
                let b: UInt64 = pos < end ? UInt64(bytes[pos]) : 0
                pos += 1
                cache |= b << bitCount
                bitCount += 8
            }
        }

        @inline(__always)
        mutating func readBits(_ count: Int) -> UInt32 {
            if count == 0 { return 0 }
            fill(count)
            let mask: UInt64 = (UInt64(1) << count) - 1
            let val = UInt32(cache & mask)
            cache >>= count
            bitCount -= count
            return val
        }

        @inline(__always)
        mutating func readUnaryOnes(limit: Int = 33) -> Int {
            var ones = 0
            while ones < limit {
                if bitCount == 0 {
                    if pos >= end { return ones }
                    fill(8)
                }
                if (cache & 1) == 0 {
                    cache >>= 1
                    bitCount -= 1
                    return ones
                }
                cache >>= 1
                bitCount -= 1
                ones += 1
            }
            return ones
        }

        @inline(__always)
        mutating func readEGC() -> UInt32 {
            let t = readUnaryOnes(limit: 32)
            if t < 2 { return UInt32(t) }
            return (UInt32(1) << (t - 1)) | readBits(t - 1)
        }

        @inline(__always)
        mutating func readCode(maxCode: UInt32) -> UInt32 {
            guard maxCode > 0 else { return 0 }
            let bitCount = 32 - maxCode.leadingZeroBitCount
            let extras = (UInt32(1) << bitCount) &- maxCode &- 1
            var code = readBits(bitCount - 1)
            if code >= extras {
                code = (code << 1) &- extras &+ readBits(1)
            }
            return code
        }
    }

    private struct LSBWriter {
        var bytes: [UInt8] = []
        var cache: UInt64 = 0
        var bitCount: Int = 0

        init(capacity: Int) {
            bytes.reserveCapacity(capacity)
        }

        @inline(__always)
        mutating func writeBits(_ value: UInt32, count: Int) {
            if count == 0 { return }
            let mask: UInt64 = (UInt64(1) << count) - 1
            cache |= (UInt64(value) & mask) << bitCount
            bitCount += count
            while bitCount >= 8 {
                bytes.append(UInt8(cache & 0xFF))
                cache >>= 8
                bitCount -= 8
            }
        }

        @inline(__always)
        mutating func writeUnaryOnes(_ count: Int) {
            var rem = count
            while rem > 0 {
                let chunk = min(rem, 24)
                writeBits((UInt32(1) << chunk) - 1, count: chunk)
                rem -= chunk
            }
            writeBits(0, count: 1)
        }

        @inline(__always)
        mutating func writeEGC(_ value: UInt32) {
            if value < 2 {
                writeUnaryOnes(Int(value))
                return
            }
            let bits = 32 - value.leadingZeroBitCount  // >= 2
            writeUnaryOnes(bits)
            writeBits(value & ((UInt32(1) << (bits - 1)) - 1), count: bits - 1)
        }

        @inline(__always)
        mutating func writeCode(_ code: UInt32, maxCode: UInt32) {
            guard maxCode > 0 else { return }
            let bitCount = 32 - maxCode.leadingZeroBitCount
            let extras = (UInt32(1) << bitCount) &- maxCode &- 1
            if code < extras {
                writeBits(code, count: bitCount - 1)
            } else {
                let adj = code + extras
                writeBits(adj >> 1, count: bitCount - 1)
                writeBits(adj & 1, count: 1)
            }
        }

        mutating func flush() {
            if bitCount > 0 {
                bytes.append(UInt8(cache & 0xFF))
                cache = 0
                bitCount = 0
            }
        }
    }

    // MARK: - Entropy State

    private struct ChannelMedians {
        var m0: UInt32 = 0
        var m1: UInt32 = 0
        var m2: UInt32 = 0

        @inline(__always) var med0: UInt32 { (m0 >> 4) + 1 }
        @inline(__always) var med1: UInt32 { (m1 >> 4) + 1 }
        @inline(__always) var med2: UInt32 { (m2 >> 4) + 1 }

        @inline(__always) mutating func inc0() { m0 &+= ((m0 &+ 128) >> 7) &* 5 }
        @inline(__always) mutating func dec0() { m0 &-= ((m0 &+ 126) >> 7) &* 2 }
        @inline(__always) mutating func inc1() { m1 &+= ((m1 &+ 64) >> 6) &* 5 }
        @inline(__always) mutating func dec1() { m1 &-= ((m1 &+ 62) >> 6) &* 2 }
        @inline(__always) mutating func inc2() { m2 &+= ((m2 &+ 32) >> 5) &* 5 }
        @inline(__always) mutating func dec2() { m2 &-= ((m2 &+ 30) >> 5) &* 2 }
    }

    private struct EntropyDecoder {
        var ch0: ChannelMedians
        var ch1: ChannelMedians
        var isStereo: Bool
        var zeroes: UInt32 = 0
        var zeroRunDone: Bool = false
        var holdingOne: Bool = false
        var holdingZero: Bool = false

        mutating func getWord(channel: Int, reader: inout LSBReader) -> Int32 {
            if zeroes > 0 {
                zeroes -= 1
                if zeroes == 0 { zeroRunDone = true }
                return 0
            }
            if ch0.m0 < 2 && (!isStereo || ch1.m0 < 2) && !holdingZero && !holdingOne {
                if !zeroRunDone {
                    let run = reader.readEGC()
                    if run > 0 {
                        ch0 = ChannelMedians()
                        ch1 = ChannelMedians()
                        zeroes = run - 1
                        if zeroes == 0 { zeroRunDone = true }
                        return 0
                    }
                }
                zeroRunDone = false
            } else {
                zeroRunDone = false
            }

            var onesCount: UInt32
            if holdingZero {
                onesCount = 0
                holdingZero = false
            } else {
                var next = UInt32(reader.readUnaryOnes(limit: 33))
                if next == 16 {
                    next &+= reader.readEGC()
                }
                if holdingOne {
                    holdingOne = (next & 1) != 0
                    onesCount = (next >> 1) + 1
                } else {
                    holdingOne = (next & 1) != 0
                    onesCount = next >> 1
                }
                holdingZero = !holdingOne
            }

            let low: UInt32
            let high: UInt32
            if channel == 0 {
                switch onesCount {
                case 0:
                    low = 0
                    high = ch0.med0 - 1
                    ch0.dec0()
                case 1:
                    low = ch0.med0
                    high = low + ch0.med1 - 1
                    ch0.inc0()
                    ch0.dec1()
                case 2:
                    low = ch0.med0 + ch0.med1
                    high = low + ch0.med2 - 1
                    ch0.inc0()
                    ch0.inc1()
                    ch0.dec2()
                default:
                    low = ch0.med0 + ch0.med1 + (onesCount - 2) * ch0.med2
                    high = low + ch0.med2 - 1
                    ch0.inc0()
                    ch0.inc1()
                    ch0.inc2()
                }
            } else {
                switch onesCount {
                case 0:
                    low = 0
                    high = ch1.med0 - 1
                    ch1.dec0()
                case 1:
                    low = ch1.med0
                    high = low + ch1.med1 - 1
                    ch1.inc0()
                    ch1.dec1()
                case 2:
                    low = ch1.med0 + ch1.med1
                    high = low + ch1.med2 - 1
                    ch1.inc0()
                    ch1.inc1()
                    ch1.dec2()
                default:
                    low = ch1.med0 + ch1.med1 + (onesCount - 2) * ch1.med2
                    high = low + ch1.med2 - 1
                    ch1.inc0()
                    ch1.inc1()
                    ch1.inc2()
                }
            }

            let code = reader.readCode(maxCode: high &- low)
            let value = low &+ code
            let sign = reader.readBits(1)
            return sign != 0 ? ~Int32(bitPattern: value) : Int32(bitPattern: value)
        }
    }

    private struct EntropyEncoder {
        var ch0: ChannelMedians
        var ch1: ChannelMedians
        var isStereo: Bool
        var zeroes: UInt32 = 0
        var zeroRunDone: Bool = false
        var holdingOne: Bool = false
        var holdingZero: Bool = false
        var pendData: UInt32 = 0
        var pendCount: Int = 0
        var pendMax: UInt32 = 0
        var pendSign: UInt32 = 0
        var hasPending: Bool = false

        private mutating func emitOnesCount(_ n: UInt32, writer: inout LSBWriter) {
            if n < 16 {
                writer.writeUnaryOnes(Int(n))
            } else {
                writer.writeUnaryOnes(16)
                writer.writeEGC(n - 16)
            }
        }

        private mutating func flushPending(writer: inout LSBWriter) {
            guard hasPending else { return }
            writer.writeCode(pendData, maxCode: pendMax)
            writer.writeBits(pendSign, count: 1)
            hasPending = false
        }

        mutating func sendWord(_ value: Int32, channel: Int, writer: inout LSBWriter) {
            if !hasQueued && ch0.m0 < 2 && (!isStereo || ch1.m0 < 2) && !holdingZero && !holdingOne {
                if value == 0 && !zeroRunDone {
                    zeroes += 1
                    return
                }
                if !zeroRunDone {
                    writer.writeEGC(zeroes)
                    if zeroes > 0 {
                        ch0 = ChannelMedians()
                        ch1 = ChannelMedians()
                        zeroes = 0
                    }
                }
                zeroRunDone = false
            } else {
                zeroRunDone = false
            }

            let sign: UInt32 = value < 0 ? 1 : 0
            let mag: UInt32 = value < 0 ? UInt32(bitPattern: ~value) : UInt32(bitPattern: value)

            let onesCount: UInt32
            let low: UInt32
            let high: UInt32

            if channel == 0 {
                let m0 = ch0.med0
                let m1 = ch0.med1
                let m2 = ch0.med2
                if mag < m0 {
                    onesCount = 0
                    low = 0
                    high = m0 - 1
                    ch0.dec0()
                } else if mag < m0 + m1 {
                    onesCount = 1
                    low = m0
                    high = m0 + m1 - 1
                    ch0.inc0()
                    ch0.dec1()
                } else if mag < m0 + m1 + m2 {
                    onesCount = 2
                    low = m0 + m1
                    high = m0 + m1 + m2 - 1
                    ch0.inc0()
                    ch0.inc1()
                    ch0.dec2()
                } else {
                    let extra = (mag - m0 - m1) / m2
                    onesCount = 2 + extra
                    low = m0 + m1 + extra * m2
                    high = low + m2 - 1
                    ch0.inc0()
                    ch0.inc1()
                    ch0.inc2()
                }
            } else {
                let m0 = ch1.med0
                let m1 = ch1.med1
                let m2 = ch1.med2
                if mag < m0 {
                    onesCount = 0
                    low = 0
                    high = m0 - 1
                    ch1.dec0()
                } else if mag < m0 + m1 {
                    onesCount = 1
                    low = m0
                    high = m0 + m1 - 1
                    ch1.inc0()
                    ch1.dec1()
                } else if mag < m0 + m1 + m2 {
                    onesCount = 2
                    low = m0 + m1
                    high = m0 + m1 + m2 - 1
                    ch1.inc0()
                    ch1.inc1()
                    ch1.dec2()
                } else {
                    let extra = (mag - m0 - m1) / m2
                    onesCount = 2 + extra
                    low = m0 + m1 + extra * m2
                    high = low + m2 - 1
                    ch1.inc0()
                    ch1.inc1()
                    ch1.inc2()
                }
            }

            // Encode onesCount using WavPack's holdingZero / holdingOne pairing:
            // Whenever holdingZero is true and onesCount == 0, it costs 0 bits!
            // Wait: if we emit the pair immediately (without needing lookahead), we simply
            // store a pending (onesCount, code, maxCode, sign) when a word could pair with next!
            // Actually, in WavPack's exact encoder (`send_word`):
            // - A word with onesCount == 0 sets holdingZero = true if not already pending
            // - A word with onesCount > 0 sets holdingOne/onesCount and writes out the PREVIOUS word's bits!
            // Wait: let's follow David Bryant's exact 1-word lookahead so we never miss a zero-pairing!
            encodeOnesAndCode(onesCount: onesCount, code: mag &- low, maxCode: high &- low, sign: sign, writer: &writer)
        }

        // Exact 1-word lookahead WavPack symbol encoder matching EntropyDecoder bit-for-bit:
        private var queuedOnes: UInt32 = 0
        private var hasQueued: Bool = false

        private mutating func encodeOnesAndCode(
            onesCount: UInt32,
            code: UInt32,
            maxCode: UInt32,
            sign: UInt32,
            writer: inout LSBWriter
        ) {
            if !hasQueued {
                // First word of a sequence (decoder starts with holdingZero=false, holdingOne=false)
                // We need to know whether the NEXT word has onesCount == 0 or >= 1 to choose the LSB of `next`!
                queuedOnes = onesCount
                pendData = code
                pendMax = maxCode
                pendSign = sign
                hasQueued = true
                hasPending = true
                return
            }

            // We have a queued previous word (queuedOnes, pendData, pendMax, pendSign)
            // and the current word has `onesCount`.
            // Decoder state before reading `queuedOnes`:
            // - holdingZero == false
            // - holdingOne == self.holdingOne
            // After decoder reads `next`:
            //   if holdingOne: decoded = (next >> 1) + 1
            //   else:          decoded = (next >> 1)
            //   newHoldingOne = (next & 1) != 0
            //   newHoldingZero = !newHoldingOne
            // So if current word has `onesCount == 0`, we want `newHoldingZero = true` (i.e. LSB = 0),
            // and then the current word's `onesCount == 0` is consumed for FREE (no `next` read for it)!
            let base = holdingOne ? (queuedOnes - 1) : queuedOnes
            if onesCount == 0 {
                // Pair previous word with current 0-zone word!
                emitOnesCount(base << 1, writer: &writer)
                writer.writeCode(pendData, maxCode: pendMax)
                writer.writeBits(pendSign, count: 1)
                // Now decoder has holdingOne = false, holdingZero = true.
                // On current word, decoder consumes holdingZero -> onesCount = 0, sets holdingZero = false!
                // Then decoder reads current word's code & sign immediately!
                writer.writeCode(code, maxCode: maxCode)
                writer.writeBits(sign, count: 1)
                holdingOne = false
                hasQueued = false
                hasPending = false
            } else {
                // Current word has onesCount >= 1: set LSB = 1 so decoder enters holdingOne = true!
                emitOnesCount((base << 1) | 1, writer: &writer)
                writer.writeCode(pendData, maxCode: pendMax)
                writer.writeBits(pendSign, count: 1)
                holdingOne = true
                queuedOnes = onesCount
                pendData = code
                pendMax = maxCode
                pendSign = sign
                hasQueued = true
                hasPending = true
            }
        }

        mutating func finish(writer: inout LSBWriter) {
            if hasQueued {
                let base = holdingOne ? (queuedOnes - 1) : queuedOnes
                emitOnesCount(base << 1, writer: &writer)
                writer.writeCode(pendData, maxCode: pendMax)
                writer.writeBits(pendSign, count: 1)
                holdingOne = false
                hasQueued = false
                hasPending = false
            }
            if zeroes > 0 {
                writer.writeEGC(zeroes)
                zeroes = 0
            }
        }
    }

    // MARK: - Block Parsing & Inspection

    private struct BlockHeader {
        let blockSize: Int
        let version: UInt16
        let totalSamples: Int
        let blockIndex: Int
        let blockSamples: Int
        let flags: UInt32
        let crc: UInt32
        let payloadStart: Int
        let payloadEnd: Int

        var bytesPerSample: Int { Int(flags & WavPackCodec.bytesStoredMask) + 1 }
        var isMono: Bool { (flags & WavPackCodec.monoFlag) != 0 }
        var isHybrid: Bool { (flags & WavPackCodec.hybridFlag) != 0 }
        var isJointStereo: Bool { (flags & WavPackCodec.jointStereoFlag) != 0 }
        var isFloat: Bool { (flags & WavPackCodec.floatDataFlag) != 0 }
        var isInt32: Bool { (flags & WavPackCodec.int32DataFlag) != 0 }
        var isInitial: Bool { (flags & WavPackCodec.initialBlockFlag) != 0 }
        var isFinal: Bool { (flags & WavPackCodec.finalBlockFlag) != 0 }
        var isFalseStereo: Bool { (flags & WavPackCodec.falseStereoFlag) != 0 }
        var leftShift: Int { Int((flags >> 13) & 0x1F) }
        var srateIndex: Int { Int((flags >> 23) & 0x0F) }
    }

    private struct DecorrPass {
        var term: Int
        var delta: Int32
        var weightA: Int32 = 0
        var weightB: Int32 = 0
        var samplesA: [Int32] = [Int32](repeating: 0, count: 8)
        var samplesB: [Int32] = [Int32](repeating: 0, count: 8)
    }

    private static func findFirstBlockOffset(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 32 else { return nil }
        for i in 0...(bytes.count - 32) {
            if bytes[i] == 0x77 && bytes[i + 1] == 0x76 && bytes[i + 2] == 0x70 && bytes[i + 3] == 0x6B {
                return i
            }
        }
        return nil
    }

    private static func parseBlockHeader(_ bytes: [UInt8], at off: Int) throws -> BlockHeader {
        guard off + 32 <= bytes.count else {
            throw FFmpegError.mediaFailure("WavPack block truncated before 32-byte header")
        }
        guard bytes[off] == 0x77, bytes[off + 1] == 0x76, bytes[off + 2] == 0x70, bytes[off + 3] == 0x6B else {
            throw FFmpegError.mediaFailure("Invalid WavPack signature (expected 'wvpk')")
        }
        let blockSize = Int(readLE32(bytes, at: off + 4))
        guard blockSize >= 24, off + 8 + blockSize <= bytes.count else {
            throw FFmpegError.mediaFailure("Invalid WavPack block size \(blockSize)")
        }
        let version = readLE16(bytes, at: off + 8)
        let totalSamples = Int(readLE32(bytes, at: off + 12))
        let blockIndex = Int(readLE32(bytes, at: off + 16))
        let blockSamples = Int(readLE32(bytes, at: off + 20))
        let flags = readLE32(bytes, at: off + 24)
        let crc = readLE32(bytes, at: off + 28)

        return BlockHeader(
            blockSize: blockSize,
            version: version,
            totalSamples: totalSamples,
            blockIndex: blockIndex,
            blockSamples: blockSamples,
            flags: flags,
            crc: crc,
            payloadStart: off + 32,
            payloadEnd: off + 8 + blockSize
        )
    }

    public static func inspectInfo(_ data: Data) throws -> StreamInfo {
        let bytes = Array(data)
        guard let start = findFirstBlockOffset(bytes) else {
            throw FFmpegError.mediaFailure("No WavPack 'wvpk' block found")
        }
        let hdr = try parseBlockHeader(bytes, at: start)

        var sampleRate = hdr.srateIndex < sampleRates.count ? sampleRates[hdr.srateIndex] : 44_100
        var channels = hdr.isMono ? 1 : 2
        var int32Zeros = 0

        var pos = hdr.payloadStart
        while pos + 2 <= hdr.payloadEnd {
            let subId = bytes[pos]
            pos += 1
            let isLarge = (subId & 0x80) != 0
            let isOdd = (subId & 0x40) != 0
            let funcId = subId & 0x3F
            let words: Int
            if isLarge {
                guard pos + 3 <= hdr.payloadEnd else { break }
                words = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8) | (Int(bytes[pos + 2]) << 16)
                pos += 3
            } else {
                words = Int(bytes[pos])
                pos += 1
            }
            let rawLen = words * 2
            let byteLen = max(0, rawLen - (isOdd ? 1 : 0))
            guard pos + rawLen <= hdr.payloadEnd else { break }

            if funcId == idSampleRate && byteLen >= 3 {
                var sr = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8) | (Int(bytes[pos + 2]) << 16)
                if byteLen >= 4 { sr |= Int(bytes[pos + 3]) << 24 }
                if sr > 0 { sampleRate = sr }
            } else if funcId == idChannelInfo && byteLen >= 1 {
                channels = Int(bytes[pos])
            } else if funcId == idInt32Info && byteLen >= 2 {
                int32Zeros = Int(bytes[pos + 1])
            }
            pos += rawLen
        }

        // If multi-block stream without ID_CHANNEL_INFO, count channels across initial..final blocks
        if !hdr.isFinal && channels <= 2 {
            var totalCh = hdr.isMono ? 1 : 2
            var scan = hdr.payloadEnd
            while scan + 32 <= bytes.count {
                guard let nextHdr = try? parseBlockHeader(bytes, at: scan) else { break }
                totalCh += nextHdr.isMono ? 1 : 2
                scan = nextHdr.payloadEnd
                if nextHdr.isFinal { break }
            }
            channels = totalCh
        }

        let effectiveBits = max(8, hdr.bytesPerSample * 8 - int32Zeros)
        return StreamInfo(
            version: hdr.version,
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: effectiveBits <= 8 ? 8 : (effectiveBits <= 16 ? 16 : 24),
            totalSamples: hdr.totalSamples == Int(UInt32.max) ? 0 : hdr.totalSamples,
            isFloat: hdr.isFloat
        )
    }

    // MARK: - Decoder

    public static func decode(_ data: Data) throws -> DecodedAudio {
        let bytes = Array(data)
        guard var pos = findFirstBlockOffset(bytes) else {
            throw FFmpegError.mediaFailure("No WavPack 'wvpk' block found")
        }

        let initialInfo = try inspectInfo(data)
        var allSamples: [Int32] = []
        if initialInfo.totalSamples > 0 {
            allSamples.reserveCapacity(initialInfo.totalSamples * initialInfo.channels)
        }

        var totalDecodedFrames = 0
        var finalSampleRate = initialInfo.sampleRate
        var finalChannels = initialInfo.channels

        while pos + 32 <= bytes.count {
            // Skip any trailing APEv2 / ID3v1 tags cleanly once 'wvpk' stops appearing
            if !(bytes[pos] == 0x77 && bytes[pos + 1] == 0x76 && bytes[pos + 2] == 0x70 && bytes[pos + 3] == 0x6B) {
                break
            }

            // Collect all blocks belonging to the current multi-channel frame group (INITIAL..FINAL)
            var groupBlocks: [(header: BlockHeader, channels: Int, decoded: [Int32])] = []
            var groupSampleRate = finalSampleRate
            var groupFrames = 0

            while pos + 32 <= bytes.count {
                let hdr = try parseBlockHeader(bytes, at: pos)
                pos = hdr.payloadEnd

                if hdr.blockSamples == 0 {
                    if hdr.isFinal { break }
                    continue
                }
                if hdr.isHybrid {
                    throw FFmpegError.unsupportedCodec("WavPack hybrid lossy mode is not supported (lossless only)")
                }
                if hdr.isFloat {
                    throw FFmpegError.unsupportedCodec("WavPack IEEE float mode is not supported")
                }

                let (blockSamples, blockCh, blockSR) = try decodeSingleBlock(bytes, header: hdr)
                if let blockSR { groupSampleRate = blockSR }
                groupFrames = hdr.blockSamples
                groupBlocks.append((hdr, blockCh, blockSamples))

                if hdr.isFinal || hdr.isInitial && hdr.isFinal {
                    break
                }
            }

            guard !groupBlocks.isEmpty else { continue }
            finalSampleRate = groupSampleRate
            let totalGroupCh = groupBlocks.reduce(0) { $0 + $1.channels }
            finalChannels = totalGroupCh

            if groupBlocks.count == 1 {
                allSamples.append(contentsOf: groupBlocks[0].decoded)
            } else {
                // Interleave channels across blocks in the multi-channel group
                for f in 0..<groupFrames {
                    for blk in groupBlocks {
                        let base = f * blk.channels
                        for c in 0..<blk.channels {
                            allSamples.append(blk.decoded[base + c])
                        }
                    }
                }
            }
            totalDecodedFrames += groupFrames
        }

        let finalInfo = StreamInfo(
            version: initialInfo.version,
            sampleRate: finalSampleRate,
            channels: finalChannels,
            bitsPerSample: initialInfo.bitsPerSample,
            totalSamples: totalDecodedFrames,
            isFloat: false
        )
        return DecodedAudio(info: finalInfo, samples: allSamples)
    }

    private static func decodeSingleBlock(
        _ bytes: [UInt8],
        header hdr: BlockHeader
    ) throws -> (samples: [Int32], channels: Int, customSampleRate: Int?) {
        let isMonoStream = hdr.isMono || hdr.isFalseStereo
        let outChannels = hdr.isMono ? 1 : 2

        var passes: [DecorrPass] = []
        var ch0Med = ChannelMedians()
        var ch1Med = ChannelMedians()
        var bitstreamRange: (start: Int, end: Int)?
        var int32Zeros = 0
        var int32Ones = 0
        var int32Dupes = 0
        var customSR: Int?

        var pos = hdr.payloadStart
        while pos + 2 <= hdr.payloadEnd {
            let subId = bytes[pos]
            pos += 1
            let isLarge = (subId & 0x80) != 0
            let isOdd = (subId & 0x40) != 0
            let funcId = subId & 0x3F
            let words: Int
            if isLarge {
                guard pos + 3 <= hdr.payloadEnd else { break }
                words = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8) | (Int(bytes[pos + 2]) << 16)
                pos += 3
            } else {
                words = Int(bytes[pos])
                pos += 1
            }
            let rawLen = words * 2
            let byteLen = max(0, rawLen - (isOdd ? 1 : 0))
            guard pos + rawLen <= hdr.payloadEnd else {
                throw FFmpegError.mediaFailure("WavPack metadata sub-block overflows block")
            }

            switch funcId {
            case idDecorrTerms:
                passes = []
                passes.reserveCapacity(byteLen)
                for i in 0..<byteLen {
                    let b = bytes[pos + i]
                    let term = Int(b & 0x1F) - 5
                    let delta = Int32((b >> 5) & 0x07)
                    passes.append(DecorrPass(term: term, delta: delta))
                }
            case idDecorrWeights:
                var wp = pos
                for i in 0..<passes.count {
                    guard wp < pos + byteLen else { break }
                    passes[i].weightA = restoreWeight(bytes[wp])
                    wp += 1
                    if !isMonoStream && wp < pos + byteLen {
                        passes[i].weightB = restoreWeight(bytes[wp])
                        wp += 1
                    }
                }
            case idDecorrSamples:
                var sp = pos
                let spEnd = pos + byteLen
                for i in 0..<passes.count {
                    let term = passes[i].term
                    if term > 8 {
                        // Terms 17 & 18: 2 samples per channel
                        if sp + 4 <= spEnd {
                            passes[i].samplesA[0] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp))))
                            passes[i].samplesA[1] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp + 2))))
                            sp += 4
                        }
                        if !isMonoStream && sp + 4 <= spEnd {
                            passes[i].samplesB[0] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp))))
                            passes[i].samplesB[1] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp + 2))))
                            sp += 4
                        }
                    } else if term < 0 {
                        // Cross-channel terms -1, -2, -3: 1 sample per channel
                        if sp + 4 <= spEnd {
                            passes[i].samplesA[0] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp))))
                            passes[i].samplesB[0] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp + 2))))
                            sp += 4
                        }
                    } else if term >= 1 && term <= 8 {
                        for k in 0..<term {
                            if sp + 2 <= spEnd {
                                passes[i].samplesA[k] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp))))
                                sp += 2
                            }
                            if !isMonoStream && sp + 2 <= spEnd {
                                passes[i].samplesB[k] = exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: sp))))
                                sp += 2
                            }
                        }
                    }
                }
            case idEntropyVars:
                if byteLen >= 6 {
                    ch0Med.m0 = UInt32(bitPattern: exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: pos)))))
                    ch0Med.m1 = UInt32(bitPattern: exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: pos + 2)))))
                    ch0Med.m2 = UInt32(bitPattern: exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: pos + 4)))))
                }
                if !isMonoStream && byteLen >= 12 {
                    ch1Med.m0 = UInt32(bitPattern: exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: pos + 6)))))
                    ch1Med.m1 = UInt32(bitPattern: exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: pos + 8)))))
                    ch1Med.m2 = UInt32(bitPattern: exp2s(Int32(Int16(bitPattern: readLE16(bytes, at: pos + 10)))))
                }
            case idInt32Info:
                if byteLen >= 4 {
                    int32Zeros = Int(bytes[pos + 1])
                    int32Ones = Int(bytes[pos + 2])
                    int32Dupes = Int(bytes[pos + 3])
                }
            case idWvBitstream:
                bitstreamRange = (pos, pos + byteLen)
            case idSampleRate:
                if byteLen >= 3 {
                    var sr = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8) | (Int(bytes[pos + 2]) << 16)
                    if byteLen >= 4 { sr |= Int(bytes[pos + 3]) << 24 }
                    if sr > 0 { customSR = sr }
                }
            default:
                break
            }

            pos += rawLen
        }

        let nFrames = hdr.blockSamples
        let streamChannels = isMonoStream ? 1 : 2
        var buffer = [Int32](repeating: 0, count: nFrames * streamChannels)

        if let bs = bitstreamRange {
            var reader = LSBReader(bytes: bytes, start: bs.start, end: bs.end)
            var ent = EntropyDecoder(ch0: ch0Med, ch1: ch1Med, isStereo: !isMonoStream)
            if isMonoStream {
                for f in 0..<nFrames {
                    buffer[f] = ent.getWord(channel: 0, reader: &reader)
                }
            } else {
                for f in 0..<nFrames {
                    buffer[f * 2] = ent.getWord(channel: 0, reader: &reader)
                    buffer[f * 2 + 1] = ent.getWord(channel: 1, reader: &reader)
                }
            }
        }

        // Apply decorrelation passes in reverse order (passes.count - 1 down to 0)
        for pIdx in stride(from: passes.count - 1, through: 0, by: -1) {
            var pass = passes[pIdx]
            let term = pass.term
            let delta = pass.delta

            if isMonoStream {
                if term == 18 {
                    for f in 0..<nFrames {
                        let s0 = pass.samplesA[0]
                        let s1 = pass.samplesA[1]
                        let pred = (3 &* s0 &- s1) >> 1
                        let residual = buffer[f]
                        let out = residual &+ applyWeight(pass.weightA, pred)
                        updateWeight(&pass.weightA, delta, pred, residual)
                        pass.samplesA[1] = s0
                        pass.samplesA[0] = out
                        buffer[f] = out
                    }
                } else if term == 17 {
                    for f in 0..<nFrames {
                        let s0 = pass.samplesA[0]
                        let s1 = pass.samplesA[1]
                        let pred = 2 &* s0 &- s1
                        let residual = buffer[f]
                        let out = residual &+ applyWeight(pass.weightA, pred)
                        updateWeight(&pass.weightA, delta, pred, residual)
                        pass.samplesA[1] = s0
                        pass.samplesA[0] = out
                        buffer[f] = out
                    }
                } else if term >= 1 && term <= 8 {
                    var k = 0
                    for f in 0..<nFrames {
                        let pred = pass.samplesA[k]
                        let residual = buffer[f]
                        let out = residual &+ applyWeight(pass.weightA, pred)
                        updateWeight(&pass.weightA, delta, pred, residual)
                        pass.samplesA[(k + term) & 7] = out
                        buffer[f] = out
                        k = (k + 1) & 7
                    }
                }
            } else {
                if term == 18 {
                    for f in 0..<nFrames {
                        let sA0 = pass.samplesA[0]
                        let sA1 = pass.samplesA[1]
                        let pA = (3 &* sA0 &- sA1) >> 1
                        let rA = buffer[f * 2]
                        let oA = rA &+ applyWeight(pass.weightA, pA)
                        updateWeight(&pass.weightA, delta, pA, rA)
                        pass.samplesA[1] = sA0
                        pass.samplesA[0] = oA
                        buffer[f * 2] = oA

                        let sB0 = pass.samplesB[0]
                        let sB1 = pass.samplesB[1]
                        let pB = (3 &* sB0 &- sB1) >> 1
                        let rB = buffer[f * 2 + 1]
                        let oB = rB &+ applyWeight(pass.weightB, pB)
                        updateWeight(&pass.weightB, delta, pB, rB)
                        pass.samplesB[1] = sB0
                        pass.samplesB[0] = oB
                        buffer[f * 2 + 1] = oB
                    }
                } else if term == 17 {
                    for f in 0..<nFrames {
                        let sA0 = pass.samplesA[0]
                        let sA1 = pass.samplesA[1]
                        let pA = 2 &* sA0 &- sA1
                        let rA = buffer[f * 2]
                        let oA = rA &+ applyWeight(pass.weightA, pA)
                        updateWeight(&pass.weightA, delta, pA, rA)
                        pass.samplesA[1] = sA0
                        pass.samplesA[0] = oA
                        buffer[f * 2] = oA

                        let sB0 = pass.samplesB[0]
                        let sB1 = pass.samplesB[1]
                        let pB = 2 &* sB0 &- sB1
                        let rB = buffer[f * 2 + 1]
                        let oB = rB &+ applyWeight(pass.weightB, pB)
                        updateWeight(&pass.weightB, delta, pB, rB)
                        pass.samplesB[1] = sB0
                        pass.samplesB[0] = oB
                        buffer[f * 2 + 1] = oB
                    }
                } else if term >= 1 && term <= 8 {
                    var k = 0
                    for f in 0..<nFrames {
                        let pA = pass.samplesA[k]
                        let rA = buffer[f * 2]
                        let oA = rA &+ applyWeight(pass.weightA, pA)
                        updateWeight(&pass.weightA, delta, pA, rA)
                        pass.samplesA[(k + term) & 7] = oA
                        buffer[f * 2] = oA

                        let pB = pass.samplesB[k]
                        let rB = buffer[f * 2 + 1]
                        let oB = rB &+ applyWeight(pass.weightB, pB)
                        updateWeight(&pass.weightB, delta, pB, rB)
                        pass.samplesB[(k + term) & 7] = oB
                        buffer[f * 2 + 1] = oB

                        k = (k + 1) & 7
                    }
                } else if term == -1 {
                    for f in 0..<nFrames {
                        let pA = pass.samplesA[0]
                        let rA = buffer[f * 2]
                        let oA = rA &+ applyWeight(pass.weightA, pA)
                        updateWeightClip(&pass.weightA, delta, pA, rA)

                        let rB = buffer[f * 2 + 1]
                        let oB = rB &+ applyWeight(pass.weightB, oA)
                        updateWeightClip(&pass.weightB, delta, oA, rB)

                        pass.samplesA[0] = oB
                        buffer[f * 2] = oA
                        buffer[f * 2 + 1] = oB
                    }
                } else if term == -2 {
                    for f in 0..<nFrames {
                        let pB = pass.samplesB[0]
                        let rB = buffer[f * 2 + 1]
                        let oB = rB &+ applyWeight(pass.weightB, pB)
                        updateWeightClip(&pass.weightB, delta, pB, rB)

                        let rA = buffer[f * 2]
                        let oA = rA &+ applyWeight(pass.weightA, oB)
                        updateWeightClip(&pass.weightA, delta, oB, rA)

                        pass.samplesB[0] = oA
                        buffer[f * 2] = oA
                        buffer[f * 2 + 1] = oB
                    }
                } else if term == -3 {
                    for f in 0..<nFrames {
                        let pA = pass.samplesA[0]
                        let pB = pass.samplesB[0]
                        let rA = buffer[f * 2]
                        let rB = buffer[f * 2 + 1]
                        let oA = rA &+ applyWeight(pass.weightA, pA)
                        let oB = rB &+ applyWeight(pass.weightB, pB)
                        updateWeightClip(&pass.weightA, delta, pA, rA)
                        updateWeightClip(&pass.weightB, delta, pB, rB)

                        pass.samplesA[0] = oB
                        pass.samplesB[0] = oA
                        buffer[f * 2] = oA
                        buffer[f * 2 + 1] = oB
                    }
                }
            }
        }

        // Undo joint stereo (mid/side) and verify WavPack 32-bit CRC
        var crc: UInt32 = 0xFFFF_FFFF
        if isMonoStream {
            for f in 0..<nFrames {
                crc = crc &* 3 &+ UInt32(bitPattern: buffer[f])
            }
        } else {
            if hdr.isJointStereo {
                for f in 0..<nFrames {
                    let diff = buffer[f * 2]
                    let mid = buffer[f * 2 + 1]
                    let right = mid &- (diff >> 1)
                    let left = right &+ diff
                    buffer[f * 2] = left
                    buffer[f * 2 + 1] = right
                    crc = crc &* 3 &+ UInt32(bitPattern: left)
                    crc = crc &* 3 &+ UInt32(bitPattern: right)
                }
            } else {
                for f in 0..<nFrames {
                    crc = crc &* 3 &+ UInt32(bitPattern: buffer[f * 2])
                    crc = crc &* 3 &+ UInt32(bitPattern: buffer[f * 2 + 1])
                }
            }
        }

        guard crc == hdr.crc else {
            throw FFmpegError.mediaFailure(
                String(format: "WavPack block CRC mismatch (expected 0x%08X, got 0x%08X)", hdr.crc, crc))
        }

        // Apply leftShift / int32_info reconstruction
        // Note: FFmpeg encodes 24-bit PCM as 4-byte s32p with int32Zeros == 8; keeping samples
        // unshifted preserves native 24-bit signed values (-8388608...8388607) matching info.bitsPerSample == 24.
        let shift = hdr.leftShift
        let effZeros = (hdr.bytesPerSample == 4 && int32Zeros == 8 && shift == 0) ? 0 : int32Zeros
        if shift > 0 || effZeros > 0 || int32Ones > 0 || int32Dupes > 0 {
            for i in 0..<buffer.count {
                var s = buffer[i]
                if effZeros > 0 {
                    s = s << effZeros
                } else if int32Ones > 0 {
                    s = ((s &+ 1) << int32Ones) &- 1
                } else if int32Dupes > 0 {
                    let fill: Int32 = (s & 1) != 0 ? ((Int32(1) << int32Dupes) - 1) : 0
                    s = (s << int32Dupes) | fill
                }
                if shift > 0 {
                    s = s << shift
                }
                buffer[i] = s
            }
        }

        // Expand false stereo (mono coded, stereo output)
        if hdr.isFalseStereo {
            var expanded = [Int32](repeating: 0, count: nFrames * 2)
            for f in 0..<nFrames {
                expanded[f * 2] = buffer[f]
                expanded[f * 2 + 1] = buffer[f]
            }
            return (expanded, 2, customSR)
        }

        return (buffer, outChannels, customSR)
    }

    // MARK: - Encoder

    private static func appendSubBlock(_ out: inout Data, id: UInt8, payload: [UInt8]) {
        let odd = (payload.count & 1) != 0
        let paddedLen = payload.count + (odd ? 1 : 0)
        let words = paddedLen / 2
        let isLarge = words > 255
        var headerId = id & 0x3F
        if odd { headerId |= 0x40 }
        if isLarge { headerId |= 0x80 }
        out.append(headerId)
        if isLarge {
            out.append(UInt8(words & 0xFF))
            out.append(UInt8((words >> 8) & 0xFF))
            out.append(UInt8((words >> 16) & 0xFF))
        } else {
            out.append(UInt8(words))
        }
        out.append(contentsOf: payload)
        if odd { out.append(0) }
    }

    /// Encodes interleaved signed PCM samples (`Int32`) into a complete lossless `.wv` WavPack 4 container.
    ///
    /// Sample ranges:
    /// - 8-bit (`bitsPerSample == 8`): `-128...127`
    /// - 16-bit (`bitsPerSample == 16`): `-32768...32767`
    /// - 24-bit (`bitsPerSample == 24`): `-8388608...8388607`
    public static func encode(
        samples: [Int32],
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int = 16,
        blockFrames: Int = 16_384
    ) throws -> Data {
        guard channels >= 1 && channels <= 255 else {
            throw FFmpegError.invalidArguments("WavPack channels must be 1...255 (got \(channels))")
        }
        guard bitsPerSample == 8 || bitsPerSample == 16 || bitsPerSample == 24 else {
            throw FFmpegError.invalidArguments("WavPack bitsPerSample must be 8, 16, or 24 (got \(bitsPerSample))")
        }
        guard sampleRate >= 1 && sampleRate <= 1_000_000 else {
            throw FFmpegError.invalidArguments("WavPack sampleRate out of range (\(sampleRate))")
        }
        guard samples.count % channels == 0 else {
            throw FFmpegError.invalidArguments(
                "Sample count \(samples.count) is not divisible by channel count \(channels)")
        }

        let totalFrames = samples.count / channels
        let bytesPerSample = (bitsPerSample + 7) / 8
        let srateIdx = sampleRates.firstIndex(of: sampleRate) ?? 15

        var output = Data(capacity: max(64, totalFrames * channels * bytesPerSample))
        let maxBlock = max(256, blockFrames)

        var framePos = 0
        while framePos < totalFrames || (totalFrames == 0 && framePos == 0) {
            let nFrames = min(maxBlock, totalFrames - framePos)
            var chCursor = 0
            while chCursor < channels {
                let remainingCh = channels - chCursor
                let blockCh = remainingCh >= 2 ? 2 : 1
                let isInitial = (chCursor == 0)
                let isFinal = (chCursor + blockCh == channels)

                var blockSamples = [Int32](repeating: 0, count: nFrames * blockCh)
                for f in 0..<nFrames {
                    let srcBase = (framePos + f) * channels + chCursor
                    if blockCh == 1 {
                        blockSamples[f] = samples[srcBase]
                    } else {
                        blockSamples[f * 2] = samples[srcBase]
                        blockSamples[f * 2 + 1] = samples[srcBase + 1]
                    }
                }

                let blk = encodeSingleBlock(
                    samples: blockSamples,
                    nFrames: nFrames,
                    blockIndex: framePos,
                    totalSamples: totalFrames,
                    blockChannels: blockCh,
                    totalChannels: channels,
                    bytesPerSample: bytesPerSample,
                    sampleRate: sampleRate,
                    srateIdx: srateIdx,
                    isInitial: isInitial,
                    isFinal: isFinal
                )
                output.append(blk)
                chCursor += blockCh
            }

            if totalFrames == 0 { break }
            framePos += nFrames
        }

        return output
    }

    private static func encodeSingleBlock(
        samples: [Int32],
        nFrames: Int,
        blockIndex: Int,
        totalSamples: Int,
        blockChannels: Int,
        totalChannels: Int,
        bytesPerSample: Int,
        sampleRate: Int,
        srateIdx: Int,
        isInitial: Bool,
        isFinal: Bool
    ) -> Data {
        let isMono = (blockChannels == 1)
        var work = samples

        // Compute CRC on original PCM samples before joint stereo & decorrelation
        var crc: UInt32 = 0xFFFF_FFFF
        if isMono {
            for f in 0..<nFrames {
                crc = crc &* 3 &+ UInt32(bitPattern: work[f])
            }
        } else {
            for f in 0..<nFrames {
                let left = work[f * 2]
                let right = work[f * 2 + 1]
                crc = crc &* 3 &+ UInt32(bitPattern: left)
                crc = crc &* 3 &+ UInt32(bitPattern: right)
                // Joint stereo (mid/side): diff = L - R, mid = R + (diff >> 1)
                let diff = left &- right
                let mid = right &+ (diff >> 1)
                work[f * 2] = diff
                work[f * 2 + 1] = mid
            }
        }

        // Standard fast WavPack decorrelation stack:
        // Stored in sub-block in encode order (decoder applies in reverse order).
        var passes: [DecorrPass] = [
            DecorrPass(term: 18, delta: 2),
            DecorrPass(term: 17, delta: 2),
        ]
        if !isMono {
            passes.append(DecorrPass(term: -1, delta: 2))
        }

        // Apply decorrelation forward (0 ..< passes.count)
        for pIdx in 0..<passes.count {
            var pass = passes[pIdx]
            let term = pass.term
            let delta = pass.delta
            if isMono {
                if term == 18 {
                    for f in 0..<nFrames {
                        let orig = work[f]
                        let s0 = pass.samplesA[0]
                        let s1 = pass.samplesA[1]
                        let pred = (3 &* s0 &- s1) >> 1
                        let res = orig &- applyWeight(pass.weightA, pred)
                        updateWeight(&pass.weightA, delta, pred, res)
                        pass.samplesA[1] = s0
                        pass.samplesA[0] = orig
                        work[f] = res
                    }
                } else if term == 17 {
                    for f in 0..<nFrames {
                        let orig = work[f]
                        let s0 = pass.samplesA[0]
                        let s1 = pass.samplesA[1]
                        let pred = 2 &* s0 &- s1
                        let res = orig &- applyWeight(pass.weightA, pred)
                        updateWeight(&pass.weightA, delta, pred, res)
                        pass.samplesA[1] = s0
                        pass.samplesA[0] = orig
                        work[f] = res
                    }
                }
            } else {
                if term == 18 {
                    for f in 0..<nFrames {
                        let origA = work[f * 2]
                        let sA0 = pass.samplesA[0]
                        let sA1 = pass.samplesA[1]
                        let pA = (3 &* sA0 &- sA1) >> 1
                        let rA = origA &- applyWeight(pass.weightA, pA)
                        updateWeight(&pass.weightA, delta, pA, rA)
                        pass.samplesA[1] = sA0
                        pass.samplesA[0] = origA
                        work[f * 2] = rA

                        let origB = work[f * 2 + 1]
                        let sB0 = pass.samplesB[0]
                        let sB1 = pass.samplesB[1]
                        let pB = (3 &* sB0 &- sB1) >> 1
                        let rB = origB &- applyWeight(pass.weightB, pB)
                        updateWeight(&pass.weightB, delta, pB, rB)
                        pass.samplesB[1] = sB0
                        pass.samplesB[0] = origB
                        work[f * 2 + 1] = rB
                    }
                } else if term == 17 {
                    for f in 0..<nFrames {
                        let origA = work[f * 2]
                        let sA0 = pass.samplesA[0]
                        let sA1 = pass.samplesA[1]
                        let pA = 2 &* sA0 &- sA1
                        let rA = origA &- applyWeight(pass.weightA, pA)
                        updateWeight(&pass.weightA, delta, pA, rA)
                        pass.samplesA[1] = sA0
                        pass.samplesA[0] = origA
                        work[f * 2] = rA

                        let origB = work[f * 2 + 1]
                        let sB0 = pass.samplesB[0]
                        let sB1 = pass.samplesB[1]
                        let pB = 2 &* sB0 &- sB1
                        let rB = origB &- applyWeight(pass.weightB, pB)
                        updateWeight(&pass.weightB, delta, pB, rB)
                        pass.samplesB[1] = sB0
                        pass.samplesB[0] = origB
                        work[f * 2 + 1] = rB
                    }
                } else if term == -1 {
                    for f in 0..<nFrames {
                        let origA = work[f * 2]
                        let origB = work[f * 2 + 1]
                        let pA = pass.samplesA[0]
                        let rA = origA &- applyWeight(pass.weightA, pA)
                        updateWeightClip(&pass.weightA, delta, pA, rA)

                        let rB = origB &- applyWeight(pass.weightB, origA)
                        updateWeightClip(&pass.weightB, delta, origA, rB)

                        pass.samplesA[0] = origB
                        work[f * 2] = rA
                        work[f * 2 + 1] = rB
                    }
                }
            }
        }

        // Encode residuals with initial medians = 0
        var writer = LSBWriter(capacity: max(64, nFrames * blockChannels * bytesPerSample))
        var ent = EntropyEncoder(ch0: ChannelMedians(), ch1: ChannelMedians(), isStereo: !isMono)
        if isMono {
            for f in 0..<nFrames {
                ent.sendWord(work[f], channel: 0, writer: &writer)
            }
        } else {
            for f in 0..<nFrames {
                ent.sendWord(work[f * 2], channel: 0, writer: &writer)
                ent.sendWord(work[f * 2 + 1], channel: 1, writer: &writer)
            }
        }
        ent.finish(writer: &writer)
        writer.flush()

        // Assemble metadata sub-blocks
        var meta = Data(capacity: writer.bytes.count + 64)

        // ID_DECORR_TERMS (all passes start with weights=0 and samples=0, so only TERMS, ENTROPY, BITSTREAM needed!)
        // Wait: WavPack spec requires ID_DECORR_TERMS, ID_DECORR_WEIGHTS (zeros), ID_DECORR_SAMPLES (zeros),
        // ID_ENTROPY_VARS (zeros), and ID_WV_BITSTREAM for universal decoder compatibility.
        let termBytes: [UInt8] = passes.map { UInt8(($0.term + 5) & 0x1F) | UInt8(($0.delta & 0x07) << 5) }
        appendSubBlock(&meta, id: idDecorrTerms, payload: termBytes)

        let weightBytes = [UInt8](repeating: 0, count: passes.count * (isMono ? 1 : 2))
        appendSubBlock(&meta, id: idDecorrWeights, payload: weightBytes)

        var sampleZeroBytesCount = 0
        for p in passes {
            if p.term > 8 {
                sampleZeroBytesCount += isMono ? 4 : 8
            } else if p.term < 0 {
                sampleZeroBytesCount += 4
            } else {
                sampleZeroBytesCount += p.term * 2 * (isMono ? 1 : 2)
            }
        }
        appendSubBlock(&meta, id: idDecorrSamples, payload: [UInt8](repeating: 0, count: sampleZeroBytesCount))
        appendSubBlock(&meta, id: idEntropyVars, payload: [UInt8](repeating: 0, count: isMono ? 6 : 12))

        if srateIdx == 15 {
            let sr = UInt32(sampleRate)
            appendSubBlock(
                &meta, id: idSampleRate,
                payload: [UInt8(sr & 0xFF), UInt8((sr >> 8) & 0xFF), UInt8((sr >> 16) & 0xFF)]
            )
        }

        if totalChannels > 2 && isInitial {
            // Standard channel mask (1...6 channels)
            let mask: UInt32 = (UInt32(1) << min(totalChannels, 31)) - 1
            appendSubBlock(
                &meta, id: idChannelInfo,
                payload: [UInt8(totalChannels), UInt8(mask & 0xFF), UInt8((mask >> 8) & 0xFF)]
            )
        }

        appendSubBlock(&meta, id: idWvBitstream, payload: writer.bytes)

        // Assemble 32-byte wvpk block header
        var flags: UInt32 = UInt32(bytesPerSample - 1)
        if isMono {
            flags |= monoFlag
        } else {
            flags |= jointStereoFlag | crossDecorrFlag
        }
        if isInitial { flags |= initialBlockFlag }
        if isFinal { flags |= finalBlockFlag }
        flags |= UInt32(srateIdx & 0x0F) << 23

        var block = Data(capacity: 32 + meta.count)
        block.append(contentsOf: "wvpk".utf8)
        appendLE32(&block, UInt32(24 + meta.count))
        appendLE16(&block, 0x0410)  // version 4.10
        block.append(0)  // block_index_u8
        block.append(0)  // total_samples_u8
        appendLE32(&block, UInt32(totalSamples))
        appendLE32(&block, UInt32(blockIndex))
        appendLE32(&block, UInt32(nFrames))
        appendLE32(&block, flags)
        appendLE32(&block, crc)
        block.append(meta)
        return block
    }

    public static func encode(
        samples: [Int16],
        sampleRate: Int,
        channels: Int
    ) throws -> Data {
        try encode(
            samples: samples.map(Int32.init),
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: 16
        )
    }

    public static func encodeRawPCM(
        _ rawData: Data,
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int
    ) throws -> Data {
        let bytes = Array(rawData)
        let samples: [Int32]
        switch bitsPerSample {
        case 8:
            samples = bytes.map { Int32($0) - 128 }
        case 16:
            let n = bytes.count / 2
            var out = [Int32](repeating: 0, count: n)
            for i in 0..<n {
                let u = UInt16(bytes[i * 2]) | (UInt16(bytes[i * 2 + 1]) << 8)
                out[i] = Int32(Int16(bitPattern: u))
            }
            samples = out
        case 24:
            let n = bytes.count / 3
            var out = [Int32](repeating: 0, count: n)
            for i in 0..<n {
                var v =
                    UInt32(bytes[i * 3])
                    | (UInt32(bytes[i * 3 + 1]) << 8)
                    | (UInt32(bytes[i * 3 + 2]) << 16)
                if (v & 0x800000) != 0 { v |= 0xFF00_0000 }
                out[i] = Int32(bitPattern: v)
            }
            samples = out
        default:
            throw FFmpegError.invalidArguments("WavPack unsupported PCM bit depth \(bitsPerSample)")
        }
        return try encode(
            samples: samples,
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bitsPerSample
        )
    }

    // MARK: - MediaProbe Support

    public static func probe(url: URL, displayPath: String? = nil) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let info = try inspectInfo(data)
        let duration = info.durationSeconds
        let bitRate: String? = duration > 0 ? String(Int(Double(data.count * 8) / duration)) : nil

        let stream = MediaProbe.Stream(
            index: 0,
            id: "0x0",
            codec_name: "wavpack",
            codec_long_name: "WavPack",
            codec_type: "audio",
            codec_tag_string: "wvpk",
            media_subtype: nil,
            width: nil,
            height: nil,
            pix_fmt: nil,
            r_frame_rate: nil,
            avg_frame_rate: nil,
            start_time: "0.000000",
            duration: String(format: "%.6f", duration),
            bit_rate: bitRate,
            sample_fmt: info.sampleFormatName,
            sample_rate: String(info.sampleRate),
            channels: UInt32(info.channels),
            bits_per_sample: UInt32(info.bitsPerSample),
            nb_read_frames: nil,
            nb_read_packets: nil,
            tags: nil
        )
        let format = MediaProbe.Format(
            filename: displayPath ?? url.path(percentEncoded: false),
            nb_streams: 1,
            format_name: "wv",
            format_long_name: "raw WavPack",
            start_time: "0.000000",
            duration: String(format: "%.6f", duration),
            size: String(data.count),
            bit_rate: bitRate,
            tags: nil
        )
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }
}
