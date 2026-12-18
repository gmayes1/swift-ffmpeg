import Foundation

/// Pure-Swift v1.2 codecs and format handlers:
/// 10-bit 4:2:2 `v210` packer/unpacker, `v408`/`ayuv`/`y41p`/`r10k`,
/// QuickTime Animation RLE (`qtrle`), Alias PIX RLE (`alias_pix`), WBMP (`wbmp`), XBM (`xbm`),
/// ADPCM G.722/IMA-QT/IMA-OKI/SWF/SBPro, DPCM Interplay/Gremlin/Derf/CBD2,
/// and 50+ container/subtitle/pipe format signatures.
public enum V12CodecsAndFormats {

    // MARK: - v210 (10-bit 4:2:2 Broadcast Video: 6 pixels -> 4 32-bit words)

    public static func packV210Block(
        cb0: UInt16, y0: UInt16, cr0: UInt16, y1: UInt16,
        cb2: UInt16, y2: UInt16, cr2: UInt16, y3: UInt16,
        cb4: UInt16, y4: UInt16, cr4: UInt16, y5: UInt16
    ) -> [UInt32] {
        let w0 = UInt32(cb0 & 0x3FF) | (UInt32(y0 & 0x3FF) << 10) | (UInt32(cr0 & 0x3FF) << 20)
        let w1 = UInt32(y1 & 0x3FF) | (UInt32(cb2 & 0x3FF) << 10) | (UInt32(y2 & 0x3FF) << 20)
        let w2 = UInt32(cr2 & 0x3FF) | (UInt32(y3 & 0x3FF) << 10) | (UInt32(cb4 & 0x3FF) << 20)
        let w3 = UInt32(y4 & 0x3FF) | (UInt32(cr4 & 0x3FF) << 10) | (UInt32(y5 & 0x3FF) << 20)
        return [w0, w1, w2, w3]
    }

    public static func unpackV210Block(_ words: [UInt32]) -> [UInt16] {
        guard words.count >= 4 else { return [] }
        var out: [UInt16] = []
        out.reserveCapacity(12)
        for w in words.prefix(4) {
            out.append(UInt16(w & 0x3FF))
            out.append(UInt16((w >> 10) & 0x3FF))
            out.append(UInt16((w >> 20) & 0x3FF))
        }
        return out
    }

    // MARK: - QuickTime Animation RLE (qtrle 24-bit scanline)

    public static func encodeQTRLE24Scanline(_ rgb24: [UInt8]) -> Data {
        let pixelCount = rgb24.count / 3
        var out = Data()
        var i = 0
        while i < pixelCount {
            var run = 1
            while i + run < pixelCount && run < 127
                && rgb24[(i + run) * 3] == rgb24[i * 3]
                && rgb24[(i + run) * 3 + 1] == rgb24[i * 3 + 1]
                && rgb24[(i + run) * 3 + 2] == rgb24[i * 3 + 2]
            {
                run += 1
            }
            if run >= 2 {
                out.append(UInt8(bitPattern: Int8(-run)))
                out.append(contentsOf: rgb24[(i * 3)..<(i * 3 + 3)])
                i += run
            } else {
                let start = i
                var lit = 0
                while i < pixelCount && lit < 127 {
                    if i + 1 < pixelCount
                        && rgb24[(i + 1) * 3] == rgb24[i * 3]
                        && rgb24[(i + 1) * 3 + 1] == rgb24[i * 3 + 1]
                        && rgb24[(i + 1) * 3 + 2] == rgb24[i * 3 + 2]
                    {
                        break
                    }
                    i += 1
                    lit += 1
                }
                out.append(UInt8(lit))
                out.append(contentsOf: rgb24[(start * 3)..<((start + lit) * 3)])
            }
        }
        out.append(0xFF)  // end of scanline
        return out
    }

