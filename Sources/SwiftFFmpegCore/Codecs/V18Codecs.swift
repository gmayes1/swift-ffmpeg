import Accelerate
import AudioToolbox
import Compression
import Foundation

public enum V18Codecs {


    private static let imaIndexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8,
    ]
    private static let imaStepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230,
        253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963,
        1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327,
        3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487,
        12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]
    private static let okiStepTable: [Int] = [
        16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97,
        107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449,
        494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552,
    ]

    private static func clamp16(_ v: Int) -> Int16 {
        Int16(max(-32_768, min(32_767, v)))
    }
    private static func clampU8(_ v: Int) -> UInt8 {
        UInt8(max(0, min(255, v)))
    }

    private static func imaStepDecode(_ nibble: Int, predictor: inout Int, stepIndex: inout Int) -> Int16 {
        let step = imaStepTable[stepIndex]
        var diff = step >> 3
        if (nibble & 1) != 0 { diff += step >> 2 }
        if (nibble & 2) != 0 { diff += step >> 1 }
        if (nibble & 4) != 0 { diff += step }
        if (nibble & 8) != 0 {
            predictor -= diff
        } else {
            predictor += diff
        }
        predictor = max(-32_768, min(32_767, predictor))
        stepIndex = max(0, min(88, stepIndex + imaIndexTable[nibble & 0x0F]))
        return Int16(predictor)
    }

    private static func imaStepEncode(_ sample: Int16, predictor: inout Int, stepIndex: inout Int) -> UInt8 {
        let step = imaStepTable[stepIndex]
        var diff = Int(sample) - predictor
        var nibble = 0
        if diff < 0 {
            nibble = 8
            diff = -diff
        }
        var vpdiff = step >> 3
        if diff >= step {
            nibble |= 4
            diff -= step
            vpdiff += step
        }
        if diff >= (step >> 1) {
            nibble |= 2
            diff -= (step >> 1)
            vpdiff += (step >> 1)
        }
        if diff >= (step >> 2) {
            nibble |= 1
            vpdiff += (step >> 2)
        }
        if (nibble & 8) != 0 {
            predictor -= vpdiff
        } else {
            predictor += vpdiff
        }
        predictor = max(-32_768, min(32_767, predictor))
        stepIndex = max(0, min(88, stepIndex + imaIndexTable[nibble & 0x0F]))
        return UInt8(nibble)
    }

    public static func zlibCompress(_ raw: Data) throws -> Data {
        let src = [UInt8](raw)
        let cap = max(64, src.count + src.count / 8 + 64)
        var dst = [UInt8](repeating: 0, count: cap)
        let deflatedLen = dst.withUnsafeMutableBufferPointer { dstPtr in
            src.withUnsafeBufferPointer { srcPtr in
                compression_encode_buffer(
                    dstPtr.baseAddress!, cap,
                    srcPtr.baseAddress!, src.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard deflatedLen > 0 else {
            throw FFmpegError.mediaFailure("Apple Compression zlib deflate failed")
        }
        var out = Data(capacity: 2 + deflatedLen + 4)
        out.append(contentsOf: [0x78, 0x9C])
        out.append(contentsOf: dst.prefix(deflatedLen))
        let adler = V18FormatsAndContainers.adler32(raw)
        V18FormatsAndContainers.appendBE(&out, adler)
        return out
    }

    public static func zlibDecompress(_ zlibData: Data, expectedSize: Int) throws -> Data {
        let b = [UInt8](zlibData)
        guard b.count >= 6 else { throw FFmpegError.mediaFailure("Truncated zlib stream") }
        let hasZlibHeader = (b[0] & 0x0F) == 8 && ((Int(b[0]) << 8 | Int(b[1])) % 31 == 0)
        let start = hasZlibHeader ? 2 : 0
        let end = hasZlibHeader ? max(start, b.count - 4) : b.count
        let payload = Array(b[start..<end])
        let cap = max(expectedSize + 64, 4096)
        var dst = [UInt8](repeating: 0, count: cap)
        let inflatedLen = dst.withUnsafeMutableBufferPointer { dstPtr in
            payload.withUnsafeBufferPointer { srcPtr in
                compression_decode_buffer(
                    dstPtr.baseAddress!, cap,
                    srcPtr.baseAddress!, payload.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard inflatedLen > 0 else {
            throw FFmpegError.mediaFailure("Apple Compression zlib inflate failed")
        }
        return Data(dst.prefix(inflatedLen))
    }


    public static func decodeQDesign(
        packets: [Data],
        sampleRate: Double,
        channels: Int,
        magicCookie: Data?,
        isQDM2: Bool
    ) throws -> [Int16] {
        _ = magicCookie
        let floats = try V17AppleFrameworkCodecs.decodePacketsWithAudioToolbox(
            packets: packets,
            formatID: isQDM2 ? kAudioFormatQDesign2 : kAudioFormatQDesign,
            sampleRate: sampleRate,
            channels: UInt32(max(1, channels)),
            framesPerPacket: isQDM2 ? 256 : 512
        )
        return floats.map { Int16(clamping: Int((max(-1.0, min(1.0, $0)) * 32767.0).rounded())) }
    }


    public static func encodePCMS64(_ samples: [Int64], littleEndian: Bool) -> Data {
        var out = Data(capacity: samples.count * 8)
        for s in samples {
            if littleEndian { V18FormatsAndContainers.appendLE(&out, s) }
            else { V18FormatsAndContainers.appendBE(&out, s) }
        }
        return out
    }

    public static func decodePCMS64(_ data: Data, littleEndian: Bool) -> [Int64] {
        let b = [UInt8](data)
        let n = b.count / 8
        var out = [Int64](repeating: 0, count: n)
        for i in 0..<n {
            let u = littleEndian ? V18FormatsAndContainers.u64LE(b, i * 8) : V18FormatsAndContainers.u64BE(b, i * 8)
            out[i] = Int64(bitPattern: u)
        }
        return out
    }

    public static func encodePCMS16BEPlanar(_ interleaved: [Int16], channels: Int) -> Data {
        let ch = max(1, channels)
        let frames = interleaved.count / ch
        var out = Data(capacity: frames * ch * 2)
        for c in 0..<ch {
            for f in 0..<frames {
                V18FormatsAndContainers.appendBE(&out, interleaved[f * ch + c])
            }
        }
        return out
    }

    public static func decodePCMS16BEPlanar(_ data: Data, channels: Int) -> [Int16] {
        let b = [UInt8](data)
        let ch = max(1, channels)
        let frames = b.count / (ch * 2)
        var out = [Int16](repeating: 0, count: frames * ch)
        for c in 0..<ch {
            let base = c * frames * 2
            for f in 0..<frames {
                out[f * ch + c] = Int16(bitPattern: V18FormatsAndContainers.u16BE(b, base + f * 2))
            }
        }
        return out
    }

    public static func decodePCMDVDA(_ data: Data, bitsPerSample: Int = 16, channels: Int = 2) -> [Int32] {
        let b = [UInt8](data)
        var out: [Int32] = []
        if bitsPerSample == 16 {
            let n = b.count / 2
            out.reserveCapacity(n)
            for i in 0..<n {
                out.append(Int32(Int16(bitPattern: V18FormatsAndContainers.u16BE(b, i * 2))) << 8)
            }
        } else {
            let groupBytes = channels * 2 * 3
            var off = 0
            while off + groupBytes <= b.count {
                let lsbBase = off + channels * 4
                for s in 0..<(channels * 2) {
                    let hi = Int32(Int16(bitPattern: V18FormatsAndContainers.u16BE(b, off + s * 2)))
                    let lo = Int32(b[lsbBase + s])
                    out.append((hi << 8) | lo)
                }
                off += groupBytes
            }
        }
        return out
    }

    public static func decodePCMLXF(_ data: Data, channels: Int = 2) -> [Int32] {
        let b = [UInt8](data)
        let ch = max(1, channels)
        let pairBytes = 5
        let pairs = b.count / (ch * pairBytes)
        var out = [Int32](repeating: 0, count: pairs * 2 * ch)
        for c in 0..<ch {
            let base = c * pairs * pairBytes
            for p in 0..<pairs {
                let o = base + p * 5
                var s0 = Int32(b[o]) | (Int32(b[o + 1]) << 8) | (Int32(b[o + 2] & 0x0F) << 16)
                if (s0 & 0x80000) != 0 { s0 |= Int32(bitPattern: 0xFFF0_0000) }
                var s1 = (Int32(b[o + 2]) >> 4) | (Int32(b[o + 3]) << 4) | (Int32(b[o + 4]) << 12)
                if (s1 & 0x80000) != 0 { s1 |= Int32(bitPattern: 0xFFF0_0000) }
                out[(p * 2) * ch + c] = s0 << 4
                out[(p * 2 + 1) * ch + c] = s1 << 4
            }
        }
        return out
    }

    public static func decodePCMSGA(_ data: Data) -> [Int16] {
        data.map { byte in
            let mag = Int(byte & 0x7F)
            let signed = (byte & 0x80) != 0 ? mag : -mag
            return Int16(clamping: signed << 8)
        }
    }

    public static func encodeS302M(samples16: [Int16], channels: Int = 2) throws -> Data {
        guard [2, 4, 6, 8].contains(channels) else {
            throw FFmpegError.invalidArguments("SMPTE 302M requires 2, 4, 6, or 8 channels")
        }
        let frames = samples16.count / channels
        let payloadBytes = frames * channels * 20 / 8
        var out = Data(capacity: 4 + payloadBytes)
        let numChCode = UInt32((channels / 2) - 1) & 0x03
        let hdr: UInt32 = (UInt32(payloadBytes) << 16) | (numChCode << 14)
        V18FormatsAndContainers.appendBE(&out, hdr)

        let revByte: [UInt8] = (0..<256).map { v in
            var x = v; var r = 0
            for _ in 0..<8 { r = (r << 1) | (x & 1); x >>= 1 }
            return UInt8(r)
        }

        var bitAcc: UInt64 = 0
        var bitCnt = 0
        func emitBitsMSB(_ value: UInt64, _ count: Int) {
            bitAcc = (bitAcc << count) | (value & ((UInt64(1) << count) - 1))
            bitCnt += count
            while bitCnt >= 8 {
                bitCnt -= 8
                out.append(UInt8((bitAcc >> bitCnt) & 0xFF))
            }
        }

        for f in 0..<frames {
            for c in 0..<channels {
                let s = UInt16(bitPattern: samples16[f * channels + c])
                let loRev = UInt64(revByte[Int(s & 0xFF)])
                let hiRev = UInt64(revByte[Int((s >> 8) & 0xFF)])
                let sample16Rev = (loRev << 8) | hiRev
                let ones = s.nonzeroBitCount
                let p: UInt64 = UInt64(ones & 1)
                let vucp: UInt64 = p
                emitBitsMSB(sample16Rev, 16)
                emitBitsMSB(vucp, 4)
            }
        }
        if bitCnt > 0 {
            out.append(UInt8((bitAcc << (8 - bitCnt)) & 0xFF))
        }
        return out
    }

    public static func encodeComfortNoise(samples: [Int16], order: Int = 4) -> Data {
        let n = max(1, samples.count)
        let floats = samples.map { Double($0) / 32768.0 }
        let energy = floats.reduce(0.0) { $0 + $1 * $1 } / Double(n)
        let dbov = energy > 1e-12 ? max(0, min(127, Int((-10.0 * log10(energy)).rounded()))) : 127
        var out = Data([UInt8(dbov)])
        let r0 = max(1e-12, floats.reduce(0.0) { $0 + $1 * $1 })
        for k in 1...min(10, max(0, order)) {
            var rk = 0.0
            for i in k..<floats.count { rk += floats[i] * floats[i - k] }
            let refl = max(-0.95, min(0.95, rk / r0))
            out.append(UInt8(clamping: Int(((refl + 1.0) * 127.5).rounded())))
        }
        return out
    }

    public static func decodeComfortNoise(_ sidPacket: Data, sampleCount: Int = 160) -> [Int16] {
        guard let first = sidPacket.first else { return [Int16](repeating: 0, count: sampleCount) }
        let dbov = Double(first & 0x7F)
        let rms = pow(10.0, -dbov / 20.0) * 32767.0
        let refls: [Double] = sidPacket.dropFirst().map { (Double($0) / 127.5) - 1.0 }
        let a1 = refls.first ?? 0.0
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var prev = 0.0
        var out = [Int16](repeating: 0, count: sampleCount)
        for i in 0..<sampleCount {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u1 = Double((state >> 33) & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
            let white = (u1 * 2.0 - 1.0) * sqrt(3.0)
            let y = white * (1.0 - abs(a1) * 0.5) + a1 * 0.5 * prev
            prev = y
            out[i] = clamp16(Int((y * rms).rounded()))
        }
        return out
    }


    private static let qoaDequantTab: [[Int]] = [
        [1, -1, 3, -3, 5, -5, 7, -7],
        [5, -5, 18, -18, 32, -32, 49, -49],
        [16, -16, 53, -53, 95, -95, 147, -147],
        [34, -34, 113, -113, 203, -203, 315, -315],
        [63, -63, 210, -210, 378, -378, 588, -588],
        [104, -104, 345, -345, 621, -621, 966, -966],
        [158, -158, 528, -528, 950, -950, 1477, -1477],
        [228, -228, 760, -760, 1368, -1368, 2128, -2128],
        [316, -316, 1053, -1053, 1895, -1895, 2947, -2947],
        [422, -422, 1405, -1405, 2529, -2529, 3934, -3934],
        [548, -548, 1828, -1828, 3290, -3290, 5117, -5117],
        [696, -696, 2320, -2320, 4176, -4176, 6496, -6496],
        [868, -868, 2893, -2893, 5207, -5207, 8099, -8099],
        [1064, -1064, 3548, -3548, 6386, -6386, 9933, -9933],
        [1286, -1286, 4288, -4288, 7718, -7718, 12005, -12005],
        [1536, -1536, 5120, -5120, 9216, -9216, 14336, -14336],
    ]

    public static func decodeQOA(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 16, b[0] == 0x71, b[1] == 0x6F, b[2] == 0x61, b[3] == 0x66 else {
            throw FFmpegError.mediaFailure("Invalid QOA qoaf magic")
        }
        let totalSamplesPerCh = Int(V18FormatsAndContainers.u32BE(b, 4))
        var off = 8
        var channels = 1
        var sampleRate = 44_100
        var out: [Int16] = []
        out.reserveCapacity(totalSamplesPerCh * 2)

        while off + 8 <= b.count {
            let hdr = V18FormatsAndContainers.u64BE(b, off)
            off += 8
            channels = Int((hdr >> 56) & 0xFF)
            sampleRate = Int((hdr >> 32) & 0x00FF_FFFF)
            let frameSamples = Int((hdr >> 16) & 0xFFFF)
            let frameSize = Int(hdr & 0xFFFF)
            guard channels > 0, channels <= 8, frameSamples > 0, off - 8 + frameSize <= b.count else { break }

            var history = [[Int]](repeating: [0, 0, 0, 0], count: channels)
            var weights = [[Int]](repeating: [0, 0, 0, 0], count: channels)
            for c in 0..<channels {
                guard off + 16 <= b.count else { break }
                let h = V18FormatsAndContainers.u64BE(b, off)
                let w = V18FormatsAndContainers.u64BE(b, off + 8)
                off += 16
                for i in 0..<4 {
                    history[c][i] = Int(Int16(bitPattern: UInt16((h >> (48 - i * 16)) & 0xFFFF)))
                    weights[c][i] = Int(Int16(bitPattern: UInt16((w >> (48 - i * 16)) & 0xFFFF)))
                }
            }
            var frameBuf = [Int16](repeating: 0, count: frameSamples * channels)
            var sampleIdx = 0
            while sampleIdx < frameSamples {
                let sliceLen = min(20, frameSamples - sampleIdx)
                for c in 0..<channels {
                    guard off + 8 <= b.count else { break }
                    var slice = V18FormatsAndContainers.u64BE(b, off)
                    off += 8
                    let sfQuant = Int((slice >> 60) & 0x0F)
                    slice <<= 4
                    for si in 0..<sliceLen {
                        var predicted = 0
                        for i in 0..<4 { predicted += history[c][i] * weights[c][i] }
                        predicted >>= 13
                        let quantized = Int((slice >> 61) & 0x07)
                        slice <<= 3
                        let dequant = qoaDequantTab[sfQuant][quantized]
                        let reconstructed = max(-32_768, min(32_767, predicted + dequant))
                        let delta = dequant >> 4
                        for i in 0..<4 {
                            weights[c][i] += (history[c][i] < 0) ? -delta : delta
                        }
                        history[c][0] = history[c][1]
                        history[c][1] = history[c][2]
                        history[c][2] = history[c][3]
                        history[c][3] = reconstructed
                        frameBuf[(sampleIdx + si) * channels + c] = Int16(reconstructed)
                    }
                }
                sampleIdx += sliceLen
            }
            out.append(contentsOf: frameBuf)
        }
        return .init(samples: out, sampleRate: sampleRate, channels: channels)
    }


    public static func decodeDSD(_ data: Data, lsbf: Bool) -> [Int16] {
        let weights: [Double] = [0.04, 0.11, 0.17, 0.18, 0.18, 0.17, 0.11, 0.04]
        var out = [Int16]()
        out.reserveCapacity(data.count)
        for byte in data {
            var acc = 0.0
            for bit in 0..<8 {
                let b = lsbf ? ((byte >> bit) & 1) : ((byte >> (7 - bit)) & 1)
                acc += (b == 1 ? 1.0 : -1.0) * weights[bit]
            }
            out.append(clamp16(Int((acc * 28_000.0).rounded())))
        }
        return out
    }

    public static func decodeDSDPlanarBlocks(
        _ data: Data,
        channels: Int,
        blockSizePerChannel: Int,
        lsbf: Bool
    ) -> [Int16] {
        let ch = max(1, channels)
        let blk = max(1, blockSizePerChannel)
        let strideBytes = ch * blk
        let b = [UInt8](data)
        var out: [Int16] = []
        var off = 0
        while off + strideBytes <= b.count {
            var chDecoded: [[Int16]] = []
            for c in 0..<ch {
                let slice = Data(b[(off + c * blk)..<(off + (c + 1) * blk)])
                chDecoded.append(decodeDSD(slice, lsbf: lsbf))
            }
            for i in 0..<blk {
                for c in 0..<ch { out.append(chDecoded[c][i]) }
            }
            off += strideBytes
        }
        return out
    }

    public static func encodeDSDMSBF(_ samples: [Int16]) -> Data {
        var out = Data(capacity: samples.count)
        var err = 0.0
        for s in samples {
            let target = Double(s) / 32768.0
            var byte: UInt8 = 0
            for bit in 0..<8 {
                let x = target + err
                if x >= 0.0 {
                    byte |= (1 << (7 - bit))
                    err = x - 1.0
                } else {
                    err = x + 1.0
                }
            }
            out.append(byte)
        }
        return out
    }


    private static let fibTable: [Int8] = [-34, -21, -13, -8, -5, -3, -2, -1, 0, 1, 2, 3, 5, 8, 13, 21]
    private static let expTable: [Int8] = [-128, -64, -32, -16, -8, -4, -2, -1, 0, 1, 2, 4, 8, 16, 32, 64]

    public static func decode8SVX(_ data: Data, exponential: Bool) -> [Int16] {
        guard data.count >= 2 else { return [] }
        let tab = exponential ? expTable : fibTable
        var cur = Int(Int8(bitPattern: data[1]))
        var out: [Int16] = [Int16(cur << 8)]
        for byte in data.dropFirst(2) {
            cur = Int(Int8(truncatingIfNeeded: cur + Int(tab[Int(byte >> 4)])))
            out.append(Int16(cur << 8))
            cur = Int(Int8(truncatingIfNeeded: cur + Int(tab[Int(byte & 0x0F)])))
            out.append(Int16(cur << 8))
        }
        return out
    }

    private static let interplayDeltaTable: [Int16] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31,
        32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 47, 51, 56, 61,
        66, 72, 79, 86, 94, 102, 112, 122, 133, 145, 158, 173, 189, 206, 225, 245,
        267, 292, 318, 348, 379, 414, 452, 493, 538, 587, 640, 699, 763, 832, 908, 991,
        1081, 1180, 1288, 1405, 1534, 1673, 1826, 1993, 2175, 2373, 2590, 2826, 3084, 3365, 3672, 4008,
        4373, 4772, 5208, 5683, 6202, 6767, 7385, 8059, 8794, 9597, 10472, 11428, 12471, 13609, 14851, 16206,
        17685, 19298, 21060, 22981, 25078, 27367, 29864, 32589, -29973, -26728, -23186, -19322, -15105, -10503, -5481, -1,
        1, 5481, 10503, 15105, 19322, 23186, 26728, 29973, -32589, -29864, -27367, -25078, -22981, -21060, -19298, -17685,
        -16206, -14851, -13609, -12471, -11428, -10472, -9597, -8794, -8059, -7385, -6767, -6202, -5683, -5208, -4772, -4373,
        -4008, -3672, -3365, -3084, -2826, -2590, -2373, -2175, -1993, -1826, -1673, -1534, -1405, -1288, -1180, -1081,
        -991, -908, -832, -763, -699, -640, -587, -538, -493, -452, -414, -379, -348, -318, -292, -267,
        -245, -225, -206, -189, -173, -158, -145, -133, -122, -112, -102, -94, -86, -79, -72, -66,
        -61, -56, -51, -47, -43, -42, -41, -40, -39, -38, -37, -36, -35, -34, -33, -32,
        -31, -30, -29, -28, -27, -26, -25, -24, -23, -22, -21, -20, -19, -18, -17, -16,
        -15, -14, -13, -12, -11, -10, -9, -8, -7, -6, -5, -4, -3, -2, -1, 0,
    ]

    public static func decodeInterplayDPCM(_ data: Data, channels: Int = 1) -> [Int16] {
        let ch = max(1, min(2, channels))
        let b = [UInt8](data)
        guard b.count >= ch * 2 else { return [] }
        var pred = [Int](repeating: 0, count: ch)
        var out: [Int16] = []
        for c in 0..<ch {
            pred[c] = Int(Int16(bitPattern: V18FormatsAndContainers.u16LE(b, c * 2)))
            out.append(Int16(pred[c]))
        }
        var cIdx = 0
        for byte in b.dropFirst(ch * 2) {
            pred[cIdx] = Int(clamp16(pred[cIdx] + Int(interplayDeltaTable[Int(byte)])))
            out.append(Int16(pred[cIdx]))
            cIdx = (cIdx + 1) % ch
        }
        return out
    }

    private static let wsADPCM2Bit: [Int] = [-2, -1, 0, 1]
    private static let wsADPCM4Bit: [Int] = [-9, -8, -6, -5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 8]

    public static func decodeWestwoodSND1(_ data: Data) -> [Int16] {
        let b = [UInt8](data)
        var out: [Int16] = []
        var sample = 0x80
        var off = 0
        while off < b.count {
            let cmd = b[off]
            off += 1
            let code = cmd >> 6
            let count = Int(cmd & 0x3F)
            switch code {
            case 0:
                for _ in 0..<(count + 1) {
                    guard off < b.count else { break }
                    var v = b[off]; off += 1
                    for _ in 0..<4 {
                        sample = max(0, min(255, sample + wsADPCM2Bit[Int(v & 3)]))
                        out.append(Int16((sample - 128) << 8))
                        v >>= 2
                    }
                }
            case 1:
                for _ in 0..<(count + 1) {
                    guard off < b.count else { break }
                    let v = b[off]; off += 1
                    sample = max(0, min(255, sample + wsADPCM4Bit[Int(v & 0x0F)]))
                    out.append(Int16((sample - 128) << 8))
                    sample = max(0, min(255, sample + wsADPCM4Bit[Int(v >> 4)]))
                    out.append(Int16((sample - 128) << 8))
                }
            case 2:
                if (count & 0x20) != 0 {
                    let delta = Int(Int8(bitPattern: UInt8(count << 2))) >> 2
                    sample = max(0, min(255, sample + delta))
                    out.append(Int16((sample - 128) << 8))
                } else {
                    for _ in 0..<(count + 1) {
                        guard off < b.count else { break }
                        sample = Int(b[off]); off += 1
                        out.append(Int16((sample - 128) << 8))
                    }
                }
            default:
                for _ in 0..<(count + 1) {
                    out.append(Int16((sample - 128) << 8))
                }
            }
        }
        return out
    }

    public static func encodeADPCMG726LE(_ samples: [Int16]) -> Data {
        let be = V13CodecsAndFormats.encodeADPCMG726FourBit(samples)
        return Data(be.map { (($0 & 0x0F) << 4) | (($0 & 0xF0) >> 4) })
    }

    public static func decodeADPCMG726LE(_ data: Data) -> [Int16] {
        let swapped = Data(data.map { (($0 & 0x0F) << 4) | (($0 & 0xF0) >> 4) })
        return V13CodecsAndFormats.decodeADPCMG726FourBit(swapped)
    }

    public static func adxCoefficients(cutoff: Int, sampleRate: Int) -> (Int, Int) {
        let a = sqrt(2.0) - cos(2.0 * .pi * Double(cutoff) / Double(max(1, sampleRate)))
        let b = sqrt(2.0) - 1.0
        let c = (a - sqrt((a + b) * (a - b))) / b
        let c1 = Int((c * 2.0 * 4096.0).rounded())
        let c2 = Int((-(c * c) * 4096.0).rounded())
        return (c1, c2)
    }

    public static func encodeADPCMADX(
        _ samples: [Int16],
        sampleRate: Int,
        channels: Int = 1,
        cutoff: Int = 500
    ) -> Data {
        let ch = max(1, min(2, channels))
        let frames = samples.count / ch
        let (c1, c2) = adxCoefficients(cutoff: cutoff, sampleRate: sampleRate)
        var s1 = [Int](repeating: 0, count: ch)
        var s2 = [Int](repeating: 0, count: ch)
        var out = Data()
        var f = 0
        while f < frames {
            for c in 0..<ch {
                var blk = [Int](repeating: 0, count: 32)
                var maxErr = 0
                var ts1 = s1[c]
                var ts2 = s2[c]
                for i in 0..<32 {
                    let v = (f + i < frames) ? Int(samples[(f + i) * ch + c]) : 0
                    let pred = (c1 * ts1 + c2 * ts2) >> 12
                    let err = v - pred
                    blk[i] = v
                    maxErr = max(maxErr, abs(err))
                    ts2 = ts1
                    ts1 = v
                }
                let scale = max(1, min(0x1FFF, (maxErr + 6) / 7))
                V18FormatsAndContainers.appendBE(&out, UInt16(scale - 1))
                var bytes = [UInt8](repeating: 0, count: 16)
                for i in 0..<32 {
                    let pred = (c1 * s1[c] + c2 * s2[c]) >> 12
                    let err = blk[i] - pred
                    var q = (err >= 0) ? ((err + scale / 2) / scale) : ((err - scale / 2) / scale)
                    q = max(-8, min(7, q))
                    let recon = max(-32_768, min(32_767, pred + q * scale))
                    s2[c] = s1[c]
                    s1[c] = recon
                    let nib = UInt8(q & 0x0F)
                    if (i & 1) == 0 { bytes[i / 2] = nib << 4 }
                    else { bytes[i / 2] |= nib }
                }
                out.append(contentsOf: bytes)
            }
            f += 32
        }
        return out
    }

    public static func decodeADPCMADX(
        _ data: Data,
        sampleRate: Int,
        channels: Int = 1,
        cutoff: Int = 500,
        totalFrames: Int? = nil
    ) -> [Int16] {
        let ch = max(1, min(2, channels))
        let (c1, c2) = adxCoefficients(cutoff: cutoff, sampleRate: sampleRate)
        let b = [UInt8](data)
        var s1 = [Int](repeating: 0, count: ch)
        var s2 = [Int](repeating: 0, count: ch)
        var out: [Int16] = []
        var off = 0
        while off + 18 * ch <= b.count {
            if b[off] == 0x80 && b[off + 1] == 0x01 { break }
            var blockOut = [Int16](repeating: 0, count: 32 * ch)
            for c in 0..<ch {
                let scale = Int(V18FormatsAndContainers.u16BE(b, off) & 0x1FFF) + 1
                off += 2
                for i in 0..<32 {
                    let byte = b[off + i / 2]
                    var nib = Int((i & 1) == 0 ? (byte >> 4) : (byte & 0x0F))
                    if nib >= 8 { nib -= 16 }
                    let pred = (c1 * s1[c] + c2 * s2[c]) >> 12
                    let sample = max(-32_768, min(32_767, pred + nib * scale))
                    s2[c] = s1[c]
                    s1[c] = sample
                    blockOut[i * ch + c] = Int16(sample)
                }
                off += 16
            }
            out.append(contentsOf: blockOut)
        }
        if let tf = totalFrames, out.count > tf * ch {
            return Array(out.prefix(tf * ch))
        }
        return out
    }

    public static func encodeADPCMArgo(_ samples: [Int16], channels: Int = 1) -> Data {
        let ch = max(1, min(2, channels))
        let frames = samples.count / ch
        var prev1 = [Int](repeating: 0, count: ch)
        var prev2 = [Int](repeating: 0, count: ch)
        var out = Data()
        var f = 0
        while f < frames {
            for c in 0..<ch {
                var bestShift = 2
                var bestErr = Int64.max
                var bestNibbles = [UInt8](repeating: 0, count: 32)
                var bestP1 = prev1[c]
                var bestP2 = prev2[c]
                for shift in 2...14 {
                    var p1 = prev1[c]
                    var p2 = prev2[c]
                    var errSum: Int64 = 0
                    var nibs = [UInt8](repeating: 0, count: 32)
                    for i in 0..<32 {
                        let target = (f + i < frames) ? Int(samples[(f + i) * ch + c]) : 0
                        let step = 1 << shift
                        let diff = target - p1
                        let q = max(-8, min(7, (diff >= 0 ? (diff + step / 2) : (diff - step / 2)) / step))
                        let recon = max(-32_768, min(32_767, p1 + (q << shift)))
                        let e = Int64(target - recon)
                        errSum += e * e
                        p2 = p1
                        p1 = recon
                        nibs[i] = UInt8(q & 0x0F)
                    }
                    if errSum < bestErr {
                        bestErr = errSum
                        bestShift = shift
                        bestNibbles = nibs
                        bestP1 = p1
                        bestP2 = p2
                    }
                }
                prev1[c] = bestP1
                prev2[c] = bestP2
                out.append(UInt8((bestShift << 4) | 0x00))
                for i in stride(from: 0, to: 32, by: 2) {
                    out.append((bestNibbles[i] << 4) | bestNibbles[i + 1])
                }
            }
            f += 32
        }
        return out
    }

    public static func decodeADPCMArgo(_ data: Data, channels: Int = 1) -> [Int16] {
        let ch = max(1, min(2, channels))
        let b = [UInt8](data)
        var prev1 = [Int](repeating: 0, count: ch)
        var prev2 = [Int](repeating: 0, count: ch)
        var out: [Int16] = []
        var off = 0
        while off + 17 * ch <= b.count {
            var block = [Int16](repeating: 0, count: 32 * ch)
            for c in 0..<ch {
                let ctrl = b[off]
                off += 1
                let shift = Int(ctrl >> 4)
                let useSecondOrder = (ctrl & 0x04) != 0
                for i in 0..<32 {
                    let byte = b[off + i / 2]
                    var nib = Int((i & 1) == 0 ? (byte >> 4) : (byte & 0x0F))
                    if nib >= 8 { nib -= 16 }
                    let pred = useSecondOrder ? (2 * prev1[c] - prev2[c]) : prev1[c]
                    let sample = max(-32_768, min(32_767, pred + (nib << shift)))
                    prev2[c] = prev1[c]
                    prev1[c] = sample
                    block[i * ch + c] = Int16(sample)
                }
                off += 16
            }
            out.append(contentsOf: block)
        }
        return out
    }

    public static func encodeADPCMIMAHighNibble(_ samples: [Int16], channels: Int = 1) -> Data {
        let ch = max(1, min(2, channels))
        var pred = [Int](repeating: 0, count: ch)
        var idx = [Int](repeating: 0, count: ch)
        var out = Data(capacity: (samples.count + 1) / 2)
        var hi: UInt8?
        for (i, s) in samples.enumerated() {
            let c = i % ch
            let nib = imaStepEncode(s, predictor: &pred[c], stepIndex: &idx[c])
            if let first = hi {
                out.append((first << 4) | nib)
                hi = nil
            } else {
                hi = nib
            }
        }
        if let first = hi { out.append(first << 4) }
        return out
    }

    public static func decodeADPCMIMAHighNibble(_ data: Data, channels: Int = 1) -> [Int16] {
        let ch = max(1, min(2, channels))
        var pred = [Int](repeating: 0, count: ch)
        var idx = [Int](repeating: 0, count: ch)
        var out: [Int16] = []
        out.reserveCapacity(data.count * 2)
        var sampleIdx = 0
        for byte in data {
            let c0 = sampleIdx % ch
            out.append(imaStepDecode(Int(byte >> 4), predictor: &pred[c0], stepIndex: &idx[c0]))
            sampleIdx += 1
            let c1 = sampleIdx % ch
            out.append(imaStepDecode(Int(byte & 0x0F), predictor: &pred[c1], stepIndex: &idx[c1]))
            sampleIdx += 1
        }
        return out
    }

    public static func encodeADPCMIMASSI(_ samples: [Int16], channels: Int = 1) -> Data {
        encodeADPCMIMAHighNibble(samples, channels: channels)
    }
    public static func decodeADPCMIMASSI(_ data: Data, channels: Int = 1) -> [Int16] {
        decodeADPCMIMAHighNibble(data, channels: channels)
    }
    public static func encodeADPCMIMAALP(_ samples: [Int16], channels: Int = 1) -> Data {
        encodeADPCMIMAHighNibble(samples, channels: channels)
    }
    public static func decodeADPCMIMAALP(_ data: Data, channels: Int = 1) -> [Int16] {
        decodeADPCMIMAHighNibble(data, channels: channels)
    }
    public static func encodeADPCMIMAAPM(_ samples: [Int16], channels: Int = 1) -> Data {
        encodeADPCMIMAHighNibble(samples, channels: channels)
    }
    public static func decodeADPCMIMAAPM(_ data: Data, channels: Int = 1) -> [Int16] {
        decodeADPCMIMAHighNibble(data, channels: channels)
    }

    public static func encodeADPCMIMAWS(_ samples: [Int16], channels: Int = 1) -> Data {
        let ch = max(1, min(2, channels))
        var pred = [Int](repeating: 0, count: ch)
        var idx = [Int](repeating: 0, count: ch)
        var out = Data(capacity: (samples.count + 1) / 2)
        var lo: UInt8?
        for (i, s) in samples.enumerated() {
            let c = i % ch
            let nib = imaStepEncode(s, predictor: &pred[c], stepIndex: &idx[c])
            if let first = lo {
                out.append(first | (nib << 4))
                lo = nil
            } else {
                lo = nib
            }
        }
        if let first = lo { out.append(first) }
        return out
    }

    public static func decodeADPCMIMAWS(_ data: Data, channels: Int = 1) -> [Int16] {
        let ch = max(1, min(2, channels))
        var pred = [Int](repeating: 0, count: ch)
        var idx = [Int](repeating: 0, count: ch)
        var out: [Int16] = []
        out.reserveCapacity(data.count * 2)
        var sampleIdx = 0
        for byte in data {
            let c0 = sampleIdx % ch
            out.append(imaStepDecode(Int(byte & 0x0F), predictor: &pred[c0], stepIndex: &idx[c0]))
            sampleIdx += 1
            let c1 = sampleIdx % ch
            out.append(imaStepDecode(Int(byte >> 4), predictor: &pred[c1], stepIndex: &idx[c1]))
            sampleIdx += 1
        }
        return out
    }

    public static func encodeADPCMIMAAMV(_ samples: [Int16]) -> Data {
        guard !samples.isEmpty else { return Data() }
        var pred = Int(samples[0])
        var idx = 0
        var out = Data()
        V18FormatsAndContainers.appendLE(&out, samples[0])
        out.append(0)
        out.append(0)
        V18FormatsAndContainers.appendLE(&out, UInt32(samples.count - 1))
        var lo: UInt8?
        for s in samples.dropFirst() {
            let nib = imaStepEncode(s, predictor: &pred, stepIndex: &idx)
            if let first = lo { out.append(first | (nib << 4)); lo = nil }
            else { lo = nib }
        }
        if let first = lo { out.append(first) }
        return out
    }

    public static func decodeADPCMIMAAMV(_ data: Data) -> [Int16] {
        let b = [UInt8](data)
        guard b.count >= 8 else { return [] }
        var pred = Int(Int16(bitPattern: V18FormatsAndContainers.u16LE(b, 0)))
        var idx = min(88, Int(b[2]))
        let count = Int(V18FormatsAndContainers.u32LE(b, 4))
        var out: [Int16] = [Int16(pred)]
        for byte in b.dropFirst(8) {
            if out.count - 1 >= count { break }
            out.append(imaStepDecode(Int(byte & 0x0F), predictor: &pred, stepIndex: &idx))
            if out.count - 1 >= count { break }
            out.append(imaStepDecode(Int(byte >> 4), predictor: &pred, stepIndex: &idx))
        }
        return out
    }

    public static func encodeADPCMSWF(_ samples: [Int16]) -> Data {
        guard !samples.isEmpty else { return Data() }
        var bitBuf: UInt64 = 0
        var bitCnt = 0
        var out = Data()
        func putMSB(_ v: UInt64, _ n: Int) {
            bitBuf = (bitBuf << n) | (v & ((UInt64(1) << n) - 1))
            bitCnt += n
            while bitCnt >= 8 {
                bitCnt -= 8
                out.append(UInt8((bitBuf >> bitCnt) & 0xFF))
            }
        }
        putMSB(2, 2)
        var pred = Int(samples[0])
        var idx = 0
        putMSB(UInt64(UInt16(bitPattern: samples[0])), 16)
        putMSB(UInt64(idx), 6)
        for s in samples.dropFirst() {
            let nib = imaStepEncode(s, predictor: &pred, stepIndex: &idx)
            putMSB(UInt64(nib), 4)
        }
        if bitCnt > 0 { out.append(UInt8((bitBuf << (8 - bitCnt)) & 0xFF)) }
        return out
    }

    public static func decodeADPCMSWF(_ data: Data) -> [Int16] {
        let b = [UInt8](data)
        guard b.count >= 4 else { return [] }
        var bitPos = 0
        let totalBits = b.count * 8
        func getMSB(_ n: Int) -> Int? {
            guard bitPos + n <= totalBits else { return nil }
            var v = 0
            for _ in 0..<n {
                let byte = b[bitPos >> 3]
                let shift = 7 - (bitPos & 7)
                v = (v << 1) | Int((byte >> shift) & 1)
                bitPos += 1
            }
            return v
        }
        guard let codeSize = getMSB(2), let initRaw = getMSB(16), let initIdx = getMSB(6) else { return [] }
        let nbBits = codeSize + 2
        var pred = Int(Int16(bitPattern: UInt16(initRaw)))
        var idx = min(88, initIdx)
        var out: [Int16] = [Int16(pred)]
        while let delta = getMSB(nbBits) {
            if nbBits == 4 {
                out.append(imaStepDecode(delta, predictor: &pred, stepIndex: &idx))
            } else {
                let signBit = 1 << (nbBits - 1)
                let magMask = signBit - 1
                let step = imaStepTable[idx]
                var diff = step >> (nbBits - 1)
                for bit in 0..<(nbBits - 1) {
                    if (delta & (1 << bit)) != 0 { diff += step >> (nbBits - 2 - bit) }
                }
                pred += (delta & signBit) != 0 ? -diff : diff
                pred = max(-32_768, min(32_767, pred))
                let mag = delta & magMask
                idx = max(0, min(88, idx + (mag >= (signBit >> 1) ? 2 : -1)))
                out.append(Int16(pred))
            }
        }
        return out
    }

    public static func decodeADPCMIMAOKI(_ data: Data) -> [Int16] {
        var pred = 0
        var idx = 0
        var out: [Int16] = []
        out.reserveCapacity(data.count * 2)
        for byte in data {
            for nib in [Int(byte >> 4), Int(byte & 0x0F)] {
                let step = okiStepTable[idx]
                var diff = step >> 3
                if (nib & 1) != 0 { diff += step >> 2 }
                if (nib & 2) != 0 { diff += step >> 1 }
                if (nib & 4) != 0 { diff += step }
                pred = max(-2048, min(2047, pred + ((nib & 8) != 0 ? -diff : diff)))
                idx = max(0, min(48, idx + imaIndexTable[nib]))
                out.append(Int16(pred << 4))
            }
        }
        return out
    }

    private static let psxFilterPos: [Int] = [0, 60, 115, 98, 122]
    private static let psxFilterNeg: [Int] = [0, 0, -52, -55, -60]

    public static func decodeADPCMPSX(_ data: Data) -> [Int16] {
        let b = [UInt8](data)
        var s1 = 0
        var s2 = 0
        var out: [Int16] = []
        var off = 0
        while off + 16 <= b.count {
            let shift = min(12, Int(b[off] & 0x0F))
            let filter = min(4, Int(b[off] >> 4))
            let f0 = psxFilterPos[filter]
            let f1 = psxFilterNeg[filter]
            let flags = b[off + 1]
            if flags == 7 { break }
            for i in 0..<28 {
                let byte = b[off + 2 + i / 2]
                var nib = Int((i & 1) == 0 ? (byte & 0x0F) : (byte >> 4))
                if nib >= 8 { nib -= 16 }
                let sample = max(-32_768, min(32_767, ((nib << 12) >> shift) + ((s1 * f0 + s2 * f1 + 32) >> 6)))
                s2 = s1
                s1 = sample
                out.append(Int16(sample))
            }
            off += 16
        }
        return out
    }

    public static func decodeADPCMXA(_ data: Data) -> [Int16] {
        let b = [UInt8](data)
        var s1 = 0
        var s2 = 0
        var out: [Int16] = []
        var off = 0
        while off + 128 <= b.count {
            for blk in 0..<4 {
                let param = b[off + 4 + blk]
                let shift = min(12, Int(param & 0x0F))
                let filter = min(3, Int((param >> 4) & 0x03))
                let f0 = psxFilterPos[filter]
                let f1 = psxFilterNeg[filter]
                for i in 0..<28 {
                    let byte = b[off + 16 + i * 4 + blk]
                    for half in 0..<2 {
                        var nib = Int(half == 0 ? (byte & 0x0F) : (byte >> 4))
                        if nib >= 8 { nib -= 16 }
                        let s = max(-32_768, min(32_767, ((nib << 12) >> shift) + ((s1 * f0 + s2 * f1 + 32) >> 6)))
                        s2 = s1
                        s1 = s
                        out.append(Int16(s))
                    }
                }
            }
            off += 128
        }
        return out
    }

    public static func decodeADPCMCT(_ data: Data) -> [Int16] {
        var pred = 0
        var shift = 0
        var out: [Int16] = []
        for byte in data {
            for nib in [Int(byte >> 4), Int(byte & 0x0F)] {
                let sign = (nib & 8) != 0
                let delta = nib & 7
                let diff = ((delta * 2 + 1) * (1 << shift)) >> 1
                pred = max(-32_768, min(32_767, pred + (sign ? -diff : diff)))
                if delta == 0 { shift = max(0, shift - 1) }
                else if delta >= 5 { shift = min(8, shift + 1) }
                out.append(Int16(pred))
            }
        }
        return out
    }

    public static func decodeADPCMSBPro(_ data: Data, bits: Int) -> [Int16] {
        guard !data.isEmpty else { return [] }
        var pred = Int(data[0])
        var shift = 0
        var out: [Int16] = [Int16((pred - 128) << 8)]
        let maxShift = (bits == 4) ? 3 : ((bits == 3) ? 4 : 5)
        let limit = (1 << (bits - 1)) - 1
        func step(_ code: Int) {
            let sign = (code & (1 << (bits - 1))) != 0
            let mag = code & limit
            pred = max(0, min(255, pred + (sign ? -(mag << shift) : (mag << shift))))
            if mag >= limit { shift = min(maxShift, shift + 1) }
            else if mag == 0 { shift = max(0, shift - 1) }
            out.append(Int16((pred - 128) << 8))
        }
        for byte in data.dropFirst() {
            if bits == 4 {
                step(Int(byte >> 4))
                step(Int(byte & 0x0F))
            } else if bits == 3 {
                step(Int((byte >> 5) & 7))
                step(Int((byte >> 2) & 7))
                step(Int((byte & 3) << 1))
            } else {
                step(Int((byte >> 6) & 3))
                step(Int((byte >> 4) & 3))
                step(Int((byte >> 2) & 3))
                step(Int(byte & 3))
            }
        }
        return out
    }

    public static func decodeADPCMZork(_ data: Data) -> [Int16] {
        var pred = 0
        var idx = 0
        var out: [Int16] = []
        for byte in data {
            let nib = Int(byte & 0x0F)
            out.append(imaStepDecode(nib, predictor: &pred, stepIndex: &idx))
        }
        return out
    }


    private static func rgbToYUV(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (y: UInt8, u: UInt8, v: UInt8) {
        let rf = Double(r); let gf = Double(g); let bf = Double(b)
        let y = clampU8(Int((0.257 * rf + 0.504 * gf + 0.098 * bf + 16.0).rounded()))
        let u = clampU8(Int((-0.148 * rf - 0.291 * gf + 0.439 * bf + 128.0).rounded()))
        let v = clampU8(Int((0.439 * rf - 0.368 * gf - 0.071 * bf + 128.0).rounded()))
        return (y, u, v)
    }

    private static func yuvToBGRA(_ y: UInt8, _ u: UInt8, _ v: UInt8) -> (UInt8, UInt8, UInt8, UInt8) {
        let yf = Double(y) - 16.0
        let uf = Double(u) - 128.0
        let vf = Double(v) - 128.0
        let r = clampU8(Int((1.164 * yf + 1.596 * vf).rounded()))
        let g = clampU8(Int((1.164 * yf - 0.392 * uf - 0.813 * vf).rounded()))
        let b = clampU8(Int((1.164 * yf + 2.017 * uf).rounded()))
        return (b, g, r, 255)
    }

    private static func decodeV210Words(_ data: Data, width: Int, height: Int, bigEndian: Bool) throws -> [UInt8] {
        let b = [UInt8](data)
        let blocksPerRow = (width + 5) / 6
        let strideBytes = ((blocksPerRow * 16) + 127) & ~127
        let minRowBytes = blocksPerRow * 16
        let rowStride = (b.count >= strideBytes * height) ? strideBytes : minRowBytes
        guard b.count >= rowStride * height else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let rowBase = y * rowStride
            for blk in 0..<blocksPerRow {
                let off = rowBase + blk * 16
                let words: [UInt32] = (0..<4).map { wi in
                    bigEndian
                        ? V18FormatsAndContainers.u32BE(b, off + wi * 4)
                        : V18FormatsAndContainers.u32LE(b, off + wi * 4)
                }
                let comp = V12CodecsAndFormats.unpackV210Block(words)
                let pairs: [(Int, Int, Int, Int)] = [
                    (0, 1, 0, 2), (1, 3, 0, 2),
                    (2, 5, 4, 6), (3, 7, 4, 6),
                    (4, 9, 8, 10), (5, 11, 8, 10),
                ]
                for (dx, yi, ui, vi) in pairs {
                    let x = blk * 6 + dx
                    guard x < width else { break }
                    let c = yuvToBGRA(UInt8(comp[yi] >> 2), UInt8(comp[ui] >> 2), UInt8(comp[vi] >> 2))
                    let p = (y * width + x) * 4
                    bgra[p] = c.0; bgra[p + 1] = c.1; bgra[p + 2] = c.2; bgra[p + 3] = 255
                }
            }
        }
        return bgra
    }

    public static func decodeV210X(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        try decodeV210Words(data, width: width, height: height, bigEndian: true)
    }

    public static func decode012V(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        try decodeV210Words(data, width: width, height: height, bigEndian: false)
    }

    public static func encodeBitpacked(bgra: [UInt8], width: Int, height: Int) -> Data {
        let pairs = (width + 1) / 2
        var out = Data(capacity: pairs * height * 5)
        for y in 0..<height {
            for p in 0..<pairs {
                let x0 = p * 2
                let x1 = min(width - 1, x0 + 1)
                let i0 = (y * width + x0) * 4
                let i1 = (y * width + x1) * 4
                let yuv0 = rgbToYUV(bgra[i0 + 2], bgra[i0 + 1], bgra[i0])
                let yuv1 = rgbToYUV(bgra[i1 + 2], bgra[i1 + 1], bgra[i1])
                let u10 = UInt64((Int(yuv0.u) + Int(yuv1.u)) << 1)
                let y0_10 = UInt64(yuv0.y) << 2
                let v10 = UInt64((Int(yuv0.v) + Int(yuv1.v)) << 1)
                let y1_10 = UInt64(yuv1.y) << 2
                let bits = (u10 << 30) | (y0_10 << 20) | (v10 << 10) | y1_10
                out.append(UInt8((bits >> 32) & 0xFF))
                out.append(UInt8((bits >> 24) & 0xFF))
                out.append(UInt8((bits >> 16) & 0xFF))
                out.append(UInt8((bits >> 8) & 0xFF))
                out.append(UInt8(bits & 0xFF))
            }
        }
        return out
    }

    public static func decodeBitpacked(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let pairs = (width + 1) / 2
        let b = [UInt8](data)
        guard b.count >= pairs * height * 5 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in 0..<height {
            for p in 0..<pairs {
                let bits: UInt64 =
                    (UInt64(b[off]) << 32) | (UInt64(b[off + 1]) << 24)
                    | (UInt64(b[off + 2]) << 16) | (UInt64(b[off + 3]) << 8) | UInt64(b[off + 4])
                off += 5
                let u = UInt8((bits >> 32) & 0xFF)
                let y0 = UInt8((bits >> 22) & 0xFF)
                let v = UInt8((bits >> 12) & 0xFF)
                let y1 = UInt8((bits >> 2) & 0xFF)
                let c0 = yuvToBGRA(y0, u, v)
                let x0 = p * 2
                let i0 = (y * width + x0) * 4
                bgra[i0] = c0.0; bgra[i0 + 1] = c0.1; bgra[i0 + 2] = c0.2; bgra[i0 + 3] = 255
                if x0 + 1 < width {
                    let c1 = yuvToBGRA(y1, u, v)
                    let i1 = (y * width + x0 + 1) * 4
                    bgra[i1] = c1.0; bgra[i1 + 1] = c1.1; bgra[i1 + 2] = c1.2; bgra[i1 + 3] = 255
                }
            }
        }
        return bgra
    }

    public static func encodeAVRP(bgra: [UInt8], width: Int, height: Int) -> Data {
        var out = Data(capacity: width * height * 8)
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in 0..<width {
                let i = (y * width + x) * 4
                for ch in 0..<4 {
                    let v16 = UInt16(bgra[i + ch]) << 8
                    V18FormatsAndContainers.appendLE(&out, v16)
                }
            }
        }
        return out
    }

    public static func decodeAVRP(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        guard b.count >= width * height * 8 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in 0..<width {
                let i = (y * width + x) * 4
                bgra[i + 0] = b[off + 1]
                bgra[i + 1] = b[off + 3]
                bgra[i + 2] = b[off + 5]
                bgra[i + 3] = b[off + 7]
                off += 8
            }
        }
        return bgra
    }

    public static func encodeAVUI(bgra: [UInt8], width: Int, height: Int) -> Data {
        var out = Data(capacity: width * height * 2)
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 2) {
                let i0 = (y * width + x) * 4
                let i1 = (y * width + min(width - 1, x + 1)) * 4
                let a = rgbToYUV(bgra[i0 + 2], bgra[i0 + 1], bgra[i0])
                let c = rgbToYUV(bgra[i1 + 2], bgra[i1 + 1], bgra[i1])
                out.append(UInt8((Int(a.u) + Int(c.u)) >> 1))
                out.append(a.y)
                out.append(UInt8((Int(a.v) + Int(c.v)) >> 1))
                out.append(c.y)
            }
        }
        return out
    }

    public static func decodeAVUI(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        guard b.count >= width * height * 2 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 2) {
                let u = b[off]; let y0 = b[off + 1]; let v = b[off + 2]; let y1 = b[off + 3]
                off += 4
                let p0 = yuvToBGRA(y0, u, v)
                let i0 = (y * width + x) * 4
                bgra[i0] = p0.0; bgra[i0 + 1] = p0.1; bgra[i0 + 2] = p0.2
                if x + 1 < width {
                    let p1 = yuvToBGRA(y1, u, v)
                    let i1 = (y * width + x + 1) * 4
                    bgra[i1] = p1.0; bgra[i1 + 1] = p1.1; bgra[i1 + 2] = p1.2
                }
            }
        }
        return bgra
    }

    public static func encodeY41P(bgra: [UInt8], width: Int, height: Int) -> Data {
        var out = Data(capacity: (width / 8) * 12 * height)
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in stride(from: 0, to: width, by: 8) {
                var ys = [UInt8](repeating: 16, count: 8)
                var us = [Int](repeating: 0, count: 2)
                var vs = [Int](repeating: 0, count: 2)
                for k in 0..<8 {
                    let px = min(width - 1, x + k)
                    let i = (y * width + px) * 4
                    let yuv = rgbToYUV(bgra[i + 2], bgra[i + 1], bgra[i])
                    ys[k] = yuv.y
                    us[k / 4] += Int(yuv.u)
                    vs[k / 4] += Int(yuv.v)
                }
                let u0 = UInt8(us[0] / 4); let v0 = UInt8(vs[0] / 4)
                let u4 = UInt8(us[1] / 4); let v4 = UInt8(vs[1] / 4)
                out.append(contentsOf: [u0, ys[0], v0, ys[1], u4, ys[2], v4, ys[3], ys[4], ys[5], ys[6], ys[7]])
            }
        }
        return out
    }

    public static func decodeY41P(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        let groups = (width + 7) / 8
        guard b.count >= groups * 12 * height else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in stride(from: height - 1, through: 0, by: -1) {
            for g in 0..<groups {
                let u0 = b[off + 0]; let y0 = b[off + 1]; let v0 = b[off + 2]; let y1 = b[off + 3]
                let u4 = b[off + 4]; let y2 = b[off + 5]; let v4 = b[off + 6]; let y3 = b[off + 7]
                let ys = [y0, y1, y2, y3, b[off + 8], b[off + 9], b[off + 10], b[off + 11]]
                off += 12
                for k in 0..<8 {
                    let x = g * 8 + k
                    guard x < width else { break }
                    let c = yuvToBGRA(ys[k], k < 4 ? u0 : u4, k < 4 ? v0 : v4)
                    let i = (y * width + x) * 4
                    bgra[i] = c.0; bgra[i + 1] = c.1; bgra[i + 2] = c.2
                }
            }
        }
        return bgra
    }

    public static func encodeYUV4(bgra: [UInt8], width: Int, height: Int) -> Data {
        let bw = (width + 1) / 2
        let bh = (height + 1) / 2
        var out = Data(capacity: bw * bh * 6)
        for by in 0..<bh {
            let y0 = by * 2
            let y1 = min(height - 1, y0 + 1)
            for bx in 0..<bw {
                let x0 = bx * 2
                let x1 = min(width - 1, x0 + 1)
                let p00 = (y0 * width + x0) * 4
                let p01 = (y0 * width + x1) * 4
                let p10 = (y1 * width + x0) * 4
                let p11 = (y1 * width + x1) * 4
                let a = rgbToYUV(bgra[p00 + 2], bgra[p00 + 1], bgra[p00])
                let b = rgbToYUV(bgra[p01 + 2], bgra[p01 + 1], bgra[p01])
                let c = rgbToYUV(bgra[p10 + 2], bgra[p10 + 1], bgra[p10])
                let d = rgbToYUV(bgra[p11 + 2], bgra[p11 + 1], bgra[p11])
                let u = UInt8((Int(a.u) + Int(b.u) + Int(c.u) + Int(d.u)) / 4) ^ 0x80
                let v = UInt8((Int(a.v) + Int(b.v) + Int(c.v) + Int(d.v)) / 4) ^ 0x80
                out.append(contentsOf: [u, v, a.y, b.y, c.y, d.y])
            }
        }
        return out
    }

    public static func decodeYUV4(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let bw = (width + 1) / 2
        let bh = (height + 1) / 2
        let b = [UInt8](data)
        guard b.count >= bw * bh * 6 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for by in 0..<bh {
            let y0 = by * 2
            let y1 = y0 + 1
            for bx in 0..<bw {
                let u = b[off] ^ 0x80
                let v = b[off + 1] ^ 0x80
                let ys = [b[off + 2], b[off + 3], b[off + 4], b[off + 5]]
                off += 6
                let coords = [(bx * 2, y0), (bx * 2 + 1, y0), (bx * 2, y1), (bx * 2 + 1, y1)]
                for (k, (px, py)) in coords.enumerated() where px < width && py < height {
                    let c = yuvToBGRA(ys[k], u, v)
                    let i = (py * width + px) * 4
                    bgra[i] = c.0; bgra[i + 1] = c.1; bgra[i + 2] = c.2
                }
            }
        }
        return bgra
    }

    public static func decodeTargaY216(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        guard b.count >= width * height * 4 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 2) {
                let u = b[off + 1]; let y0 = b[off + 3]; let v = b[off + 5]; let y1 = b[off + 7]
                off += 8
                let c0 = yuvToBGRA(y0, u, v)
                let i0 = (y * width + x) * 4
                bgra[i0] = c0.0; bgra[i0 + 1] = c0.1; bgra[i0 + 2] = c0.2
                if x + 1 < width {
                    let c1 = yuvToBGRA(y1, u, v)
                    let i1 = (y * width + x + 1) * 4
                    bgra[i1] = c1.0; bgra[i1 + 1] = c1.1; bgra[i1 + 2] = c1.2
                }
            }
        }
        return bgra
    }

    public static func decodeFRWU(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        try decodeAVUI(data, width: width, height: height)
    }

    public static func decodeM101(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        guard b.count >= width * height * 2 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 2) {
                let y0 = b[off]; let u = b[off + 1]; let y1 = b[off + 2]; let v = b[off + 3]
                off += 4
                let c0 = yuvToBGRA(y0, u, v)
                let i0 = (y * width + x) * 4
                bgra[i0] = c0.0; bgra[i0 + 1] = c0.1; bgra[i0 + 2] = c0.2
                if x + 1 < width {
                    let c1 = yuvToBGRA(y1, u, v)
                    let i1 = (y * width + x + 1) * 4
                    bgra[i1] = c1.0; bgra[i1 + 1] = c1.1; bgra[i1 + 2] = c1.2
                }
            }
        }
        return bgra
    }

    private static let auraDeltaTable: [Int8] = [0, 1, 2, 3, 6, 10, 15, 21, -28, -21, -15, -10, -6, -3, -2, -1]

    public static func decodeAura(_ data: Data, width: Int, height: Int, isAura2: Bool) throws -> [UInt8] {
        let b = [UInt8](data)
        let rowBytes = width * (isAura2 ? 1 : 1)
        guard b.count >= rowBytes * height else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in 0..<height {
            var curY: UInt8 = 0
            var curU: UInt8 = 128
            var curV: UInt8 = 128
            var x = 0
            while x < width && off + 1 < b.count {
                if x == 0 {
                    curU = b[off] &+ (isAura2 ? 0x80 : 0)
                    curY = b[off + 1]
                    off += 2
                } else {
                    let v0 = b[off]; let v1 = b[off + 1]; off += 2
                    curU = UInt8(truncatingIfNeeded: Int(curU) + Int(auraDeltaTable[Int(v0 & 0x0F)]))
                    curY = UInt8(truncatingIfNeeded: Int(curY) + Int(auraDeltaTable[Int(v0 >> 4)]))
                    curV = UInt8(truncatingIfNeeded: Int(curV) + Int(auraDeltaTable[Int(v1 & 0x0F)]))
                    let c0 = yuvToBGRA(curY, curU, curV)
                    let i0 = (y * width + x) * 4
                    bgra[i0] = c0.0; bgra[i0 + 1] = c0.1; bgra[i0 + 2] = c0.2
                    curY = UInt8(truncatingIfNeeded: Int(curY) + Int(auraDeltaTable[Int(v1 >> 4)]))
                }
                let c = yuvToBGRA(curY, curU, curV)
                let idx = (y * width + min(width - 1, x)) * 4
                bgra[idx] = c.0; bgra[idx + 1] = c.1; bgra[idx + 2] = c.2
                x += 2
            }
        }
        return bgra
    }

    public static func decodeCYUV(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        guard b.count >= 48 else { throw FFmpegError.incompletePixelData }
        let yTab = b[0..<16].map { Int(Int8(bitPattern: $0)) }
        let uTab = b[16..<32].map { Int(Int8(bitPattern: $0)) }
        let vTab = b[32..<48].map { Int(Int8(bitPattern: $0)) }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 48
        for row in 0..<height {
            guard off + 3 <= b.count else { break }
            var curU = Int(b[off] & 0xF0); var curY = Int(b[off] & 0x0F) << 4
            var curV = Int(b[off + 1] & 0xF0)
            off += 3
            for x in 0..<width {
                if (x & 3) != 0 && off < b.count {
                    curY = (curY + yTab[Int(b[off] & 0x0F)]) & 0xFF
                    curU = (curU + uTab[Int(b[off] >> 4)]) & 0xFF
                    curV = (curV + vTab[Int(b[off] & 0x0F)]) & 0xFF
                    off += 1
                }
                let c = yuvToBGRA(UInt8(curY), UInt8((curU + 128) & 0xFF), UInt8((curV + 128) & 0xFF))
                let i = (row * width + x) * 4
                bgra[i] = c.0; bgra[i + 1] = c.1; bgra[i + 2] = c.2
            }
        }
        return bgra
    }

    public static func encodeVBN(bgra: [UInt8], width: Int, height: Int) -> Data {
        let pixelBytes = width * height * 4
        var out = Data(capacity: 192 + pixelBytes)
        V18FormatsAndContainers.appendLE(&out, UInt32(0x900D_F11E))
        V18FormatsAndContainers.appendLE(&out, UInt32(3))
        V18FormatsAndContainers.appendLE(&out, UInt32(4))
        V18FormatsAndContainers.appendLE(&out, UInt32(width))
        V18FormatsAndContainers.appendLE(&out, UInt32(height))
        V18FormatsAndContainers.appendLE(&out, UInt32(4))
        V18FormatsAndContainers.appendLE(&out, UInt32(0))
        V18FormatsAndContainers.appendLE(&out, UInt32(5))
        V18FormatsAndContainers.appendLE(&out, UInt32(0))
        V18FormatsAndContainers.appendLE(&out, UInt32(pixelBytes))
        out.append(Data(count: 64 - out.count))
        V18FormatsAndContainers.appendLE(&out, UInt32(pixelBytes))
        out.append(Data(count: 192 - out.count))
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in 0..<width {
                let i = y * width + x
                out.append(bgra[i * 4 + 2])
                out.append(bgra[i * 4 + 1])
                out.append(bgra[i * 4 + 0])
                out.append(bgra[i * 4 + 3])
            }
        }
        return out
    }

    public static func decodeVBN(_ data: Data) throws -> (bgra: [UInt8], width: Int, height: Int) {
        let b = [UInt8](data)
        let hdrSize = 192
        guard b.count >= hdrSize, V18FormatsAndContainers.u32LE(b, 0) == 0x900D_F11E else {
            throw FFmpegError.mediaFailure("Invalid VBN magic")
        }
        let w = Int(V18FormatsAndContainers.u32LE(b, 12))
        let h = Int(V18FormatsAndContainers.u32LE(b, 16))
        let comps = max(1, Int(V18FormatsAndContainers.u32LE(b, 20)))
        let fmt = Int(V18FormatsAndContainers.u32LE(b, 24))
        guard fmt == 0, w > 0, h > 0, hdrSize + w * h * comps <= b.count else {
            throw FFmpegError.unsupportedCodec("Unsupported VBN format \(fmt) (raw uncompressed supported)")
        }
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        for srcY in 0..<h {
            let dstY = h - 1 - srcY
            for x in 0..<w {
                let o = hdrSize + (srcY * w + x) * comps
                let d = (dstY * w + x) * 4
                if comps >= 3 {
                    bgra[d + 0] = b[o + 2]
                    bgra[d + 1] = b[o + 1]
                    bgra[d + 2] = b[o + 0]
                    bgra[d + 3] = comps >= 4 ? b[o + 3] : 255
                } else {
                    bgra[d + 0] = b[o]; bgra[d + 1] = b[o]; bgra[d + 2] = b[o]
                }
            }
        }
        return (bgra, w, h)
    }

    public static func encodeXFace(bgra: [UInt8], width: Int, height: Int) -> Data {
        var bits = [UInt8](repeating: 0, count: 288)
        for y in 0..<48 {
            let sy = min(height - 1, y * height / 48)
            for x in 0..<48 {
                let sx = min(width - 1, x * width / 48)
                let p = (sy * width + sx) * 4
                let luma = (Int(bgra[p + 2]) + Int(bgra[p + 1]) + Int(bgra[p])) / 3
                if luma < 128 {
                    let idx = y * 48 + x
                    bits[idx >> 3] |= (1 << (7 - (idx & 7)))
                }
            }
        }
        var ascii = [UInt8]()
        ascii.reserveCapacity(360)
        for byte in bits {
            ascii.append(UInt8(33 + Int(byte) / 94))
            ascii.append(UInt8(33 + Int(byte) % 94))
        }
        return Data(ascii)
    }

    public static func decodeXFace(_ data: Data) -> (bgra: [UInt8], width: Int, height: Int) {
        let filtered = data.filter { $0 >= 33 && $0 <= 126 }
        var bits = [UInt8](repeating: 0, count: 288)
        var i = 0
        while i * 2 + 1 < filtered.count && i < 288 {
            let v = Int(filtered[i * 2] - 33) * 94 + Int(filtered[i * 2 + 1] - 33)
            bits[i] = UInt8(clamping: v)
            i += 1
        }
        var bgra = [UInt8](repeating: 255, count: 48 * 48 * 4)
        for y in 0..<48 {
            for x in 0..<48 {
                let idx = y * 48 + x
                let black = (bits[idx >> 3] & (1 << (7 - (idx & 7)))) != 0
                let v: UInt8 = black ? 0 : 255
                let p = idx * 4
                bgra[p] = v; bgra[p + 1] = v; bgra[p + 2] = v; bgra[p + 3] = 255
            }
        }
        return (bgra, 48, 48)
    }


    public static func encodeZMBVKeyframe(bgra: [UInt8], width: Int, height: Int) throws -> Data {
        let compressed = try zlibCompress(Data(bgra))
        var out = Data(capacity: 7 + compressed.count)
        out.append(contentsOf: [0x01, 0x00, 0x01, 0x01, 0x08, 0x10, 0x10])
        out.append(compressed)
        return out
    }

    public static func decodeZMBVKeyframe(_ packet: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](packet)
        guard b.count >= 7, (b[0] & 0x01) != 0 else {
            throw FFmpegError.mediaFailure("Invalid ZMBV keyframe header")
        }
        let comp = b[3]
        let fmt = b[4]
        let bpp = (fmt == 8) ? 4 : ((fmt == 6) ? 3 : 1)
        let raw = (comp == 1) ? try zlibDecompress(Data(b[7...]), expectedSize: width * height * bpp) : Data(b[7...])
        let rb = [UInt8](raw)
        if bpp == 4 {
            var out = Array(rb.prefix(width * height * 4))
            if stride(from: 3, to: out.count, by: 4).allSatisfy({ out[$0] == 0 }) {
                for i in stride(from: 3, to: out.count, by: 4) { out[i] = 255 }
            }
            return out
        }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<min(width * height, rb.count / max(1, bpp)) {
            if bpp == 3 {
                bgra[i * 4 + 0] = rb[i * 3 + 0]
                bgra[i * 4 + 1] = rb[i * 3 + 1]
                bgra[i * 4 + 2] = rb[i * 3 + 2]
            } else {
                let g = rb[i]
                bgra[i * 4 + 0] = g; bgra[i * 4 + 1] = g; bgra[i * 4 + 2] = g
            }
        }
        return bgra
    }

    public static func encodeFlashSV(bgra: [UInt8], width: Int, height: Int, blockSize: Int = 16) throws -> Data {
        let bs = max(16, min(256, (blockSize / 16) * 16))
        var out = Data()
        let bwCode = UInt32((bs / 16) - 1) & 0x0F
        let bhCode = bwCode
        let hdr: UInt32 = (bwCode << 28) | (UInt32(width & 0xFFF) << 16) | (bhCode << 12) | UInt32(height & 0xFFF)
        V18FormatsAndContainers.appendBE(&out, hdr)

        let cols = (width + bs - 1) / bs
        let rows = (height + bs - 1) / bs
        for tr in 0..<rows {
            let tileBottomY = height - 1 - tr * bs
            let tileH = min(bs, tileBottomY + 1)
            for tc in 0..<cols {
                let tileX = tc * bs
                let tileW = min(bs, width - tileX)
                var raw = Data(capacity: tileW * tileH * 3)
                for dy in 0..<tileH {
                    let y = tileBottomY - dy
                    for dx in 0..<tileW {
                        let p = (y * width + (tileX + dx)) * 4
                        raw.append(bgra[p + 0])
                        raw.append(bgra[p + 1])
                        raw.append(bgra[p + 2])
                    }
                }
                let z = try zlibCompress(raw)
                V18FormatsAndContainers.appendBE(&out, UInt16(z.count))
                out.append(z)
            }
        }
        return out
    }

    public static func decodeFlashSV(_ packet: Data) throws -> (bgra: [UInt8], width: Int, height: Int) {
        let b = [UInt8](packet)
        guard b.count >= 4 else { throw FFmpegError.mediaFailure("Truncated FlashSV packet") }
        let hdr = V18FormatsAndContainers.u32BE(b, 0)
        let bw = (Int((hdr >> 28) & 0x0F) + 1) * 16
        let width = Int((hdr >> 16) & 0xFFF)
        let bh = (Int((hdr >> 12) & 0x0F) + 1) * 16
        let height = Int(hdr & 0xFFF)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        let cols = (width + bw - 1) / bw
        let rows = (height + bh - 1) / bh
        var off = 4
        for tr in 0..<rows {
            let tileBottomY = height - 1 - tr * bh
            let tileH = min(bh, tileBottomY + 1)
            for tc in 0..<cols {
                guard off + 2 <= b.count else { break }
                let sz = Int(V18FormatsAndContainers.u16BE(b, off))
                off += 2
                guard off + sz <= b.count else { break }
                if sz > 0 {
                    let tileX = tc * bw
                    let tileW = min(bw, width - tileX)
                    let raw = try zlibDecompress(Data(b[off..<(off + sz)]), expectedSize: tileW * tileH * 3)
                    let rb = [UInt8](raw)
                    var ri = 0
                    for dy in 0..<tileH {
                        let y = tileBottomY - dy
                        for dx in 0..<tileW {
                            guard ri + 2 < rb.count else { break }
                            let p = (y * width + (tileX + dx)) * 4
                            bgra[p + 0] = rb[ri]
                            bgra[p + 1] = rb[ri + 1]
                            bgra[p + 2] = rb[ri + 2]
                            bgra[p + 3] = 255
                            ri += 3
                        }
                    }
                }
                off += sz
            }
        }
        return (bgra, width, height)
    }

    public static func encodeMSRLE8(indices: [UInt8], width: Int, height: Int) -> Data {
        var out = Data()
        for y in stride(from: height - 1, through: 0, by: -1) {
            var x = 0
            while x < width {
                let val = indices[y * width + x]
                var run = 1
                while x + run < width && run < 255 && indices[y * width + x + run] == val {
                    run += 1
                }
                out.append(UInt8(run))
                out.append(val)
                x += run
            }
            out.append(contentsOf: [0x00, 0x00])
        }
        out.append(contentsOf: [0x00, 0x01])
        return out
    }

    public static func decodeMSRLE8(_ data: Data, width: Int, height: Int) -> [UInt8] {
        let b = [UInt8](data)
        var out = [UInt8](repeating: 0, count: width * height)
        var x = 0
        var y = height - 1
        var off = 0
        while off + 1 < b.count && y >= 0 {
            let count = Int(b[off])
            let val = b[off + 1]
            off += 2
            if count > 0 {
                for _ in 0..<count where x < width {
                    out[y * width + x] = val
                    x += 1
                }
            } else {
                switch val {
                case 0:
                    x = 0; y -= 1
                case 1:
                    return out
                case 2:
                    guard off + 1 < b.count else { return out }
                    x += Int(b[off]); y -= Int(b[off + 1]); off += 2
                default:
                    let n = Int(val)
                    for i in 0..<n where off + i < b.count && x < width {
                        out[y * width + x] = b[off + i]
                        x += 1
                    }
                    off += n + (n & 1)
                }
            }
        }
        return out
    }

    public static func encodeSMC(indices: [UInt8], width: Int, height: Int) -> Data {
        var payload = Data()
        let bw = (width + 3) / 4
        let bh = (height + 3) / 4
        for by in 0..<bh {
            for bx in 0..<bw {
                var block = [UInt8](repeating: 0, count: 16)
                for dy in 0..<4 {
                    let y = min(height - 1, by * 4 + dy)
                    for dx in 0..<4 {
                        let x = min(width - 1, bx * 4 + dx)
                        block[dy * 4 + dx] = indices[y * width + x]
                    }
                }
                if block.allSatisfy({ $0 == block[0] }) {
                    payload.append(0x60)
                    payload.append(block[0])
                } else {
                    payload.append(0xE0)
                    payload.append(contentsOf: block)
                }
            }
        }
        let totalLen = 4 + payload.count
        var out = Data(capacity: totalLen)
        out.append(0)
        out.append(UInt8((totalLen >> 16) & 0xFF))
        out.append(UInt8((totalLen >> 8) & 0xFF))
        out.append(UInt8(totalLen & 0xFF))
        out.append(payload)
        return out
    }

    public static func decodeSMC(_ data: Data, width: Int, height: Int) -> [UInt8] {
        let b = [UInt8](data)
        var out = [UInt8](repeating: 0, count: width * height)
        guard b.count >= 4 else { return out }
        let bw = (width + 3) / 4
        let totalBlocks = bw * ((height + 3) / 4)
        var off = 4
        var blkIdx = 0
        func writeBlock(_ idx: Int, _ pixels: [UInt8]) {
            let bx = (idx % bw) * 4
            let by = (idx / bw) * 4
            for dy in 0..<4 where by + dy < height {
                for dx in 0..<4 where bx + dx < width {
                    out[(by + dy) * width + (bx + dx)] = pixels[dy * 4 + dx]
                }
            }
        }
        while off < b.count && blkIdx < totalBlocks {
            let op = b[off]; off += 1
            let n = Int(op & 0x0F) + 1
            switch op & 0xF0 {
            case 0x00: blkIdx += n
            case 0x60:
                guard off < b.count else { return out }
                let c = b[off]; off += 1
                let px = [UInt8](repeating: c, count: 16)
                for _ in 0..<n where blkIdx < totalBlocks { writeBlock(blkIdx, px); blkIdx += 1 }
            case 0xE0:
                for _ in 0..<n where blkIdx < totalBlocks && off + 16 <= b.count {
                    writeBlock(blkIdx, Array(b[off..<(off + 16)]))
                    off += 16
                    blkIdx += 1
                }
            default: return out
            }
        }
        return out
    }

    public static func encodeRPZA(bgra: [UInt8], width: Int, height: Int) -> Data {
        var payload = Data()
        let bw = (width + 3) / 4
        let bh = (height + 3) / 4
        for by in 0..<bh {
            for bx in 0..<bw {
                var rgb555 = [UInt16](repeating: 0, count: 16)
                for dy in 0..<4 {
                    let y = min(height - 1, by * 4 + dy)
                    for dx in 0..<4 {
                        let x = min(width - 1, bx * 4 + dx)
                        let p = (y * width + x) * 4
                        let r5 = UInt16(bgra[p + 2] >> 3)
                        let g5 = UInt16(bgra[p + 1] >> 3)
                        let b5 = UInt16(bgra[p + 0] >> 3)
                        rgb555[dy * 4 + dx] = (r5 << 10) | (g5 << 5) | b5
                    }
                }
                if rgb555.allSatisfy({ $0 == rgb555[0] }) {
                    payload.append(0xA0)
                    V18FormatsAndContainers.appendBE(&payload, rgb555[0])
                } else {
                    for c in rgb555 { V18FormatsAndContainers.appendBE(&payload, c) }
                }
            }
        }
        let total = 4 + payload.count
        var out = Data(capacity: total)
        out.append(0xE1)
        out.append(UInt8((total >> 16) & 0xFF))
        out.append(UInt8((total >> 8) & 0xFF))
        out.append(UInt8(total & 0xFF))
        out.append(payload)
        return out
    }

    public static func decodeRPZA(_ data: Data, width: Int, height: Int) -> [UInt8] {
        let b = [UInt8](data)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        guard b.count >= 4, b[0] == 0xE1 else { return bgra }
        let bw = (width + 3) / 4
        let totalBlocks = bw * ((height + 3) / 4)
        var off = 4
        var blkIdx = 0
        func putPixel(_ px: Int, _ py: Int, _ c15: UInt16) {
            guard px < width && py < height else { return }
            let i = (py * width + px) * 4
            let r5 = UInt8((c15 >> 10) & 0x1F)
            let g5 = UInt8((c15 >> 5) & 0x1F)
            let b5 = UInt8(c15 & 0x1F)
            bgra[i + 0] = (b5 << 3) | (b5 >> 2)
            bgra[i + 1] = (g5 << 3) | (g5 >> 2)
            bgra[i + 2] = (r5 << 3) | (r5 >> 2)
            bgra[i + 3] = 255
        }
        while off < b.count && blkIdx < totalBlocks {
            let op = b[off]
            if (op & 0x80) == 0 {
                guard off + 32 <= b.count else { break }
                let bx = (blkIdx % bw) * 4; let by = (blkIdx / bw) * 4
                for i in 0..<16 {
                    putPixel(bx + (i & 3), by + (i >> 2), V18FormatsAndContainers.u16BE(b, off + i * 2))
                }
                off += 32; blkIdx += 1
            } else {
                off += 1
                let n = Int(op & 0x1F) + 1
                switch op & 0xE0 {
                case 0x80: blkIdx += n
                case 0xA0:
                    guard off + 2 <= b.count else { return bgra }
                    let c = V18FormatsAndContainers.u16BE(b, off); off += 2
                    for _ in 0..<n where blkIdx < totalBlocks {
                        let bx = (blkIdx % bw) * 4; let by = (blkIdx / bw) * 4
                        for i in 0..<16 { putPixel(bx + (i & 3), by + (i >> 2), c) }
                        blkIdx += 1
                    }
                default: return bgra
                }
            }
        }
        return bgra
    }

    public static func decodeSGIRLE8(_ data: Data, width: Int, height: Int) -> [UInt8] {
        let b = [UInt8](data)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var outIdx = 0
        var off = 0
        while off < b.count && outIdx < width * height {
            let run = b[off]; off += 1
            let count = Int(run & 0x7F)
            if count == 0 { continue }
            if (run & 0x80) != 0 {
                for _ in 0..<count where off < b.count && outIdx < width * height {
                    let g = b[off]; off += 1
                    bgra[outIdx * 4] = g; bgra[outIdx * 4 + 1] = g; bgra[outIdx * 4 + 2] = g
                    outIdx += 1
                }
            } else {
                guard off < b.count else { break }
                let g = b[off]; off += 1
                for _ in 0..<count where outIdx < width * height {
                    bgra[outIdx * 4] = g; bgra[outIdx * 4 + 1] = g; bgra[outIdx * 4 + 2] = g
                    outIdx += 1
                }
            }
        }
        return bgra
    }

    public static func decodeAASC(_ data: Data, width: Int, height: Int) -> [UInt8] {
        let b = [UInt8](data)
        guard b.count >= 4 else { return [UInt8](repeating: 255, count: width * height * 4) }
        let indices = decodeMSRLE8(Data(b.dropFirst(4)), width: width, height: height)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<min(indices.count, width * height) {
            let g = indices[i]
            bgra[i * 4] = g; bgra[i * 4 + 1] = g; bgra[i * 4 + 2] = g
        }
        return bgra
    }

    public static func decode8BPS(_ data: Data, width: Int, height: Int, planes: Int = 3) throws -> [UInt8] {
        let b = [UInt8](data)
        let rowTableBytes = planes * height * 2
        guard b.count >= rowTableBytes else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = rowTableBytes
        let chMap = [2, 1, 0, 3]
        for p in 0..<min(4, planes) {
            for y in 0..<height {
                let rowLen = Int(V18FormatsAndContainers.u16BE(b, (p * height + y) * 2))
                let rowEnd = min(b.count, off + rowLen)
                var x = 0
                while off < rowEnd && x < width {
                    let ctrl = Int(Int8(bitPattern: b[off])); off += 1
                    if ctrl >= 0 {
                        let n = ctrl + 1
                        for _ in 0..<n where off < rowEnd && x < width {
                            bgra[(y * width + x) * 4 + chMap[p]] = b[off]
                            off += 1; x += 1
                        }
                    } else if ctrl != -128 {
                        let n = -ctrl + 1
                        guard off < rowEnd else { break }
                        let val = b[off]; off += 1
                        for _ in 0..<n where x < width {
                            bgra[(y * width + x) * 4 + chMap[p]] = val
                            x += 1
                        }
                    }
                }
                off = rowEnd
            }
        }
        return bgra
    }

    public static func decodeZeroCodec(_ packet: Data, width: Int, height: Int) throws -> [UInt8] {
        let raw = try zlibDecompress(packet, expectedSize: width * height * 2)
        return try decodeM101(raw, width: width, height: height)
    }

    public static func decodeCSCD(_ packet: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](packet)
        guard b.count >= 2 else { throw FFmpegError.incompletePixelData }
        let raw = try zlibDecompress(Data(b.dropFirst(2)), expectedSize: width * height * 3)
        let rb = [UInt8](raw)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let srcY = height - 1 - y
            for x in 0..<width {
                let s = (srcY * width + x) * 3
                guard s + 2 < rb.count else { break }
                let d = (y * width + x) * 4
                bgra[d] = rb[s]; bgra[d + 1] = rb[s + 1]; bgra[d + 2] = rb[s + 2]
            }
        }
        return bgra
    }

    public static func decodeTSCC(_ packet: Data, width: Int, height: Int) throws -> [UInt8] {
        let raw = try zlibDecompress(packet, expectedSize: width * height * 3)
        let indices = decodeMSRLE8(raw, width: width, height: height)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<min(indices.count, width * height) {
            let g = indices[i]
            bgra[i * 4] = g; bgra[i * 4 + 1] = g; bgra[i * 4 + 2] = g
        }
        return bgra
    }
}
