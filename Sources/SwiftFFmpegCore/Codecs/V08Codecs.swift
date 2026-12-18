import Foundation

/// Pure-Swift v0.8 codecs:
/// Apple PackBits RLE (`packbits`), id RoQ DPCM (`roq_dpcm`), and unsigned 24/32-bit PCM.
public enum V08Codecs {

    // MARK: - Apple PackBits RLE

    public static func encodePackBits(_ input: Data) -> Data {
        let bytes = [UInt8](input)
        var out = Data()
        var i = 0
        while i < bytes.count {
            // Check for run of >= 3 identical bytes
            var runLen = 1
            while i + runLen < bytes.count && runLen < 128 && bytes[i + runLen] == bytes[i] {
                runLen += 1
            }
            if runLen >= 3 {
                out.append(UInt8(bitPattern: Int8(1 - runLen)))
                out.append(bytes[i])
                i += runLen
            } else {
                let litStart = i
                var litLen = 0
                while i < bytes.count && litLen < 128 {
                    if i + 2 < bytes.count && bytes[i] == bytes[i + 1] && bytes[i] == bytes[i + 2] {
                        break
                    }
                    i += 1
                    litLen += 1
                }
                out.append(UInt8(litLen - 1))
                out.append(contentsOf: bytes[litStart..<(litStart + litLen)])
            }
        }
        return out
    }

    public static func decodePackBits(_ input: Data) -> Data {
        let bytes = [UInt8](input)
        var out = Data()
        var i = 0
        while i < bytes.count {
            let n = Int(Int8(bitPattern: bytes[i]))
            i += 1
            if n >= 0 {
                let count = min(n + 1, bytes.count - i)
                out.append(contentsOf: bytes[i..<(i + count)])
                i += count
            } else if n != -128 && i < bytes.count {
                out.append(contentsOf: repeatElement(bytes[i], count: 1 - n))
                i += 1
            }
        }
        return out
    }

    // MARK: - id RoQ DPCM (Mono)

    public static func encodeRoQDPCMMono(_ samples: [Int16]) -> Data {
        var out = Data(capacity: samples.count)
        var prev: Int32 = 0
        for s in samples {
            let diff = Int32(s) - prev
            let sign: UInt8 = diff < 0 ? 0x80 : 0x00
            let mag = min(127, Int(sqrt(Double(abs(diff))).rounded()))
            let code = sign | UInt8(mag)
            out.append(code)
            let delta = Int32(mag * mag)
            prev = max(-32768, min(32767, prev + (diff < 0 ? -delta : delta)))
        }
        return out
    }

    public static func decodeRoQDPCMMono(_ data: Data) -> [Int16] {
        var out = [Int16](repeating: 0, count: data.count)
        var prev: Int32 = 0
        for (i, byte) in data.enumerated() {
            let mag = Int32(byte & 0x7F)
            let delta = mag * mag
            prev = max(-32768, min(32767, prev + ((byte & 0x80) != 0 ? -delta : delta)))
            out[i] = Int16(clamping: prev)
        }
        return out
    }
}