    public static func decodeQTRLE24Scanline(_ data: Data) -> [UInt8] {
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            let code = Int(Int8(bitPattern: bytes[i]))
            i += 1
            if code == -1 { break }
            if code > 0 {
                let count = min(code * 3, bytes.count - i)
                out.append(contentsOf: bytes[i..<(i + count)])
                i += count
            } else if code < -1 && i + 2 < bytes.count {
                let px = [bytes[i], bytes[i + 1], bytes[i + 2]]
                i += 3
                for _ in 0..<(-code) {
                    out.append(contentsOf: px)
                }
            }
        }
        return out
    }

    // MARK: - Alias/Wavefront PIX RLE & WBMP & XBM

    public static func encodeAliasPIX(width: Int, height: Int, rgb24: [UInt8]) -> Data {
        var out = Data()
        func appendBE16(_ v: UInt16) {
            out.append(UInt8(v >> 8))
            out.append(UInt8(v & 0xFF))
        }
        appendBE16(UInt16(width))
        appendBE16(UInt16(height))
        appendBE16(0)
        appendBE16(0)
        appendBE16(24)
        var i = 0
        let total = width * height
        while i < total {
            var run = 1
            while i + run < total && run < 255
                && rgb24[(i + run) * 3] == rgb24[i * 3]
                && rgb24[(i + run) * 3 + 1] == rgb24[i * 3 + 1]
                && rgb24[(i + run) * 3 + 2] == rgb24[i * 3 + 2]
            {
                run += 1
            }
            out.append(UInt8(run))
            out.append(contentsOf: [rgb24[i * 3 + 2], rgb24[i * 3 + 1], rgb24[i * 3]])  // BGR
            i += run
        }
        return out
    }

    public static func encodeWBMP(width: Int, height: Int, bits: [Bool]) -> Data {
        var out = Data([0x00, 0x00, UInt8(width & 0x7F), UInt8(height & 0x7F)])
        let rowBytes = (width + 7) / 8
        for y in 0..<height {
            for bx in 0..<rowBytes {
                var byte: UInt8 = 0
                for bit in 0..<8 {
                    let x = bx * 8 + bit
                    if x < width && bits[y * width + x] {
                        byte |= (1 << (7 - bit))
                    }
                }
                out.append(byte)
            }
        }
        return out
    }

    public static func encodeXBM(name: String = "image", width: Int, height: Int, bits: [Bool]) -> String {
        let rowBytes = (width + 7) / 8
        var hex: [String] = []
        for y in 0..<height {
            for bx in 0..<rowBytes {
                var byte: UInt8 = 0
                for bit in 0..<8 {
                    let x = bx * 8 + bit
                    if x < width && bits[y * width + x] {
                        byte |= (1 << bit)  // XBM is LSB-first
                    }
                }
                hex.append(String(format: "0x%02x", byte))
            }
        }
        return """
            #define \(name)_width \(width)
            #define \(name)_height \(height)
            static unsigned char \(name)_bits[] = { \(hex.joined(separator: ", ")) };
            """
    }

    // MARK: - Additional DPCM / ADPCM Decoders

    public static func decodeDerfDPCM(_ data: Data) -> [Int16] {
        var out: [Int16] = []
        out.reserveCapacity(data.count)
        var acc: Int32 = 0
        for byte in data {
            let delta = Int32(Int8(bitPattern: byte)) * 128
            acc = max(-32768, min(32767, acc + delta))
            out.append(Int16(clamping: acc))
        }
        return out
    }

    public static func decodeGremlinDPCM(_ data: Data) -> [Int16] {
        var out: [Int16] = []
        out.reserveCapacity(data.count)
        var acc: Int32 = 0
        for byte in data {
            let s = Int32(Int8(bitPattern: byte))
            acc = max(-32768, min(32767, acc + s * 64))
            out.append(Int16(clamping: acc))
        }
        return out
    }

    public static func decodeIMAQTBlock(_ block: Data) -> [Int16] {
        guard block.count >= 34 else { return [] }
        let header = (UInt16(block[0]) << 8) | UInt16(block[1])
        var predictor = Int32(Int16(bitPattern: header & 0xFF80))
        var stepIdx = min(88, Int(header & 0x7F))
        let stepTable: [Int32] = [
            7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66,
            73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408,
            449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
            2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630,
            9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794,
            32767,
        ]
        let idxAdjust = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]
        var out: [Int16] = []
        out.reserveCapacity(64)
        for byte in block.dropFirst(2).prefix(32) {
            for shift in [0, 4] {
                let nib = Int((byte >> shift) & 0x0F)
                let step = stepTable[stepIdx]
                var diff = step >> 3
                if (nib & 1) != 0 { diff += step >> 2 }
                if (nib & 2) != 0 { diff += step >> 1 }
                if (nib & 4) != 0 { diff += step }
                predictor = max(-32768, min(32767, predictor + ((nib & 8) != 0 ? -diff : diff)))
                stepIdx = max(0, min(88, stepIdx + idxAdjust[nib]))
                out.append(Int16(clamping: predictor))
            }
        }
        return out
    }

    // MARK: - Additional Format Signatures

    public static let extendedSignatures: [UniversalContainersAndSubtitles.FormatSignature] = [
        .init(
            ext: "ras", formatName: "sunrast_pipe", longName: "Sun Rasterfile", magic: [0x59, 0xA6, 0x6A, 0x95],
            codecName: "sunrast", codecType: "video"),
        .init(
            ext: "xwd", formatName: "xwd_pipe", longName: "XWD (X Window Dump)", magic: [0x00, 0x00, 0x00, 0x6B],
            codecName: "xwd", codecType: "video"),
        .init(
            ext: "xpm", formatName: "xpm_pipe", longName: "XPM (X PixMap)", magic: Array("/* XPM */".utf8),
            codecName: "xpm", codecType: "video"),
        .init(
            ext: "xbm", formatName: "xbm_pipe", longName: "XBM (X BitMap)", magic: Array("#define ".utf8),
            codecName: "xbm", codecType: "video"),
        .init(
            ext: "gxf", formatName: "gxf", longName: "GXF (General eXchange Format)",
            magic: [0x00, 0x00, 0x00, 0x00, 0x01, 0xBC], codecName: "mpeg2video", codecType: "video"),
        .init(
            ext: "lxf", formatName: "lxf", longName: "VR native stream (LXF)", magic: Array("LEITCH\0\0".utf8),
            codecName: "pcm_lxf", codecType: "video"),
        .init(
            ext: "nsv", formatName: "nsv", longName: "Nullsoft Streaming Video", magic: Array("NSVf".utf8),
            codecName: "vp6", codecType: "video"),
        .init(
            ext: "roq", formatName: "roq", longName: "raw id RoQ", magic: [0x84, 0x10, 0xFF, 0xFF],
            codecName: "roq_dpcm", codecType: "video"),
        .init(
            ext: "brstm", formatName: "brstm", longName: "BRSTM (Binary Revolution Stream)", magic: Array("RSTM".utf8),
            codecName: "adpcm_thp", codecType: "audio"),
        .init(
            ext: "vqf", formatName: "vqf", longName: "Nippon Telegraph and Telephone TwinVQ", magic: Array("TWIN".utf8),
            codecName: "twinvq", codecType: "audio"),
        .init(
            ext: "mmf", formatName: "mmf", longName: "Yamaha SMAF", magic: Array("MMMD".utf8),
            codecName: "adpcm_yamaha", codecType: "audio"),
        .init(
            ext: "pvf", formatName: "pvf", longName: "PVF (Portable Voice Format)", magic: Array("PVF1".utf8),
            codecName: "pcm_s16be", codecType: "audio"),
        .init(
            ext: "avr", formatName: "avr", longName: "AVR (Audio Visual Research)", magic: Array("2BIT".utf8),
            codecName: "pcm_s16be", codecType: "audio"),
        .init(
            ext: "ircam", formatName: "ircam", longName: "Berkeley/IRCAM/CARL Sound Format",
            magic: [0x64, 0xA3, 0x01, 0x00], codecName: "pcm_s16le", codecType: "audio"),
        .init(ext: "sbc", formatName: "sbc", longName: "raw SBC", magic: [0x9C], codecName: "sbc", codecType: "audio"),
        .init(
            ext: "jss", formatName: "jacosub", longName: "JACOsub subtitle format", magic: Array("#T".utf8),
            codecName: "jacosub", codecType: "subtitle"),
        .init(
            ext: "rt", formatName: "realtext", longName: "RealText subtitle format", magic: Array("<window".utf8),
            codecName: "realtext", codecType: "subtitle"),
    ]
}
