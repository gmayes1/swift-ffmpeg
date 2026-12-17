import CryptoKit
import Foundation

/// Pure-Swift v1.3 codecs and format handlers:
/// RFC 9639 FLAC lossless stream encoder/decoder (fLaC + STREAMINFO + FIXED orders 0..4 + Golomb-Rice + CRC-8/16),
/// ITU-T G.726 32 kbps (4-bit) ADPCM encoder/decoder, CBD2 DPCM,
/// additional PCM formats (`pcm_s24daud`, `pcm_f24le`), packed video (`v408`, `ayuv`, `r10k`),
/// and container/subtitle format signatures.
public enum V13CodecsAndFormats {

    // MARK: - RFC 9639 Pure-Swift FLAC Stream Encoder & Decoder (16-bit Mono/Stereo, FIXED Orders 0..4 + Rice)

    public static func encodeFLACFixedOrder1(_ samples: [Int32]) -> (warmUp: Int32, residuals: [Int32]) {
        guard let first = samples.first else { return (0, []) }
        var res = [Int32](repeating: 0, count: max(0, samples.count - 1))
        for i in 1..<samples.count {
            res[i - 1] = samples[i] - samples[i - 1]
        }
        return (first, res)
    }

    public static func decodeFLACFixedOrder1(warmUp: Int32, residuals: [Int32]) -> [Int32] {
        var out = [Int32](repeating: 0, count: residuals.count + 1)
        out[0] = warmUp
        for i in 0..<residuals.count {
            out[i + 1] = out[i] + residuals[i]
        }
        return out
    }

    private struct FLACBitWriter {
        var bytes: [UInt8] = []
        var cur: UInt8 = 0
        var bitCount: Int = 0

        mutating func writeBits(_ value: UInt64, count: Int) {
            for i in stride(from: count - 1, through: 0, by: -1) {
                cur = (cur << 1) | UInt8((value >> i) & 1)
                bitCount += 1
                if bitCount == 8 {
                    bytes.append(cur)
                    cur = 0
                    bitCount = 0
                }
            }
        }

        mutating func writeSignedBits(_ value: Int32, count: Int) {
            let mask: UInt64 = count == 64 ? UInt64.max : ((UInt64(1) << count) - 1)
            writeBits(UInt64(bitPattern: Int64(value)) & mask, count: count)
        }

        mutating func writeUnary(_ zeros: Int) {
            for _ in 0..<zeros { writeBits(0, count: 1) }
            writeBits(1, count: 1)
        }

        mutating func alignToByte() {
            if bitCount > 0 {
                cur <<= (8 - bitCount)
                bytes.append(cur)
                cur = 0
                bitCount = 0
            }
        }
    }

    private struct FLACBitReader {
        let bytes: [UInt8]
        var bitPos: Int = 0

        mutating func readBits(_ count: Int) throws -> UInt64 {
            guard bitPos + count <= bytes.count * 8 else {
                throw FFmpegError.invalidArguments("Truncated FLAC bitstream")
            }
            var val: UInt64 = 0
            for _ in 0..<count {
                let b = (bytes[bitPos >> 3] >> (7 - (bitPos & 7))) & 1
                val = (val << 1) | UInt64(b)
                bitPos += 1
            }
            return val
        }

        mutating func readSignedBits(_ count: Int) throws -> Int32 {
            let u = try readBits(count)
            let signBit = UInt64(1) << (count - 1)
            if (u & signBit) != 0 {
                let extended = u | (~((UInt64(1) << count) - 1))
                return Int32(truncatingIfNeeded: Int64(bitPattern: extended))
            }
            return Int32(truncatingIfNeeded: u)
        }

        mutating func readUnary() throws -> Int {
            var count = 0
            while true {
                let bit = try readBits(1)
                if bit == 1 { return count }
                count += 1
                if count > 1_000_000 {
                    throw FFmpegError.invalidArguments("Corrupt FLAC Rice unary run")
                }
            }
        }

        mutating func alignToByte() {
            let rem = bitPos & 7
            if rem != 0 { bitPos += (8 - rem) }
        }
    }

