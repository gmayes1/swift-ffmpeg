import Foundation

/// Pure-Swift audio/video codecs and bitstream parsers:
/// Microsoft ADPCM (`adpcm_ms`), unsigned PCM (`pcm_u16le/be`, `pcm_u32le/be`),
/// MPEG-1/2/3 audio frame header parser, FLAC STREAMINFO parser, AC-3/E-AC-3 syncframe parser,
/// and Exp-Golomb bit reader for H.264/HEVC parameter sets.
public enum AdditionalCodecs {

    // MARK: - Microsoft ADPCM (adpcm_ms)

    private static let msAdaptTable: [Int32] = [
        230, 230, 230, 230, 307, 409, 512, 614,
        768, 614, 512, 409, 307, 230, 230, 230,
    ]
    private static let msCoeff1: [Int32] = [256, 512, 0, 192, 240, 460, 392]
    private static let msCoeff2: [Int32] = [0, -256, 0, 64, 0, -208, -232]

    /// Encodes mono 16-bit PCM into a single MS-ADPCM block (7-byte header + nibbles).
    public static func encodeMSADPCMMono(_ samples: [Int16]) -> Data {
        guard samples.count >= 2 else { return Data() }
        var out = Data()
        let predictor: UInt8 = 0
        var delta: Int32 = 16
        var samp2 = Int32(samples[0])
        var samp1 = Int32(samples[1])

        out.append(predictor)
        out.append(UInt8(delta & 0xFF))
        out.append(UInt8((delta >> 8) & 0xFF))
        out.append(UInt8(bitPattern: Int8(truncatingIfNeeded: samp1 & 0xFF)))
        out.append(UInt8(bitPattern: Int8(truncatingIfNeeded: (samp1 >> 8) & 0xFF)))
        out.append(UInt8(bitPattern: Int8(truncatingIfNeeded: samp2 & 0xFF)))
        out.append(UInt8(bitPattern: Int8(truncatingIfNeeded: (samp2 >> 8) & 0xFF)))

        let c1 = msCoeff1[Int(predictor)]
        let c2 = msCoeff2[Int(predictor)]
        var highNibble: UInt8?

        for i in 2..<samples.count {
            let pred = (samp1 * c1 + samp2 * c2) / 256
            let diff = Int32(samples[i]) - pred
            var nibble = diff / max(1, delta)
            nibble = max(-8, min(7, nibble))
            let newSamp = max(-32768, min(32767, pred + nibble * delta))
            samp2 = samp1
            samp1 = newSamp
            let uNib = UInt8(nibble & 0x0F)
            delta = max(16, (msAdaptTable[Int(uNib)] * delta) / 256)
            if let hi = highNibble {
                out.append((hi << 4) | uNib)
                highNibble = nil
            } else {
                highNibble = uNib
            }
        }
        if let hi = highNibble {
            out.append(hi << 4)
        }
        return out
    }

    /// Decodes a mono MS-ADPCM block back into 16-bit PCM samples.
    public static func decodeMSADPCMMono(_ block: Data) throws -> [Int16] {
        guard block.count >= 7 else {
            throw FFmpegError.invalidArguments("MS-ADPCM block too short")
        }
        let predIdx = min(Int(block[0]), msCoeff1.count - 1)
        var delta = Int32(Int16(bitPattern: UInt16(block[1]) | (UInt16(block[2]) << 8)))
        var samp1 = Int32(Int16(bitPattern: UInt16(block[3]) | (UInt16(block[4]) << 8)))
        var samp2 = Int32(Int16(bitPattern: UInt16(block[5]) | (UInt16(block[6]) << 8)))
        let c1 = msCoeff1[predIdx]
        let c2 = msCoeff2[predIdx]

        var out: [Int16] = [Int16(clamping: samp2), Int16(clamping: samp1)]
        for byte in block.dropFirst(7) {
            for shift in [4, 0] {
                let uNib = Int((byte >> shift) & 0x0F)
                let sNib: Int32 = uNib >= 8 ? Int32(uNib) - 16 : Int32(uNib)
                let pred = (samp1 * c1 + samp2 * c2) / 256
                let newSamp = max(-32768, min(32767, pred + sNib * delta))
                samp2 = samp1
                samp1 = newSamp
                delta = max(16, (msAdaptTable[uNib] * delta) / 256)
                out.append(Int16(clamping: newSamp))
            }
        }
        return out
    }

    // MARK: - Unsigned 16-bit PCM Helpers (pcm_u16le / pcm_u16be)

    public static func encodeU16LE(_ samples: [Int16]) -> Data {
        var out = Data(capacity: samples.count * 2)
        for s in samples {
            let u = UInt16(Int32(s) + 32768)
            out.append(UInt8(u & 0xFF))
            out.append(UInt8((u >> 8) & 0xFF))
        }
        return out
    }

