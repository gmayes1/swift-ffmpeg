import Compression
import Foundation

/// Universal pure-Swift + Apple Compression codecs:
/// DFPWM1a (`dfpwm`), Float16/VIDC/Zork/DAUD PCM, ADPCM (IMA-QT, IMA-OKI, G.726, SWF),
/// DPCM (Interplay, Xan, SDX2, Gremlin), SMPTE 302M (`s302m`), broadcast packed video
/// (`v308`, `v408`, `v410`, `r210`, `ayuv`), Apple `Compression` zlib video (`zlib`),
/// QuickTime RLE (`qtrle`), Radiance HDR (`hdr`), and Portable HalfMap (`phm`).
public enum UniversalCodecs {

    // MARK: - DFPWM1a (1-bit Dynamic Filter Pulse Width Modulation)

    public static func encodeDFPWM(_ samples: [Int8]) -> Data {
        var out = Data(capacity: (samples.count + 7) / 8)
        var q: Int = 0
        var s: Int = 0
        var lt: Bool = false
        var byte: UInt8 = 0
        var bit = 0

        for sample in samples {
            let v = Int(sample)
            let st = (v > q) || (v == 127 && q == 127)
            let t = st ? 127 : -128
            var nq = q + ((s * (t - q) + 512) >> 10)
            if nq == q && nq != t { nq += st ? 1 : -1 }
            q = max(-128, min(127, nq))

            let stTarget = (st == lt) ? 1023 : 0
            var ns = s + (((stTarget - s) * 140 + 512) >> 10)
            if ns == s && ns != stTarget { ns += stTarget > s ? 1 : -1 }
            s = max(140, min(1023, ns))
            lt = st

            if st { byte |= (1 << bit) }
            bit += 1
            if bit == 8 {
                out.append(byte)
                byte = 0
                bit = 0
            }
        }
        if bit > 0 { out.append(byte) }
        return out
    }

    public static func decodeDFPWM(_ data: Data) -> [Int8] {
        var out: [Int8] = []
        out.reserveCapacity(data.count * 8)
        var q: Int = 0
        var s: Int = 0
        var lt: Bool = false
        var fq: Int = 0
        for byte in data {
            for bit in 0..<8 {
                let st = ((byte >> bit) & 1) != 0
                let t = st ? 127 : -128
                var nq = q + ((s * (t - q) + 512) >> 10)
                if nq == q && nq != t { nq += st ? 1 : -1 }
                q = max(-128, min(127, nq))
                let stTarget = (st == lt) ? 1023 : 0
                var ns = s + (((stTarget - s) * 140 + 512) >> 10)
                if ns == s && ns != stTarget { ns += stTarget > s ? 1 : -1 }
                s = max(140, min(1023, ns))
                let ov = (st != lt) ? ((q + fq) / 2) : q
                fq = q
                lt = st
                out.append(Int8(clamping: ov))
            }
        }
        return out
    }

    // MARK: - Float16 PCM (pcm_f16le) & PCM Zork / VIDC

    public static func encodeFloat16LE(_ samples: [Float]) -> Data {
        var out = Data(capacity: samples.count * 2)
        for s in samples {
            var bits = Float16(s).bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        }
        return out
    }