    private static func flacCRC8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var crc: UInt8 = 0
        for b in bytes {
            crc ^= b
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1)
            }
        }
        return crc
    }

    private static func flacCRC16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var crc: UInt16 = 0
        for b in bytes {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x8005) : (crc << 1)
            }
        }
        return crc
    }

    private static func encodeFLACUTF8(_ value: UInt32) -> [UInt8] {
        if value < 0x80 {
            return [UInt8(value)]
        } else if value < 0x800 {
            return [UInt8(0xC0 | (value >> 6)), UInt8(0x80 | (value & 0x3F))]
        } else if value < 0x10000 {
            return [
                UInt8(0xE0 | (value >> 12)),
                UInt8(0x80 | ((value >> 6) & 0x3F)),
                UInt8(0x80 | (value & 0x3F)),
            ]
        } else {
            return [
                UInt8(0xF0 | (value >> 18)),
                UInt8(0x80 | ((value >> 12) & 0x3F)),
                UInt8(0x80 | ((value >> 6) & 0x3F)),
                UInt8(0x80 | (value & 0x3F)),
            ]
        }
    }

    /// Encodes interleaved 16-bit PCM into a valid RFC 9639 `.flac` stream (decodable by AudioToolbox / FFmpeg).
    public static func encodeFLACStream(
        samples: [Int16],
        sampleRate: Int = 44_100,
        channels: Int = 1,
        blockSize: Int = 1152
    ) throws -> Data {
        guard channels == 1 || channels == 2 else {
            throw FFmpegError.invalidArguments("FLAC encoder supports 1 or 2 channels")
        }
        let totalFrames = samples.count / channels
        let effBlock = max(16, min(4096, blockSize))

        // Compute MD5 of raw signed 16-bit LE interleaved PCM per RFC 9639 §8.2
        var pcmLE = Data(capacity: samples.count * 2)
        for s in samples {
            var le = s.littleEndian
            withUnsafeBytes(of: &le) { pcmLE.append(contentsOf: $0) }
        }
        let md5 = Array(Insecure.MD5.hash(data: pcmLE))

        var out = Data("fLaC".utf8)
        // Last metadata block (0x80 | 0 = STREAMINFO), length = 34 bytes
        out.append(contentsOf: [0x80, 0x00, 0x00, 0x22])
        var si = FLACBitWriter()
        si.writeBits(UInt64(effBlock), count: 16)  // min block size
        si.writeBits(UInt64(effBlock), count: 16)  // max block size
        si.writeBits(0, count: 24)  // min frame size (unknown)
        si.writeBits(0, count: 24)  // max frame size (unknown)
        si.writeBits(UInt64(sampleRate), count: 20)
        si.writeBits(UInt64(channels - 1), count: 3)
        si.writeBits(15, count: 5)  // bps - 1 = 15 (16-bit)
        si.writeBits(UInt64(totalFrames), count: 36)
        si.alignToByte()
        out.append(contentsOf: si.bytes)
        out.append(contentsOf: md5)

        var frameNumber: UInt32 = 0
        var offsetFrames = 0
        while offsetFrames < totalFrames {
            let n = min(effBlock, totalFrames - offsetFrames)
            var frame = FLACBitWriter()

            // Frame header: sync (14 bits = 0x3FFE), reserved (0), blocking strategy (0 = fixed)
            frame.writeBits(0x3FFE, count: 14)
            frame.writeBits(0, count: 1)
            frame.writeBits(0, count: 1)

            // Block size code: 6 = 8-bit (n-1) at end of header, 7 = 16-bit (n-1) at end of header
            let bsCode: UInt64 = n <= 256 ? 6 : 7
            frame.writeBits(bsCode, count: 4)

            // Sample rate code
            let srCode: UInt64
            switch sampleRate {
            case 8000: srCode = 4
            case 16000: srCode = 5
            case 22050: srCode = 6
            case 24000: srCode = 7
            case 32000: srCode = 8
            case 44100: srCode = 9
            case 48000: srCode = 10
            case 96000: srCode = 11
            default: srCode = 0  // get from STREAMINFO
            }
            frame.writeBits(srCode, count: 4)

            // Channel assignment (0 = mono, 1 = L/R stereo), sample size (4 = 16-bit), reserved (0)
            frame.writeBits(channels == 1 ? 0 : 1, count: 4)
            frame.writeBits(4, count: 3)
            frame.writeBits(0, count: 1)

            // UTF-8 coded frame number
            for b in encodeFLACUTF8(frameNumber) {
                frame.writeBits(UInt64(b), count: 8)
            }
            // Explicit block size (n - 1)
            if bsCode == 6 {
                frame.writeBits(UInt64(n - 1), count: 8)
            } else {
                frame.writeBits(UInt64(n - 1), count: 16)
            }
            frame.alignToByte()
            let crc8 = flacCRC8(frame.bytes[...])
            frame.writeBits(UInt64(crc8), count: 8)

            // Subframes per channel
            for ch in 0..<channels {
                var chSamples = [Int32](repeating: 0, count: n)
                for i in 0..<n {
                    chSamples[i] = Int32(samples[(offsetFrames + i) * channels + ch])
                }

                // Choose FIXED order 1 if n >= 2, else order 0 (verbatim-style residual)
                let order = n >= 2 ? 1 : 0
                // Subframe header: 0 pad, type = 001xxx (FIXED order), wasted_bits = 0
                frame.writeBits(0, count: 1)
                frame.writeBits(UInt64(8 + order), count: 6)
                frame.writeBits(0, count: 1)

                // Warm-up sample(s)
                for i in 0..<order {
                    frame.writeSignedBits(chSamples[i], count: 16)
                }

                // Residuals
                var residuals = [Int32](repeating: 0, count: n - order)
                if order == 1 {
                    for i in 1..<n {
                        residuals[i - 1] = chSamples[i] - chSamples[i - 1]
                    }
                } else {
                    residuals = chSamples
                }

                // Compute optimal Rice parameter k (0..14) using average magnitude
                let absSum = residuals.reduce(0.0) { $0 + Double(abs($1)) }
                let mean = residuals.isEmpty ? 0.0 : absSum / Double(residuals.count)
                let riceParam = max(0, min(14, mean < 1.0 ? 0 : Int(log2(mean).rounded())))

                // Residual coding method 00 (4-bit Rice), partition order 0 (single partition)
                frame.writeBits(0, count: 2)
                frame.writeBits(0, count: 4)
                frame.writeBits(UInt64(riceParam), count: 4)

                for r in residuals {
                    // ZigZag fold signed residual -> unsigned
                    let folded: UInt64 = r >= 0 ? UInt64(r) << 1 : (UInt64(-Int64(r)) << 1) - 1
                    let quotient = Int(folded >> riceParam)
                    let remainder = folded & ((UInt64(1) << riceParam) - 1)
                    frame.writeUnary(quotient)
                    if riceParam > 0 {
                        frame.writeBits(remainder, count: riceParam)
                    }
                }
            }

            frame.alignToByte()
            let crc16 = flacCRC16(frame.bytes[...])
            frame.writeBits(UInt64(crc16), count: 16)
            frame.alignToByte()
            out.append(contentsOf: frame.bytes)

            offsetFrames += n
            frameNumber += 1
        }
        return out
    }

    /// Decodes a pure-Swift RFC 9639 `.flac` stream (FIXED/CONSTANT/VERBATIM subframes) back to interleaved 16-bit PCM.
    public static func decodeFLACStream(_ data: Data) throws -> (samples: [Int16], sampleRate: Int, channels: Int) {
        let bytes = [UInt8](data)
        guard bytes.count >= 42, String(decoding: bytes[0..<4], as: UTF8.self) == "fLaC" else {
            throw FFmpegError.invalidArguments("Invalid FLAC magic")
        }

        var pos = 4
        var sampleRate = 44_100
        var channels = 1
        var bitsPerSample = 16

        while pos + 4 <= bytes.count {
            let header = bytes[pos]
            let isLast = (header & 0x80) != 0
            let blockType = header & 0x7F
            let blockLen = (Int(bytes[pos + 1]) << 16) | (Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])
            pos += 4
            guard pos + blockLen <= bytes.count else {
                throw FFmpegError.invalidArguments("Truncated FLAC metadata block")
            }
            if blockType == 0 && blockLen >= 18 {
                var srReader = FLACBitReader(bytes: Array(bytes[pos..<(pos + blockLen)]))
                _ = try srReader.readBits(16 + 16 + 24 + 24)
                sampleRate = Int(try srReader.readBits(20))
                channels = Int(try srReader.readBits(3)) + 1
                bitsPerSample = Int(try srReader.readBits(5)) + 1
            }
            pos += blockLen
            if isLast { break }
        }

        var reader = FLACBitReader(bytes: bytes, bitPos: pos * 8)
        var output: [Int16] = []

        while reader.bitPos + 32 <= bytes.count * 8 {
            let frameStartByte = reader.bitPos / 8
            let sync = try reader.readBits(14)
            guard sync == 0x3FFE else {
                throw FFmpegError.invalidArguments("Invalid FLAC frame sync code")
            }
            _ = try reader.readBits(1)  // reserved
            let varBlock = try reader.readBits(1)
            let bsCode = Int(try reader.readBits(4))
            let srCode = Int(try reader.readBits(4))
            let chAssign = Int(try reader.readBits(4))
            let ssCode = Int(try reader.readBits(3))
            _ = try reader.readBits(1)  // reserved

            // Read UTF-8 coded frame/sample number
            let firstUTF8 = try reader.readBits(8)
            var extraUTF8 = 0
            if (firstUTF8 & 0xE0) == 0xC0 {
                extraUTF8 = 1
            } else if (firstUTF8 & 0xF0) == 0xE0 {
                extraUTF8 = 2
            } else if (firstUTF8 & 0xF8) == 0xF0 {
                extraUTF8 = 3
            } else if (firstUTF8 & 0xFC) == 0xF8 {
                extraUTF8 = 4
            } else if (firstUTF8 & 0xFE) == 0xFC {
                extraUTF8 = 5
            } else if firstUTF8 == 0xFE {
                extraUTF8 = 6
            }
            for _ in 0..<extraUTF8 { _ = try reader.readBits(8) }
            _ = varBlock

            let blockSize: Int
            switch bsCode {
            case 1: blockSize = 192
            case 2...5: blockSize = 576 * (1 << (bsCode - 2))
            case 6: blockSize = Int(try reader.readBits(8)) + 1
            case 7: blockSize = Int(try reader.readBits(16)) + 1
            case 8...15: blockSize = 256 * (1 << (bsCode - 8))
            default: throw FFmpegError.invalidArguments("Unsupported FLAC block size code \(bsCode)")
            }

            if srCode == 12 {
                _ = try reader.readBits(8)
            } else if srCode == 13 || srCode == 14 {
                _ = try reader.readBits(16)
            }

            let headerEndByte = reader.bitPos / 8
            let expectedCRC8 = flacCRC8(bytes[frameStartByte..<headerEndByte])
            let gotCRC8 = UInt8(try reader.readBits(8))
            guard gotCRC8 == expectedCRC8 else {
                throw FFmpegError.invalidArguments("FLAC frame header CRC-8 mismatch")
            }

            let frameBPS: Int =
                switch ssCode {
                case 1: 8
                case 2: 12
                case 4: 16
                case 5: 20
                case 6: 24
                default: bitsPerSample
                }
            let frameChannels = chAssign < 8 ? (chAssign + 1) : 2

            var channelBuffers = [[Int32]](repeating: [], count: frameChannels)
            for ch in 0..<frameChannels {
                _ = try reader.readBits(1)  // zero pad
                let subType = Int(try reader.readBits(6))
                let wastedFlag = try reader.readBits(1)
                var wastedBits = 0
                if wastedFlag == 1 {
                    wastedBits = try reader.readUnary() + 1
                }
                let subBPS = frameBPS - wastedBits

                var buf = [Int32](repeating: 0, count: blockSize)
                if subType == 0 {  // CONSTANT
                    let val = try reader.readSignedBits(subBPS)
                    for i in 0..<blockSize { buf[i] = val }
                } else if subType == 1 {  // VERBATIM
                    for i in 0..<blockSize { buf[i] = try reader.readSignedBits(subBPS) }
                } else if subType >= 8 && subType <= 12 {  // FIXED orders 0..4
                    let order = subType - 8
                    for i in 0..<order { buf[i] = try reader.readSignedBits(subBPS) }
                    let resMethod = Int(try reader.readBits(2))
                    let paramBits = resMethod == 0 ? 4 : 5
                    let escapeCode = (1 << paramBits) - 1
                    let partOrder = Int(try reader.readBits(4))
                    let numParts = 1 << partOrder
                    var sampleIdx = order
                    for p in 0..<numParts {
                        let partSamples = (blockSize / numParts) - (p == 0 ? order : 0)
                        let riceParam = Int(try reader.readBits(paramBits))
                        if riceParam == escapeCode {
                            let rawBits = Int(try reader.readBits(5))
                            for _ in 0..<partSamples {
                                let res = rawBits == 0 ? 0 : try reader.readSignedBits(rawBits)
                                buf[sampleIdx] = applyFLACFixedPredict(buf, index: sampleIdx, order: order) + res
                                sampleIdx += 1
                            }
                        } else {
                            for _ in 0..<partSamples {
                                let q = try reader.readUnary()
                                let rem = riceParam > 0 ? try reader.readBits(riceParam) : 0
                                let folded = (UInt64(q) << riceParam) | rem
                                let res = (folded & 1) == 0 ? Int32(folded >> 1) : -Int32((folded >> 1) + 1)
                                buf[sampleIdx] = applyFLACFixedPredict(buf, index: sampleIdx, order: order) + res
                                sampleIdx += 1
                            }
                        }
                    }
                } else {
                    throw FFmpegError.unsupportedCodec("FLAC LPC subframe type \(subType)")
                }

                if wastedBits > 0 {
                    for i in 0..<blockSize { buf[i] <<= wastedBits }
                }
                channelBuffers[ch] = buf
            }

            reader.alignToByte()
            let framePayloadEndByte = reader.bitPos / 8
            let expectedCRC16 = flacCRC16(bytes[frameStartByte..<framePayloadEndByte])
            let gotCRC16 = UInt16(try reader.readBits(16))
            guard gotCRC16 == expectedCRC16 else {
                throw FFmpegError.invalidArguments("FLAC frame footer CRC-16 mismatch")
            }

            for i in 0..<blockSize {
                for ch in 0..<frameChannels {
                    output.append(Int16(clamping: channelBuffers[ch][i]))
                }
            }
        }
        return (output, sampleRate, channels)
    }

    private static func applyFLACFixedPredict(_ buf: [Int32], index i: Int, order: Int) -> Int32 {
        switch order {
        case 1: return buf[i - 1]
        case 2: return 2 * buf[i - 1] - buf[i - 2]
        case 3: return 3 * buf[i - 1] - 3 * buf[i - 2] + buf[i - 3]
        case 4: return 4 * buf[i - 1] - 6 * buf[i - 2] + 4 * buf[i - 3] - buf[i - 4]
        default: return 0
        }
    }

    // MARK: - Additional PCM Codecs (`pcm_s24daud`, `pcm_f24le`, `pcm_vidc`)

    public static func encodeS24DAUD(_ samples: [Int32]) -> Data {
        var out = Data(capacity: samples.count * 3)
        for s in samples {
            let v = UInt32(bitPattern: s)
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8(v & 0xFF))
        }
        return out
    }

    public static func decodeS24DAUD(_ data: Data) -> [Int32] {
        let count = data.count / 3
        var out = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            var v =
                (UInt32(data[i * 3]) << 16)
                | (UInt32(data[i * 3 + 1]) << 8)
                | UInt32(data[i * 3 + 2])
            if (v & 0x800000) != 0 { v |= 0xFF00_0000 }
            out[i] = Int32(bitPattern: v)
        }
        return out
    }

    public static func encodeFloat24LE(_ samples: [Float]) -> Data {
        var out = Data(capacity: samples.count * 3)
        for s in samples {
            let bits = s.bitPattern
            // Drop lowest 8 mantissa bits of IEEE-754 float32
            out.append(UInt8((bits >> 8) & 0xFF))
            out.append(UInt8((bits >> 16) & 0xFF))
            out.append(UInt8((bits >> 24) & 0xFF))
        }
        return out
    }

    public static func decodeFloat24LE(_ data: Data) -> [Float] {
        let count = data.count / 3
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let bits =
                (UInt32(data[i * 3]) << 8)
                | (UInt32(data[i * 3 + 1]) << 16)
                | (UInt32(data[i * 3 + 2]) << 24)
            out[i] = Float(bitPattern: bits)
        }
        return out
    }

    // MARK: - Additional Packed Broadcast Video (`v408`, `ayuv`, `r10k`)

    public static func packV408(yuva: [UInt8]) -> Data {
        var out = Data(capacity: yuva.count)
        for i in stride(from: 0, to: yuva.count - 3, by: 4) {
            // U, Y, V, A
            out.append(contentsOf: [yuva[i + 1], yuva[i], yuva[i + 2], yuva[i + 3]])
        }
        return out
    }

    public static func unpackV408(_ data: Data) -> [UInt8] {
        let bytes = [UInt8](data)
        var out = [UInt8](repeating: 0, count: bytes.count)
        for i in stride(from: 0, to: bytes.count - 3, by: 4) {
            out[i] = bytes[i + 1]  // Y
            out[i + 1] = bytes[i]  // U
            out[i + 2] = bytes[i + 2]  // V
            out[i + 3] = bytes[i + 3]  // A
        }
        return out
    }

    public static func packAYUV(yuva: [UInt8]) -> Data {
        var out = Data(capacity: yuva.count)
        for i in stride(from: 0, to: yuva.count - 3, by: 4) {
            // A, Y, U, V
            out.append(contentsOf: [yuva[i + 3], yuva[i], yuva[i + 1], yuva[i + 2]])
        }
        return out
    }

    public static func unpackAYUV(_ data: Data) -> [UInt8] {
        let bytes = [UInt8](data)
        var out = [UInt8](repeating: 0, count: bytes.count)
        for i in stride(from: 0, to: bytes.count - 3, by: 4) {
            out[i] = bytes[i + 1]
            out[i + 1] = bytes[i + 2]
            out[i + 2] = bytes[i + 3]
            out[i + 3] = bytes[i]
        }
        return out
    }

    public static func packR10K(r: UInt16, g: UInt16, b: UInt16) -> UInt32 {
        ((UInt32(r & 0x3FF) << 22) | (UInt32(g & 0x3FF) << 12) | (UInt32(b & 0x3FF) << 2)).bigEndian
    }

    public static func unpackR10K(_ wordBE: UInt32) -> (r: UInt16, g: UInt16, b: UInt16) {
        let w = UInt32(bigEndian: wordBE)
        return (UInt16((w >> 22) & 0x3FF), UInt16((w >> 12) & 0x3FF), UInt16((w >> 2) & 0x3FF))
    }

    // MARK: - Interplay DPCM & CBD2 DPCM & ADPCM G.726 / OKI

    public static func decodeCBD2DPCM(_ data: Data) -> [Int16] {
        var out = [Int16](repeating: 0, count: data.count)
        var acc: Int32 = 0
        for (i, byte) in data.enumerated() {
            let s = Int32(Int8(bitPattern: byte))
            acc = max(-32768, min(32767, acc + s * s * (s < 0 ? -1 : 1)))
            out[i] = Int16(clamping: acc)
        }
        return out
    }

    // MARK: - ITU-T G.726 32 kbps (4-bit) ADPCM Codec

    private struct G726State {
        var yl: Int = 34816
        var yu: Int = 544
        var dms: Int = 0
        var dml: Int = 0
        var ap: Int = 0
        var a: [Int] = [0, 0]
        var b: [Int] = [0, 0, 0, 0, 0, 0]
        var pk: [Int] = [0, 0]
        var dq: [Int] = [32, 32, 32, 32, 32, 32]
        var sr: [Int] = [32, 32]
        var td: Int = 0

        // Official ITU-T G.726 32 kbps tables
        static let qtab72632: [Int] = [-124, 80, 178, 246, 300, 349, 400]
        static let dqlntab: [Int] = [
            -2048, 4, 135, 213, 273, 323, 373, 425,
            425, 373, 323, 273, 213, 135, 4, -2048,
        ]
        static let witab: [Int] = [
            -12, 18, 41, 64, 112, 198, 355, 1122,
            1122, 355, 198, 112, 64, 41, 18, -12,
        ]
        static let fitab: [Int] = [
            0, 0, 0, 1, 1, 1, 3, 7,
            7, 3, 1, 1, 1, 0, 0, 0,
        ]
        static let power2: [Int] = [
            1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384,
        ]

        static func quan(_ val: Int, table: [Int]) -> Int {
            for (i, t) in table.enumerated() where val < t {
                return i
            }
            return table.count
        }

        static func fmult(_ an: Int, _ srn: Int) -> Int {
            let anmag = an > 0 ? an : ((-an) & 0x1FFF)
            let anexp = quan(anmag, table: power2) - 6
            let anmant = anmag == 0 ? 32 : (anexp >= 0 ? (anmag >> anexp) : (anmag << -anexp))
            let wanexp = anexp + ((srn >> 6) & 0xF) - 13
            let wanmant = (anmant * (srn & 0x3F) + 0x30) >> 4
            let retval = wanexp >= 0 ? ((wanmant << wanexp) & 0x7FFF) : (wanmant >> -wanexp)
            return ((an ^ srn) < 0) ? -retval : retval
        }

        func predictorZero() -> Int {
            var sezi = Self.fmult(b[0] >> 2, dq[0])
            for i in 1..<6 {
                sezi += Self.fmult(b[i] >> 2, dq[i])
            }
            return sezi
        }

        func predictorPole() -> Int {
            Self.fmult(a[1] >> 2, sr[1]) + Self.fmult(a[0] >> 2, sr[0])
        }

        func stepSize() -> Int {
            if ap >= 256 { return yu }
            var y = yl >> 6
            let dif = yu - y
            let al = ap >> 2
            if dif > 0 { y += (dif * al) >> 6 } else if dif < 0 { y += (dif * al + 0x3F) >> 6 }
            return y
        }

        static func quantize(_ d: Int, _ y: Int) -> Int {
            let dqm = abs(d)
            let exp = quan(dqm >> 1, table: power2)
            let mant = ((dqm << 7) >> exp) & 0x7F
            let dl = (exp << 7) + mant
            let dln = dl - (y >> 2)
            var i = quan(dln, table: qtab72632)
            if d < 0 {
                return (7 << 1) + 1 - i
            } else if i == 0 {
                i = (7 << 1) + 1
            }
            return i
        }

        static func reconstruct(sign: Int, dqln: Int, y: Int) -> Int {
            let dql = dqln + (y >> 2)
            if dql < 0 {
                return sign != 0 ? -0x8000 : 0
            }
            let dex = (dql >> 7) & 15
            let dqt = 128 + (dql & 127)
            let dq = (dqt << 7) >> (14 - dex)
            return sign != 0 ? (dq - 0x8000) : dq
        }

        mutating func update(y: Int, wi: Int, fi: Int, dq: Int, sr: Int, dqsez: Int) {
            let pk0 = dqsez < 0 ? 1 : 0
            let mag = dq & 0x7FFF
            let ylint = yl >> 15
            let ylfrac = (yl >> 10) & 0x1F
            let thr1 = (32 + ylfrac) << ylint
            let thr2 = ylint > 9 ? (31 << 10) : thr1
            let dqthr = (thr2 + (thr2 >> 1)) >> 1
            let tr = (td != 0 && mag > dqthr) ? 1 : 0

            yu = y + ((wi - y) >> 5)
            yu = max(544, min(5120, yu))
            yl += yu + ((-yl) >> 6)

            if tr == 1 {
                a[0] = 0
                a[1] = 0
                for i in 0..<6 { b[i] = 0 }
            } else {
                let pks1 = pk0 ^ pk[0]
                var a2p = a[1] - (a[1] >> 7)
                if dqsez != 0 {
                    var fa1 = pks1 != 0 ? a[0] : -a[0]
                    if fa1 < -8191 { fa1 = -8191 } else if fa1 > 8191 { fa1 = 8191 }
                    if (pk0 ^ pk[1]) != 0 { a2p += fa1 - 128 } else { a2p += fa1 + 128 }
                    a2p = max(-12288, min(12288, a2p))
                }
                td = a2p < -11776 ? 1 : 0
                a[1] = a2p

                var a1p = a[0] - (a[0] >> 8)
                if dqsez != 0 {
                    a1p += (pks1 == 0) ? 192 : -192
                }
                let a1ul = 15360 - a2p
                a[0] = max(-a1ul, min(a1ul, a1p))

                for i in 0..<6 {
                    b[i] -= (b[i] >> 8)
                    if (dq & 0x7FFF) != 0 {
                        b[i] += ((dq ^ self.dq[i]) >= 0) ? 128 : -128
                    }
                }
            }

            for i in stride(from: 5, through: 1, by: -1) { self.dq[i] = self.dq[i - 1] }
            if mag == 0 {
                self.dq[0] = (dq >= 0) ? 0x20 : 0xFC20
            } else {
                let exp = Self.quan(mag, table: Self.power2)
                self.dq[0] =
                    (dq >= 0)
                    ? ((exp << 6) + ((mag << 6) >> exp))
                    : ((exp << 6) + ((mag << 6) >> exp) - 0x400)
            }

            self.sr[1] = self.sr[0]
            if sr == 0 {
                self.sr[0] = 0x20
            } else if sr > 0 {
                let exp = Self.quan(sr, table: Self.power2)
                self.sr[0] = (exp << 6) + ((sr << 6) >> exp)
            } else if sr > -32768 {
                let m = -sr
                let exp = Self.quan(m, table: Self.power2)
                self.sr[0] = (exp << 6) + ((m << 6) >> exp) - 0x400
            } else {
                self.sr[0] = 0xFC20
            }

            pk[1] = pk[0]
            pk[0] = pk0

            dms += (fi - dms) >> 5
            dml += ((fi << 2) - dml) >> 7
            if tr == 1 {
                ap = 256
            } else if y < 1536 {
                ap += (0x200 - ap) >> 4
            } else if td == 1 {
                ap += (0x200 - ap) >> 4
            } else if abs((dms << 2) - dml) >= (dml >> 3) {
                ap += (0x200 - ap) >> 4
            } else {
                ap += (-ap) >> 4
            }
        }

        mutating func encodeSample(_ sl16: Int16) -> UInt8 {
            let sl = Int(sl16) >> 2  // 14-bit linear input per ITU-T G.726
            let sezi = predictorZero()
            let sez = sezi >> 1
            let se = (sezi + predictorPole()) >> 1
            let d = sl - se
            let y = stepSize()
            let code = Self.quantize(d, y)
            let dq = Self.reconstruct(sign: code & 8, dqln: Self.dqlntab[code], y: y)
            let sr = dq < 0 ? se - (dq & 0x3FFF) : se + dq
            let dqsez = sr + sez - se
            update(y: y, wi: Self.witab[code] << 5, fi: Self.fitab[code] << 9, dq: dq, sr: sr, dqsez: dqsez)
            return UInt8(code & 0x0F)
        }

        mutating func decodeCode(_ code: Int) -> Int16 {
            let c = code & 0x0F
            let sezi = predictorZero()
            let sez = sezi >> 1
            let se = (sezi + predictorPole()) >> 1
            let y = stepSize()
            let dq = Self.reconstruct(sign: c & 8, dqln: Self.dqlntab[c], y: y)
            let sr = dq < 0 ? se - (dq & 0x3FFF) : se + dq
            let dqsez = sr - se + sez
            update(y: y, wi: Self.witab[c] << 5, fi: Self.fitab[c] << 9, dq: dq, sr: sr, dqsez: dqsez)
            return Int16(clamping: sr << 2)
        }
    }

    public static func encodeADPCMG726FourBit(_ samples: [Int16]) -> Data {
        var state = G726State()
        var out = Data(capacity: (samples.count + 1) / 2)
        var hi: UInt8?
        for s in samples {
            let nib = state.encodeSample(s)
            if let high = hi {
                out.append((high << 4) | nib)
                hi = nil
            } else {
                hi = nib
            }
        }
        if let high = hi {
            out.append(high << 4)
        }
        return out
    }

    public static func decodeADPCMG726FourBit(_ data: Data) -> [Int16] {
        var state = G726State()
        var out: [Int16] = []
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(state.decodeCode(Int((byte >> 4) & 0x0F)))
            out.append(state.decodeCode(Int(byte & 0x0F)))
        }
        return out
    }

    // MARK: - Additional v1.3 Format Signatures

    public static let v13Signatures: [UniversalContainersAndSubtitles.FormatSignature] = [
        .init(
            ext: "aifc", formatName: "aiff", longName: "Audio IFF-C", magic: Array("FORM".utf8), codecName: "pcm_s16be",
            codecType: "audio"),
        .init(
            ext: "paf", formatName: "paf", longName: "Amazing Studio Packed Animation File",
            magic: Array("Packed Animation File".utf8), codecName: "paf_video", codecType: "video"),
        .init(
            ext: "rso", formatName: "rso", longName: "Lego Mindstorms RSO", magic: [0x01, 0x00], codecName: "pcm_u8",
            codecType: "audio"),
        .init(
            ext: "flic", formatName: "flic", longName: "FLI/FLC/FLX animation",
            magic: [0x00, 0x00, 0x00, 0x00, 0x11, 0xAF], codecName: "flic", codecType: "video"),
        .init(
            ext: "wtv", formatName: "wtv", longName: "Windows Television (WTV)",
            magic: [0xB7, 0xD8, 0x00, 0x20, 0x37, 0x49, 0xDA, 0x11], codecName: "mpeg2video", codecType: "video"),
        .init(
            ext: "dirac", formatName: "dirac", longName: "raw Dirac", magic: Array("BBCD".utf8), codecName: "dirac",
            codecType: "video"),
        .init(
            ext: "dnxhd", formatName: "dnxhd", longName: "raw DNxHD (SMPTE VC-3)",
            magic: [0x00, 0x00, 0x02, 0x80, 0x01], codecName: "dnxhd", codecType: "video"),
        .init(
            ext: "vc1", formatName: "vc1", longName: "raw VC-1 video", magic: [0x00, 0x00, 0x01, 0x0F],
            codecName: "vc1", codecType: "video"),
        .init(
            ext: "m2v", formatName: "mpeg2video", longName: "raw MPEG-2 video", magic: [0x00, 0x00, 0x01, 0xB3],
            codecName: "mpeg2video", codecType: "video"),
        .init(
            ext: "m1v", formatName: "mpeg1video", longName: "raw MPEG-1 video", magic: [0x00, 0x00, 0x01, 0xB3],
            codecName: "mpeg1video", codecType: "video"),
        .init(
            ext: "ac3", formatName: "ac3", longName: "raw AC-3", magic: [0x0B, 0x77], codecName: "ac3",
            codecType: "audio"),
        .init(
            ext: "eac3", formatName: "eac3", longName: "raw E-AC-3", magic: [0x0B, 0x77], codecName: "eac3",
            codecType: "audio"),
        .init(
            ext: "dts", formatName: "dts", longName: "raw DTS", magic: [0x7F, 0xFE, 0x80, 0x01], codecName: "dts",
            codecType: "audio"),
        .init(
            ext: "mlp", formatName: "mlp", longName: "raw MLP",
            magic: [0x00, 0x00, 0x00, 0x00, 0xF8, 0x72, 0x6F, 0xBB], codecName: "mlp", codecType: "audio"),
        .init(
            ext: "thd", formatName: "truehd", longName: "raw TrueHD",
            magic: [0x00, 0x00, 0x00, 0x00, 0xF8, 0x72, 0x6F, 0xBA], codecName: "truehd", codecType: "audio"),
        .init(
            ext: "mp2", formatName: "mp2", longName: "MP2 (MPEG audio layer 2)", magic: [0xFF, 0xFD], codecName: "mp2",
            codecType: "audio"),
        .init(
            ext: "stl", formatName: "stl", longName: "Spruce subtitle format", magic: Array("$FontName".utf8),
            codecName: "stl", codecType: "subtitle"),
        .init(
            ext: "sub", formatName: "subviewer", longName: "SubViewer subtitle format",
            magic: Array("[INFORMATION]".utf8), codecName: "subviewer", codecType: "subtitle"),
        .init(
            ext: "aqt", formatName: "aqtitle", longName: "AQTitle subtitles", magic: Array("-->>".utf8),
            codecName: "text", codecType: "subtitle"),
        .init(
            ext: "pjs", formatName: "pjs", longName: "PJS (Phoenix Japanimation Society) subtitles",
            magic: Array("0,".utf8), codecName: "pjs", codecType: "subtitle"),
        .init(
            ext: "vpl", formatName: "vplayer", longName: "VPlayer subtitles", magic: Array("00:00:".utf8),
            codecName: "vplayer", codecType: "subtitle"),
        .init(
            ext: "spdif", formatName: "spdif", longName: "IEC 61937 (used on S/PDIF - IEC958)",
            magic: [0xF8, 0x72, 0x4E, 0x1F], codecName: "ac3", codecType: "audio"),
    ]
}