    public static func decodeU16LE(_ data: Data) -> [Int16] {
        let count = data.count / 2
        var out = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let u = UInt16(data[i * 2]) | (UInt16(data[i * 2 + 1]) << 8)
            out[i] = Int16(clamping: Int32(u) - 32768)
        }
        return out
    }

    // MARK: - MPEG-1/2/3 Audio Frame Header Parser

    public struct MPEGAudioHeader: Sendable, Equatable {
        public let version: Int  // 1 or 2
        public let layer: Int  // 1, 2, or 3
        public let bitrateKbps: Int
        public let sampleRate: Int
        public let channels: Int
    }

    public static func parseMPEGAudioHeader(_ data: Data) throws -> MPEGAudioHeader {
        guard data.count >= 4, data[0] == 0xFF, (data[1] & 0xE0) == 0xE0 else {
            throw FFmpegError.invalidArguments("Invalid MPEG audio frame sync")
        }
        let verBits = (data[1] >> 3) & 0x03
        let layerBits = (data[1] >> 1) & 0x03
        let version = verBits == 3 ? 1 : 2
        let layer = 4 - Int(layerBits)
        let brIdx = Int((data[2] >> 4) & 0x0F)
        let srIdx = Int((data[2] >> 2) & 0x03)
        let chMode = (data[3] >> 6) & 0x03
        let srTable = version == 1 ? [44_100, 48_000, 32_000, 44_100] : [22_050, 24_000, 16_000, 22_050]
        let brTable = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
        return MPEGAudioHeader(
            version: version,
            layer: layer,
            bitrateKbps: brTable[brIdx],
            sampleRate: srTable[srIdx],
            channels: chMode == 3 ? 1 : 2
        )
    }

    // MARK: - FLAC STREAMINFO Parser

    public struct FLACStreamInfo: Sendable, Equatable {
        public let sampleRate: Int
        public let channels: Int
        public let bitsPerSample: Int
        public let totalSamples: UInt64
    }

    public static func parseFLACStreamInfo(_ data: Data) throws -> FLACStreamInfo {
        guard data.count >= 42,
            data[0] == 0x66, data[1] == 0x4C, data[2] == 0x61, data[3] == 0x43  // "fLaC"
        else {
            throw FFmpegError.invalidArguments("Invalid FLAC magic")
        }
        // STREAMINFO block starts at byte 8 (4-byte metadata block header at 4..7)
        let b10 = UInt32(data[18])
        let b11 = UInt32(data[19])
        let b12 = UInt32(data[20])
        let b13 = UInt32(data[21])
        let sampleRate = Int((b10 << 12) | (b11 << 4) | (b12 >> 4))
        let channels = Int(((b12 >> 1) & 0x07) + 1)
        let bps = Int((((b12 & 0x01) << 4) | (b13 >> 4)) + 1)
        let totalSamples =
            (UInt64(b13 & 0x0F) << 32)
            | (UInt64(data[22]) << 24)
            | (UInt64(data[23]) << 16)
            | (UInt64(data[24]) << 8)
            | UInt64(data[25])
        return FLACStreamInfo(
            sampleRate: sampleRate, channels: channels, bitsPerSample: bps, totalSamples: totalSamples)
    }

    // MARK: - AC-3 / E-AC-3 Syncframe Parser

    public struct AC3Header: Sendable, Equatable {
        public let isEAC3: Bool
        public let sampleRate: Int
        public let bsid: Int
    }

    public static func parseAC3Header(_ data: Data) throws -> AC3Header {
        guard data.count >= 6, data[0] == 0x0B, data[1] == 0x77 else {
            throw FFmpegError.invalidArguments("Invalid AC-3 syncword")
        }
        let fscod = Int((data[4] >> 6) & 0x03)
        let bsid = Int((data[5] >> 3) & 0x1F)
        let srTable = [48_000, 44_100, 32_000, 48_000]
        return AC3Header(isEAC3: bsid > 10, sampleRate: srTable[fscod], bsid: bsid)
    }

    // MARK: - Exp-Golomb Bit Reader (H.264 / HEVC Parameter Sets)

    public struct BitReader: Sendable {
        private let bytes: [UInt8]
        private var bitOffset: Int = 0

        public init(data: Data) {
            self.bytes = [UInt8](data)
        }

        public mutating func readBit() -> UInt32 {
            guard bitOffset < bytes.count * 8 else { return 0 }
            let byte = bytes[bitOffset / 8]
            let shift = 7 - (bitOffset % 8)
            bitOffset += 1
            return UInt32((byte >> shift) & 1)
        }

        public mutating func readBits(_ count: Int) -> UInt32 {
            var val: UInt32 = 0
            for _ in 0..<count {
                val = (val << 1) | readBit()
            }
            return val
        }

        public mutating func readUE() -> UInt32 {
            var zeros = 0
            while readBit() == 0 && zeros < 32 {
                zeros += 1
            }
            if zeros == 0 { return 0 }
            return ((1 << zeros) - 1) + readBits(zeros)
        }

        public mutating func readSE() -> Int32 {
            let ue = readUE()
            if ue == 0 { return 0 }
            let mag = Int32((ue + 1) / 2)
            return (ue & 1) == 1 ? mag : -mag
        }
    }
}