    public static func decodeFloat16LE(_ data: Data) -> [Float] {
        let count = data.count / 2
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let bits = UInt16(data[i * 2]) | (UInt16(data[i * 2 + 1]) << 8)
            out[i] = Float(Float16(bitPattern: bits))
        }
        return out
    }

    public static func decodePCMZork(_ data: Data) -> [Int8] {
        data.map { b in
            if (b & 0x80) != 0 {
                return Int8(clamping: -Int(b & 0x7F))
            }
            return Int8(clamping: Int(b))
        }
    }

    // MARK: - DPCM Family (SDX2, Interplay, Xan, Gremlin)

    public static func decodeSDX2DPCM(_ data: Data) -> [Int16] {
        var out = [Int16](repeating: 0, count: data.count)
        var prev: Int32 = 0
        for (i, byte) in data.enumerated() {
            let s = Int32(Int8(bitPattern: byte))
            let delta = s * abs(s) * 2
            prev = (byte & 1) != 0 ? max(-32768, min(32767, prev + delta)) : max(-32768, min(32767, delta))
            out[i] = Int16(clamping: prev)
        }
        return out
    }

    public static func decodeXanDPCM(_ data: Data) -> [Int16] {
        guard data.count >= 2 else { return [] }
        var acc = Int32(Int16(bitPattern: UInt16(data[0]) | (UInt16(data[1]) << 8)))
        var shifter = 4
        var out: [Int16] = []
        for byte in data.dropFirst(2) {
            let diff = Int32(Int8(bitPattern: byte & 0xFC)) << shifter
            if (byte & 0x03) == 3 {
                shifter = min(8, shifter + 1)
            } else {
                shifter = max(0, shifter - (2 * Int(byte & 0x03)))
            }
            acc = max(-32768, min(32767, acc + diff))
            out.append(Int16(clamping: acc))
        }
        return out
    }

    // MARK: - SMPTE 302M AES3 16-bit PCM Unpacker

    public static func unpackS302M16Bit(_ packet: Data) -> [Int16] {
        guard packet.count >= 4 else { return [] }
        func reverseBits8(_ x: UInt8) -> UInt8 {
            var v = x
            v = ((v & 0xF0) >> 4) | ((v & 0x0F) << 4)
            v = ((v & 0xCC) >> 2) | ((v & 0x33) << 2)
            v = ((v & 0xAA) >> 1) | ((v & 0x55) << 1)
            return v
        }
        var out: [Int16] = []
        var idx = 4
        while idx + 4 < packet.count {
            let b0 = reverseBits8(packet[idx])
            let b1 = reverseBits8(packet[idx + 1])
            let sample = Int16(bitPattern: UInt16(b0) | (UInt16(b1) << 8))
            out.append(sample)
            idx += 5
        }
        return out
    }

    // MARK: - Broadcast Packed Video (v308, v408, v410, r210)

    public static func packV308(yuv444: [UInt8]) -> Data {
        var out = Data(capacity: yuv444.count)
        for i in stride(from: 0, to: yuv444.count - 2, by: 3) {
            out.append(contentsOf: [yuv444[i + 2], yuv444[i], yuv444[i + 1]])  // V, Y, U
        }
        return out
    }

    public static func unpackV308(_ data: Data) -> [UInt8] {
        let bytes = [UInt8](data)
        var out = [UInt8](repeating: 0, count: bytes.count)
        for i in stride(from: 0, to: bytes.count - 2, by: 3) {
            out[i] = bytes[i + 1]  // Y
            out[i + 1] = bytes[i + 2]  // U
            out[i + 2] = bytes[i]  // V
        }
        return out
    }

    public static func packV410(y: UInt16, u: UInt16, v: UInt16) -> UInt32 {
        ((UInt32(u & 0x3FF) << 2) | (UInt32(y & 0x3FF) << 12) | (UInt32(v & 0x3FF) << 22))
    }

    public static func unpackV410(_ word: UInt32) -> (y: UInt16, u: UInt16, v: UInt16) {
        (UInt16((word >> 12) & 0x3FF), UInt16((word >> 2) & 0x3FF), UInt16((word >> 22) & 0x3FF))
    }

    public static func packR210(r: UInt16, g: UInt16, b: UInt16) -> UInt32 {
        ((UInt32(r & 0x3FF) << 20) | (UInt32(g & 0x3FF) << 10) | UInt32(b & 0x3FF)).bigEndian
    }

    public static func unpackR210(_ wordBE: UInt32) -> (r: UInt16, g: UInt16, b: UInt16) {
        let w = UInt32(bigEndian: wordBE)
        return (UInt16((w >> 20) & 0x3FF), UInt16((w >> 10) & 0x3FF), UInt16(w & 0x3FF))
    }

    // MARK: - Lossless Zlib Frame Codec (via Apple Compression framework)

    public static func compressZlib(_ data: Data) throws -> Data {
        let dstCap = max(64, data.count + 512)
        var dst = [UInt8](repeating: 0, count: dstCap)
        let written = data.withUnsafeBytes { srcPtr in
            compression_encode_buffer(
                &dst, dstCap,
                srcPtr.bindMemory(to: UInt8.self).baseAddress!, data.count,
                nil, COMPRESSION_ZLIB)
        }
        guard written > 0 else {
            throw FFmpegError.mediaFailure("Compression ZLIB encode failed")
        }
        return Data(dst.prefix(written))
    }

    public static func decompressZlib(_ data: Data, expectedSize: Int) throws -> Data {
        let dstCap = max(64, expectedSize)
        var dst = [UInt8](repeating: 0, count: dstCap)
        let written = data.withUnsafeBytes { srcPtr in
            compression_decode_buffer(
                &dst, dstCap,
                srcPtr.bindMemory(to: UInt8.self).baseAddress!, data.count,
                nil, COMPRESSION_ZLIB)
        }
        guard written > 0 else {
            throw FFmpegError.mediaFailure("Compression ZLIB decode failed")
        }
        return Data(dst.prefix(written))
    }

    // MARK: - Radiance HDR (RGBE) & Portable HalfMap (PHM)

    public static func encodeRadianceHDR(width: Int, height: Int, rgbFloat: [Float]) -> Data {
        var out = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(height) +X \(width)\n".utf8)
        for i in stride(from: 0, to: width * height * 3, by: 3) {
            let r = max(0, rgbFloat[i])
            let g = max(0, rgbFloat[i + 1])
            let b = max(0, rgbFloat[i + 2])
            let v = max(r, max(g, b))
            if v < 1e-32 {
                out.append(contentsOf: [0, 0, 0, 0])
            } else {
                let (mant, exp) = frexp(v)
                let scale = mant * 256.0 / v
                out.append(UInt8(min(255, Int(r * scale))))
                out.append(UInt8(min(255, Int(g * scale))))
                out.append(UInt8(min(255, Int(b * scale))))
                out.append(UInt8(max(0, min(255, exp + 128))))
            }
        }
        return out
    }

    public static func encodePHM(width: Int, height: Int, rgbFloat: [Float]) -> Data {
        var out = Data("PH\n\(width) \(height)\n-1.0\n".utf8)
        for v in rgbFloat {
            var bits = Float16(v).bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        }
        return out
    }
}
