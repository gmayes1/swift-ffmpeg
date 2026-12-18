import Foundation

/// Pure-Swift v0.9 codecs:
/// Unsigned 24-bit & 32-bit PCM (`pcm_u24le`, `pcm_u32le`), planar S16LE (`pcm_s16le_planar`),
/// and Sierra Online DPCM (`sol_dpcm`).
public enum V09Codecs {

    // MARK: - Unsigned 24-bit & 32-bit PCM

    public static func encodeU24LE(_ samples: [Int32]) -> Data {
        var out = Data(capacity: samples.count * 3)
        for s in samples {
            let u = UInt32(clamping: Int64(s) + 0x800000) & 0x00FF_FFFF
            out.append(UInt8(u & 0xFF))
            out.append(UInt8((u >> 8) & 0xFF))
            out.append(UInt8((u >> 16) & 0xFF))
        }
        return out
    }

    public static func decodeU24LE(_ data: Data) -> [Int32] {
        let count = data.count / 3
        var out = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            let u =
                UInt32(data[i * 3])
                | (UInt32(data[i * 3 + 1]) << 8)
                | (UInt32(data[i * 3 + 2]) << 16)
            out[i] = Int32(u) - 0x800000
        }
        return out
    }

    public static func encodeU32LE(_ samples: [Int32]) -> Data {
        var out = Data(capacity: samples.count * 4)
        for s in samples {
            var u = UInt32(bitPattern: s) ^ 0x8000_0000
            u = u.littleEndian
            withUnsafeBytes(of: &u) { out.append(contentsOf: $0) }
        }
        return out
    }

    public static func decodeU32LE(_ data: Data) -> [Int32] {
        let count = data.count / 4
        var out = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            let u =
                UInt32(data[i * 4])
                | (UInt32(data[i * 4 + 1]) << 8)
                | (UInt32(data[i * 4 + 2]) << 16)
                | (UInt32(data[i * 4 + 3]) << 24)
            out[i] = Int32(bitPattern: u ^ 0x8000_0000)
        }
        return out
    }

    // MARK: - Planar S16LE Interleave / Deinterleave

    public static func deinterleaveS16(_ interleaved: [Int16], channels: Int) -> [[Int16]] {
        guard channels > 0 else { return [] }
        let frames = interleaved.count / channels
        var planes = Array(repeating: [Int16](repeating: 0, count: frames), count: channels)
        for f in 0..<frames {
            for c in 0..<channels {
                planes[c][f] = interleaved[f * channels + c]
            }
        }
        return planes
    }

    // MARK: - Sierra Online 8-bit DPCM (sol_dpcm)

    private static let solTable: [Int] = [0, 1, 2, 3, 6, 10, 15, 21]

    public static func decodeSolDPCM(_ data: Data) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(data.count * 2)
        var cur = 128
        for byte in data {
            for shift in [4, 0] {
                let nib = Int((byte >> shift) & 0x0F)
                let delta = solTable[nib & 0x07]
                cur = (nib & 0x08) != 0 ? max(0, cur - delta) : min(255, cur + delta)
                out.append(UInt8(cur))
            }
        }
        return out
    }
}
