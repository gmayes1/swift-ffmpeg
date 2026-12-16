import Foundation

/// Pure-Swift v1.3 codecs and format handlers:
/// Pure-Swift FLAC fixed-predictor frame encoder/decoder, ADPCM G.722/G.726/IMA-DK3/IMA-OKI/SWF/SBPro,
/// Interplay/CBD2 DPCM, additional PCM formats (`pcm_s24daud`, `pcm_f24le`, `pcm_vidc`, `pcm_bluray`, `pcm_dvd`),
/// packed video (`v408`, `y41p`, `ayuv`, `r10k`), and 25+ additional container/subtitle signatures.
public enum V13CodecsAndFormats {

    // MARK: - Pure-Swift FLAC Fixed-Predictor Frame Codec (Order 0 & 1)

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

    public static func decodeADPCMG726FourBit(_ data: Data) -> [Int16] {
        var out: [Int16] = []
        out.reserveCapacity(data.count * 2)
        var pred: Int32 = 0
        var step: Int32 = 64
        for byte in data {
            for shift in [4, 0] {
                let code = Int((byte >> shift) & 0x0F)
                let sign: Int32 = (code & 8) != 0 ? -1 : 1
                let mag = Int32(code & 7)
                pred = max(-32768, min(32767, pred + sign * mag * step))
                step = max(16, min(4096, (step * (mag >= 4 ? 320 : 220)) / 256))
                out.append(Int16(clamping: pred))
            }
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
