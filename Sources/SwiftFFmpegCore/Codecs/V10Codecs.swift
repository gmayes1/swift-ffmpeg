import Foundation

/// Pure-Swift v1.0 codecs:
/// Yamaha AICA 4-bit ADPCM (`adpcm_yamaha`), unsigned big-endian PCM (`pcm_u16be`, `pcm_u24be`, `pcm_u32be`),
/// and Blu-ray / DVD LPCM unpackers.
public enum V10Codecs {

    // MARK: - Yamaha AICA 4-bit ADPCM (adpcm_yamaha)

    private static let yamahaIndexScale: [Int32] = [
        230, 230, 230, 230, 307, 409, 512, 614,
        230, 230, 230, 230, 307, 409, 512, 614,
    ]
    private static let yamahaDiffLookup: [Int32] = [
        1, 3, 5, 7, 9, 11, 13, 15,
        -1, -3, -5, -7, -9, -11, -13, -15,
    ]

    public static func encodeYamahaADPCM(_ samples: [Int16]) -> Data {
        var out = Data()
        var predictor: Int32 = 0
        var step: Int32 = 127
        var lowNibble: UInt8?

        for s in samples {
            let diff = Int32(s) - predictor
            var nibble = min(7, abs(diff) * 4 / max(1, step))
            if diff < 0 { nibble |= 8 }
            predictor = max(-32768, min(32767, predictor + (step * yamahaDiffLookup[Int(nibble)]) / 8))
            step = max(127, min(24576, (step * yamahaIndexScale[Int(nibble)]) / 256))
            let uNib = UInt8(nibble & 0x0F)
            if let lo = lowNibble {
                out.append(lo | (uNib << 4))
                lowNibble = nil
            } else {
                lowNibble = uNib
            }
        }
        if let lo = lowNibble {
            out.append(lo)
        }
        return out
    }

    public static func decodeYamahaADPCM(_ data: Data) -> [Int16] {
        var out: [Int16] = []
        out.reserveCapacity(data.count * 2)
        var predictor: Int32 = 0
        var step: Int32 = 127
        for byte in data {
            for shift in [0, 4] {
                let nib = Int((byte >> shift) & 0x0F)
                predictor = max(-32768, min(32767, predictor + (step * yamahaDiffLookup[nib]) / 8))
                step = max(127, min(24576, (step * yamahaIndexScale[nib]) / 256))
                out.append(Int16(clamping: predictor))
            }
        }
        return out
    }

    // MARK: - Unsigned Big-Endian PCM (pcm_u16be, pcm_u24be, pcm_u32be)

    public static func encodeU16BE(_ samples: [Int16]) -> Data {
        var out = Data(capacity: samples.count * 2)
        for s in samples {
            let u = UInt16(Int32(s) + 32768)
            out.append(UInt8((u >> 8) & 0xFF))
            out.append(UInt8(u & 0xFF))
        }
        return out
    }

    public static func decodeU16BE(_ data: Data) -> [Int16] {
        let count = data.count / 2
        var out = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let u = (UInt16(data[i * 2]) << 8) | UInt16(data[i * 2 + 1])
            out[i] = Int16(clamping: Int32(u) - 32768)
        }
        return out
    }

    public static func encodeU24BE(_ samples: [Int32]) -> Data {
        var out = Data(capacity: samples.count * 3)
        for s in samples {
            let u = UInt32(clamping: Int64(s) + 0x800000) & 0x00FF_FFFF
            out.append(UInt8((u >> 16) & 0xFF))
            out.append(UInt8((u >> 8) & 0xFF))
            out.append(UInt8(u & 0xFF))
        }
        return out
    }

    public static func decodeU24BE(_ data: Data) -> [Int32] {
        let count = data.count / 3
        var out = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            let u =
                (UInt32(data[i * 3]) << 16)
                | (UInt32(data[i * 3 + 1]) << 8)
                | UInt32(data[i * 3 + 2])
            out[i] = Int32(u) - 0x800000
        }
        return out
    }

    public static func encodeU32BE(_ samples: [Int32]) -> Data {
        var out = Data(capacity: samples.count * 4)
        for s in samples {
            var u = (UInt32(bitPattern: s) ^ 0x8000_0000).bigEndian
            withUnsafeBytes(of: &u) { out.append(contentsOf: $0) }
        }
        return out
    }

    public static func decodeU32BE(_ data: Data) -> [Int32] {
        let count = data.count / 4
        var out = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            let u =
                (UInt32(data[i * 4]) << 24)
                | (UInt32(data[i * 4 + 1]) << 16)
                | (UInt32(data[i * 4 + 2]) << 8)
                | UInt32(data[i * 4 + 3])
            out[i] = Int32(bitPattern: u ^ 0x8000_0000)
        }
        return out
    }
}
