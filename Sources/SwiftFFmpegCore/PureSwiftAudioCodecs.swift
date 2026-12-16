import Foundation

/// Pure-Swift software audio codecs: ITU-T G.711 Mu-law (`pcm_mulaw`), A-law (`pcm_alaw`),
/// and IMA ADPCM (`adpcm_ima_wav`) with zero C/FFmpeg dependencies.
public enum PureSwiftAudioCodecs {
    // MARK: - ITU-T G.711 Mu-law

    public static func encodeMuLawSample(_ sample: Int16) -> UInt8 {
        let bias: Int32 = 0x84
        let clip: Int32 = 32635
        var pcm = Int32(sample)
        var sign: Int32 = 0
        if pcm < 0 {
            sign = 0x80
            pcm = -pcm
        }
        if pcm > clip { pcm = clip }
        pcm += bias

        var exponent: Int32 = 7
        var expMask: Int32 = 0x4000
        while (pcm & expMask) == 0 && exponent > 0 {
            exponent -= 1
            expMask >>= 1
        }
        let mantissa = (pcm >> (exponent + 3)) & 0x0F
        return UInt8(truncatingIfNeeded: ~(sign | (exponent << 4) | mantissa))
    }

    public static func decodeMuLawSample(_ byte: UInt8) -> Int16 {
        let u = ~Int32(byte)
        let sign = u & 0x80
        let exponent = (u >> 4) & 0x07
        let mantissa = u & 0x0F
        var sample = ((mantissa << 3) + 0x84) << exponent
        sample -= 0x84
        return Int16(clamping: sign != 0 ? -sample : sample)
    }

    public static func encodeMuLaw(_ pcm: [Int16]) -> Data {
        var out = Data(capacity: pcm.count)
        for s in pcm { out.append(encodeMuLawSample(s)) }
        return out
    }

    public static func decodeMuLaw(_ data: Data) -> [Int16] {
        data.map(decodeMuLawSample)
    }

    // MARK: - ITU-T G.711 A-law

    public static func encodeALawSample(_ sample: Int16) -> UInt8 {
        var pcm = Int32(sample)
        var mask: Int32 = 0xD5
        if pcm < 0 {
            pcm = -pcm - 1
            mask = 0x55
        }
        if pcm > 32767 { pcm = 32767 }

        let encoded: Int32
        if pcm >= 256 {
            var exp: Int32 = 7
            var expMask: Int32 = 0x4000
            while (pcm & expMask) == 0 && exp > 1 {
                exp -= 1
                expMask >>= 1
            }
            let mantissa = (pcm >> (exp + 3)) & 0x0F
            encoded = (exp << 4) | mantissa
        } else {
            encoded = pcm >> 4
        }
        return UInt8(truncatingIfNeeded: encoded ^ mask)
    }

    public static func decodeALawSample(_ byte: UInt8) -> Int16 {
        let a = Int32(byte ^ 0x55)
        let sign = a & 0x80
        let exp = (a & 0x70) >> 4
        let mantissa = a & 0x0F
        var sample = (mantissa << 4) + 8
        if exp != 0 {
            sample += 0x100
            if exp > 1 {
                sample <<= (exp - 1)
            }
        }
        return Int16(clamping: sign != 0 ? sample : -sample)
    }

    public static func encodeALaw(_ pcm: [Int16]) -> Data {
        var out = Data(capacity: pcm.count)
        for s in pcm { out.append(encodeALawSample(s)) }
        return out
    }

    public static func decodeALaw(_ data: Data) -> [Int16] {
        data.map(decodeALawSample)
    }

    // MARK: - IMA ADPCM (4-bit mono/block)

    private static let imaIndexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8,
    ]

    private static let imaStepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024,
        3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]

    public struct IMAADPCMState: Sendable {
        public var predictor: Int = 0
        public var stepIndex: Int = 0
        public init(predictor: Int = 0, stepIndex: Int = 0) {
            self.predictor = predictor
            self.stepIndex = max(0, min(88, stepIndex))
        }
    }

    public static func encodeIMAADPCM(_ samples: [Int16]) -> Data {
        guard !samples.isEmpty else { return Data() }
        var state = IMAADPCMState(predictor: Int(samples[0]), stepIndex: 0)
        var out = Data(capacity: 4 + (samples.count + 1) / 2)
        // 4-byte IMA block header: predictor (Int16 LE), stepIndex (UInt8), reserved (0)
        let pred16 = Int16(clamping: state.predictor)
        out.append(UInt8(truncatingIfNeeded: pred16))
        out.append(UInt8(truncatingIfNeeded: pred16 >> 8))
        out.append(UInt8(state.stepIndex))
        out.append(0)

        var pendingLowNibble: UInt8?
        for i in 1..<samples.count {
            let nibble = encodeIMANibble(Int(samples[i]), state: &state)
            if let low = pendingLowNibble {
                out.append(low | (nibble << 4))
                pendingLowNibble = nil
            } else {
                pendingLowNibble = nibble
            }
        }
        if let low = pendingLowNibble {
            out.append(low)
        }
        return out
    }

    public static func decodeIMAADPCM(_ data: Data, expectedSamples: Int? = nil) -> [Int16] {
        guard data.count >= 4 else { return [] }
        let bytes = Array(data)
        let pred16 = Int16(bitPattern: UInt16(bytes[0]) | (UInt16(bytes[1]) << 8))
        var state = IMAADPCMState(predictor: Int(pred16), stepIndex: Int(bytes[2]))

        var out: [Int16] = [pred16]
        let limit = expectedSamples ?? (1 + (bytes.count - 4) * 2)
        out.reserveCapacity(limit)

        for byte in bytes.dropFirst(4) {
            if out.count >= limit { break }
            out.append(decodeIMANibble(byte & 0x0F, state: &state))
            if out.count >= limit { break }
            out.append(decodeIMANibble((byte >> 4) & 0x0F, state: &state))
        }
        return out
    }

    private static func encodeIMANibble(_ sample: Int, state: inout IMAADPCMState) -> UInt8 {
        let step = imaStepTable[state.stepIndex]
        var diff = sample - state.predictor
        var nibble: UInt8 = 0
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
            diff -= step >> 1
            vpdiff += step >> 1
        }
        if diff >= (step >> 2) {
            nibble |= 1
            vpdiff += step >> 2
        }
        if (nibble & 8) != 0 {
            state.predictor -= vpdiff
        } else {
            state.predictor += vpdiff
        }
        state.predictor = max(-32768, min(32767, state.predictor))
        state.stepIndex = max(0, min(88, state.stepIndex + imaIndexTable[Int(nibble)]))
        return nibble
    }

    private static func decodeIMANibble(_ nibble: UInt8, state: inout IMAADPCMState) -> Int16 {
        let step = imaStepTable[state.stepIndex]
        var vpdiff = step >> 3
        if (nibble & 4) != 0 { vpdiff += step }
        if (nibble & 2) != 0 { vpdiff += step >> 1 }
        if (nibble & 1) != 0 { vpdiff += step >> 2 }
        if (nibble & 8) != 0 {
            state.predictor -= vpdiff
        } else {
            state.predictor += vpdiff
        }
        state.predictor = max(-32768, min(32767, state.predictor))
        state.stepIndex = max(0, min(88, state.stepIndex + imaIndexTable[Int(nibble)]))
        return Int16(clamping: state.predictor)
    }
}
