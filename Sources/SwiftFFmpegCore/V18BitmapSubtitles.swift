import Foundation

public enum V18BitmapSubtitles {

    public struct SubtitleBitmap: Sendable, Equatable {
        public let x: Int
        public let y: Int
        public let width: Int
        public let height: Int
        public let ptsMs: Int64
        public let durationMs: Int64
        public let bgra: [UInt8]

        public init(
            x: Int = 0,
            y: Int = 0,
            width: Int,
            height: Int,
            ptsMs: Int64 = 0,
            durationMs: Int64 = 1000,
            bgra: [UInt8]
        ) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.ptsMs = ptsMs
            self.durationMs = durationMs
            self.bgra = bgra
        }
    }


    public static func encodePGSSup(bitmaps: [SubtitleBitmap], videoWidth: Int = 1920, videoHeight: Int = 1080) -> Data {
        var out = Data()
        func appendSegment(pts90k: UInt32, type: UInt8, payload: Data) {
            out.append(contentsOf: [0x50, 0x47])
            V18FormatsAndContainers.appendBE(&out, pts90k)
            V18FormatsAndContainers.appendBE(&out, UInt32(0))
            out.append(type)
            V18FormatsAndContainers.appendBE(&out, UInt16(payload.count))
            out.append(payload)
        }
        for (idx, bmp) in bitmaps.enumerated() {
            let pts90k = UInt32(max(0, bmp.ptsMs) * 90)
            let compNum = UInt16(idx & 0xFFFF)
            var paletteBGRA: [(UInt8, UInt8, UInt8, UInt8)] = [(0, 0, 0, 0)]
            var palMap: [UInt32: UInt8] = [0: 0]
            var indices = [UInt8](repeating: 0, count: bmp.width * bmp.height)
            for i in 0..<(bmp.width * bmp.height) {
                let b = bmp.bgra[i * 4]; let g = bmp.bgra[i * 4 + 1]
                let r = bmp.bgra[i * 4 + 2]; let a = bmp.bgra[i * 4 + 3]
                if a == 0 { indices[i] = 0; continue }
                let key = (UInt32(a) << 24) | (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
                if let existing = palMap[key] {
                    indices[i] = existing
                } else if paletteBGRA.count < 256 {
                    let id = UInt8(paletteBGRA.count)
                    paletteBGRA.append((b, g, r, a))
                    palMap[key] = id
                    indices[i] = id
                } else {
                    indices[i] = 1
                }
            }
            var pcs = Data()
            V18FormatsAndContainers.appendBE(&pcs, UInt16(videoWidth))
            V18FormatsAndContainers.appendBE(&pcs, UInt16(videoHeight))
            pcs.append(0x10)
            V18FormatsAndContainers.appendBE(&pcs, compNum)
            pcs.append(0x80)
            pcs.append(0x00)
            pcs.append(0x00)
            pcs.append(0x01)
            V18FormatsAndContainers.appendBE(&pcs, UInt16(0))
            pcs.append(0x00)
            pcs.append(0x00)
            V18FormatsAndContainers.appendBE(&pcs, UInt16(bmp.x))
            V18FormatsAndContainers.appendBE(&pcs, UInt16(bmp.y))
            appendSegment(pts90k: pts90k, type: 0x16, payload: pcs)

            var wds = Data([0x01, 0x00])
            V18FormatsAndContainers.appendBE(&wds, UInt16(bmp.x))
            V18FormatsAndContainers.appendBE(&wds, UInt16(bmp.y))
            V18FormatsAndContainers.appendBE(&wds, UInt16(bmp.width))
            V18FormatsAndContainers.appendBE(&wds, UInt16(bmp.height))
            appendSegment(pts90k: pts90k, type: 0x17, payload: wds)

            var pds = Data([0x00, 0x00])
            for (pi, (b, g, r, a)) in paletteBGRA.enumerated() {
                let y = UInt8(clamping: Int((0.257 * Double(r) + 0.504 * Double(g) + 0.098 * Double(b) + 16.0).rounded()))
                let cr = UInt8(clamping: Int((0.439 * Double(r) - 0.368 * Double(g) - 0.071 * Double(b) + 128.0).rounded()))
                let cb = UInt8(clamping: Int((-0.148 * Double(r) - 0.291 * Double(g) + 0.439 * Double(b) + 128.0).rounded()))
                pds.append(contentsOf: [UInt8(pi), y, cr, cb, a])
            }
            appendSegment(pts90k: pts90k, type: 0x14, payload: pds)

            var rle = Data()
            for row in 0..<bmp.height {
                var x = 0
                while x < bmp.width {
                    let c = indices[row * bmp.width + x]
                    var run = 1
                    while x + run < bmp.width && run < 63 && indices[row * bmp.width + x + run] == c {
                        run += 1
                    }
                    if c != 0 && run <= 2 {
                        for _ in 0..<run { rle.append(c) }
                    } else if c == 0 {
                        rle.append(0x00)
                        rle.append(UInt8(run))
                    } else {
                        rle.append(0x00)
                        rle.append(UInt8(0x80 | run))
                        rle.append(c)
                    }
                    x += run
                }
                rle.append(contentsOf: [0x00, 0x00])
            }
            var ods = Data()
            V18FormatsAndContainers.appendBE(&ods, UInt16(0))
            ods.append(0x00)
            ods.append(0xC0)
            let objLen = 4 + rle.count
            ods.append(UInt8((objLen >> 16) & 0xFF))
            ods.append(UInt8((objLen >> 8) & 0xFF))
            ods.append(UInt8(objLen & 0xFF))
            V18FormatsAndContainers.appendBE(&ods, UInt16(bmp.width))
            V18FormatsAndContainers.appendBE(&ods, UInt16(bmp.height))
            ods.append(rle)
            appendSegment(pts90k: pts90k, type: 0x15, payload: ods)

            appendSegment(pts90k: pts90k, type: 0x80, payload: Data())
        }
        return out
    }

    public static func decodePGSSup(_ data: Data) throws -> [SubtitleBitmap] {
        let b = [UInt8](data)
        guard b.count >= 13, b[0] == 0x50, b[1] == 0x47 else {
            throw FFmpegError.mediaFailure("Invalid HDMV PGS .sup magic")
        }
        var palette = [(UInt8, UInt8, UInt8, UInt8)](repeating: (0, 0, 0, 0), count: 256)
        var objX = 0; var objY = 0; var objW = 0; var objH = 0
        var rleBuf = Data()
        var currentPTSMs: Int64 = 0
        var results: [SubtitleBitmap] = []

        var off = 0
        while off + 13 <= b.count {
            guard b[off] == 0x50 && b[off + 1] == 0x47 else { break }
            let pts90k = V18FormatsAndContainers.u32BE(b, off + 2)
            let segType = b[off + 10]
            let segSize = Int(V18FormatsAndContainers.u16BE(b, off + 11))
            off += 13
            guard off + segSize <= b.count else { break }
            let seg = Array(b[off..<(off + segSize)])
            off += segSize

            switch segType {
            case 0x16:
                currentPTSMs = Int64(pts90k) / 90
                rleBuf.removeAll(keepingCapacity: true)
                if seg.count >= 19 && seg[10] >= 1 {
                    objX = Int(V18FormatsAndContainers.u16BE(seg, 15))
                    objY = Int(V18FormatsAndContainers.u16BE(seg, 17))
                }
            case 0x14:
                var p = 2
                while p + 5 <= seg.count {
                    let id = Int(seg[p])
                    let y = Double(seg[p + 1]) - 16.0
                    let cr = Double(seg[p + 2]) - 128.0
                    let cb = Double(seg[p + 3]) - 128.0
                    let a = seg[p + 4]
                    let r = UInt8(clamping: Int((1.164 * y + 1.596 * cr).rounded()))
                    let g = UInt8(clamping: Int((1.164 * y - 0.392 * cb - 0.813 * cr).rounded()))
                    let bl = UInt8(clamping: Int((1.164 * y + 2.017 * cb).rounded()))
                    palette[id] = (bl, g, r, a)
                    p += 5
                }
            case 0x15:
                if seg.count >= 11 {
                    let seqFlags = seg[3]
                    if (seqFlags & 0x80) != 0 {
                        objW = Int(V18FormatsAndContainers.u16BE(seg, 7))
                        objH = Int(V18FormatsAndContainers.u16BE(seg, 9))
                        rleBuf = Data(seg[11...])
                    } else if seg.count > 4 {
                        rleBuf.append(contentsOf: seg[4...])
                    }
                }
            case 0x80:
                if objW > 0 && objH > 0 && !rleBuf.isEmpty {
                    let bgra = decodePGSRLE(rleBuf, width: objW, height: objH, palette: palette)
                    results.append(
                        SubtitleBitmap(x: objX, y: objY, width: objW, height: objH, ptsMs: currentPTSMs, bgra: bgra))
                    objW = 0; objH = 0
                }
            default: break
            }
        }
        return results
    }

    private static func decodePGSRLE(
        _ data: Data,
        width: Int,
        height: Int,
        palette: [(UInt8, UInt8, UInt8, UInt8)]
    ) -> [UInt8] {
        let b = [UInt8](data)
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        var x = 0; var y = 0; var i = 0
        func put(_ colorIdx: Int, _ count: Int) {
            let c = palette[colorIdx & 0xFF]
            for _ in 0..<count where x < width && y < height {
                let p = (y * width + x) * 4
                bgra[p] = c.0; bgra[p + 1] = c.1; bgra[p + 2] = c.2; bgra[p + 3] = c.3
                x += 1
            }
        }
        while i < b.count && y < height {
            let v = b[i]; i += 1
            if v != 0 {
                put(Int(v), 1)
            } else {
                guard i < b.count else { break }
                let f = b[i]; i += 1
                if f == 0 {
                    x = 0; y += 1
                } else {
                    let mode = f >> 6
                    var run = Int(f & 0x3F)
                    if (mode & 1) != 0 {
                        guard i < b.count else { break }
                        run = (run << 8) | Int(b[i]); i += 1
                    }
                    let color: Int
                    if (mode & 2) != 0 {
                        guard i < b.count else { break }
                        color = Int(b[i]); i += 1
                    } else {
                        color = 0
                    }
                    put(color, run)
                }
            }
        }
        return bgra
    }


    public static func encodeDVDSPU(
        indices2Bit: [UInt8],
        width: Int,
        height: Int,
        x: Int = 0,
        y: Int = 0,
        durationMs: Int64 = 1000
    ) -> Data {
        func encodeField(startRow: Int) -> Data {
            var nibbles: [UInt8] = []
            for row in stride(from: startRow, to: height, by: 2) {
                var col = 0
                while col < width {
                    let c = indices2Bit[row * width + col] & 0x03
                    var run = 1
                    while col + run < width && run < 255 && (indices2Bit[row * width + col + run] & 0x03) == c {
                        run += 1
                    }
                    if run <= 3 {
                        nibbles.append(UInt8((run << 2) | Int(c)))
                    } else if run <= 15 {
                        nibbles.append(UInt8(run >> 2))
                        nibbles.append(UInt8(((run & 3) << 2) | Int(c)))
                    } else if run <= 63 {
                        nibbles.append(0)
                        nibbles.append(UInt8(run >> 2))
                        nibbles.append(UInt8(((run & 3) << 2) | Int(c)))
                    } else {
                        nibbles.append(0); nibbles.append(0)
                        nibbles.append(UInt8(run >> 6))
                        nibbles.append(UInt8(((run >> 2) & 0x0F)))
                        nibbles.append(UInt8(((run & 3) << 2) | Int(c)))
                    }
                    col += run
                }
                if (nibbles.count & 1) != 0 { nibbles.append(0) }
            }
            var out = Data(capacity: nibbles.count / 2)
            for i in stride(from: 0, to: nibbles.count, by: 2) {
                out.append((nibbles[i] << 4) | nibbles[i + 1])
            }
            return out
        }

        let topField = encodeField(startRow: 0)
        let botField = encodeField(startRow: 1)
        let topOffset = 4
        let botOffset = 4 + topField.count
        let ctrlOffset = botOffset + botField.count

        var ctrl0 = Data()
        V18FormatsAndContainers.appendBE(&ctrl0, UInt16(0))
        let seq1Offset = ctrlOffset + 24
        V18FormatsAndContainers.appendBE(&ctrl0, UInt16(seq1Offset))
        ctrl0.append(contentsOf: [0x03, 0x32, 0x10])
        ctrl0.append(contentsOf: [0x04, 0xFF, 0xF0])
        let x1 = x; let x2 = x + max(1, width) - 1
        let y1 = y; let y2 = y + max(1, height) - 1
        ctrl0.append(0x05)
        ctrl0.append(UInt8((x1 >> 4) & 0xFF))
        ctrl0.append(UInt8(((x1 & 0x0F) << 4) | ((x2 >> 8) & 0x0F)))
        ctrl0.append(UInt8(x2 & 0xFF))
        ctrl0.append(UInt8((y1 >> 4) & 0xFF))
        ctrl0.append(UInt8(((y1 & 0x0F) << 4) | ((y2 >> 8) & 0x0F)))
        ctrl0.append(UInt8(y2 & 0xFF))
        ctrl0.append(0x06)
        V18FormatsAndContainers.appendBE(&ctrl0, UInt16(topOffset))
        V18FormatsAndContainers.appendBE(&ctrl0, UInt16(botOffset))
        ctrl0.append(0x01)
        ctrl0.append(0xFF)

        var ctrl1 = Data()
        let stopTicks = UInt16(min(65_535, max(1, durationMs * 90 / 1024)))
        V18FormatsAndContainers.appendBE(&ctrl1, stopTicks)
        V18FormatsAndContainers.appendBE(&ctrl1, UInt16(seq1Offset))
        ctrl1.append(0x02)
        ctrl1.append(0xFF)

        let totalSize = 4 + topField.count + botField.count + ctrl0.count + ctrl1.count
        var packet = Data(capacity: totalSize)
        V18FormatsAndContainers.appendBE(&packet, UInt16(totalSize))
        V18FormatsAndContainers.appendBE(&packet, UInt16(ctrlOffset))
        packet.append(topField)
        packet.append(botField)
        packet.append(ctrl0)
        packet.append(ctrl1)
        return packet
    }

    public static func decodeDVDSPU(_ packet: Data) throws -> (indices2Bit: [UInt8], width: Int, height: Int, x: Int, y: Int) {
        let b = [UInt8](packet)
        guard b.count >= 12 else { throw FFmpegError.mediaFailure("Truncated DVD SPU packet") }
        let ctrlOff = Int(V18FormatsAndContainers.u16BE(b, 2))
        guard ctrlOff + 4 <= b.count else { throw FFmpegError.mediaFailure("Invalid DVD SPU control offset") }
        var x1 = 0; var x2 = 0; var y1 = 0; var y2 = 0
        var topOff = 4; var botOff = 4
        var off = ctrlOff + 4
        while off < b.count {
            let cmd = b[off]; off += 1
            if cmd == 0xFF { break }
            switch cmd {
            case 0x00, 0x01, 0x02: break
            case 0x03, 0x04: off += 2
            case 0x05:
                guard off + 6 <= b.count else { break }
                x1 = (Int(b[off]) << 4) | Int(b[off + 1] >> 4)
                x2 = (Int(b[off + 1] & 0x0F) << 8) | Int(b[off + 2])
                y1 = (Int(b[off + 3]) << 4) | Int(b[off + 4] >> 4)
                y2 = (Int(b[off + 4] & 0x0F) << 8) | Int(b[off + 5])
                off += 6
            case 0x06:
                guard off + 4 <= b.count else { break }
                topOff = Int(V18FormatsAndContainers.u16BE(b, off))
                botOff = Int(V18FormatsAndContainers.u16BE(b, off + 2))
                off += 4
            default: break
            }
        }
        let w = max(1, x2 - x1 + 1)
        let h = max(1, y2 - y1 + 1)
        var indices = [UInt8](repeating: 0, count: w * h)

        func decodeField(offset: Int, startRow: Int) {
            var nibIdx = offset * 2
            let maxNib = b.count * 2
            func nextNib() -> Int {
                guard nibIdx < maxNib else { return 0 }
                let byte = b[nibIdx >> 1]
                let v = (nibIdx & 1) == 0 ? Int(byte >> 4) : Int(byte & 0x0F)
                nibIdx += 1
                return v
            }
            for row in stride(from: startRow, to: h, by: 2) {
                var col = 0
                while col < w && nibIdx < maxNib {
                    var v = nextNib()
                    if v < 4 {
                        v = (v << 4) | nextNib()
                        if v < 16 {
                            v = (v << 4) | nextNib()
                            if v < 64 {
                                v = (v << 4) | nextNib()
                                if v < 256 { v = (v << 4) | nextNib() }
                            }
                        }
                    }
                    let color = UInt8(v & 3)
                    let len = (v >> 2) == 0 ? (w - col) : (v >> 2)
                    for _ in 0..<len where col < w {
                        indices[row * w + col] = color
                        col += 1
                    }
                }
                if (nibIdx & 1) != 0 { nibIdx += 1 }
            }
        }

        decodeField(offset: topOff, startRow: 0)
        decodeField(offset: botOff, startRow: 1)
        return (indices, w, h, x1, y1)
    }

    public static func parseVobSubIdx(_ text: String) -> [(timestampMs: Int64, filePos: Int)] {
        var entries: [(Int64, Int)] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("timestamp:") else { continue }
            let parts = line.split(separator: ",")
            guard parts.count >= 2 else { continue }
            let tsStr = parts[0].dropFirst(10).trimmingCharacters(in: .whitespaces)
            let fpStr = parts[1].replacingOccurrences(of: "filepos:", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespaces)
            let hms = tsStr.split(separator: ":")
            guard hms.count == 4,
                let hh = Int64(hms[0]), let mm = Int64(hms[1]),
                let ss = Int64(hms[2]), let ms = Int64(hms[3]),
                let fp = Int(fpStr, radix: 16)
            else { continue }
            entries.append((((hh * 3600 + mm * 60 + ss) * 1000 + ms), fp))
        }
        return entries
    }


    public static func encodeDVBSubtitle(
        indices4Bit: [UInt8],
        width: Int,
        height: Int,
        paletteBGRA: [(UInt8, UInt8, UInt8, UInt8)],
        x: Int = 0,
        y: Int = 0
    ) -> Data {
        var out = Data()
        func appendSegment(type: UInt8, payload: Data) {
            out.append(0x0F)
            out.append(type)
            V18FormatsAndContainers.appendBE(&out, UInt16(1))
            V18FormatsAndContainers.appendBE(&out, UInt16(payload.count))
            out.append(payload)
        }
        var pcs = Data([10, 0x08])
        pcs.append(0x00)
        pcs.append(0x00)
        V18FormatsAndContainers.appendBE(&pcs, UInt16(x))
        V18FormatsAndContainers.appendBE(&pcs, UInt16(y))
        appendSegment(type: 0x10, payload: pcs)

        var rcs = Data([0x00, 0x08])
        V18FormatsAndContainers.appendBE(&rcs, UInt16(width))
        V18FormatsAndContainers.appendBE(&rcs, UInt16(height))
        rcs.append(0x28)
        rcs.append(0x00)
        rcs.append(0x00)
        rcs.append(0x00)
        V18FormatsAndContainers.appendBE(&rcs, UInt16(0))
        V18FormatsAndContainers.appendBE(&rcs, UInt16(0))
        V18FormatsAndContainers.appendBE(&rcs, UInt16(0))
        appendSegment(type: 0x11, payload: rcs)

        var cds = Data([0x00, 0x00])
        for (i, (b, g, r, a)) in paletteBGRA.prefix(16).enumerated() {
            let yv = UInt8(clamping: Int((0.257 * Double(r) + 0.504 * Double(g) + 0.098 * Double(b) + 16.0).rounded()))
            let cr = UInt8(clamping: Int((0.439 * Double(r) - 0.368 * Double(g) - 0.071 * Double(b) + 128.0).rounded()))
            let cb = UInt8(clamping: Int((-0.148 * Double(r) - 0.291 * Double(g) + 0.439 * Double(b) + 128.0).rounded()))
            let t = 255 &- a
            cds.append(contentsOf: [UInt8(i), 0x41, yv, cr, cb, t])
        }
        appendSegment(type: 0x12, payload: cds)

        func encodeField(startRow: Int) -> Data {
            var f = Data()
            for row in stride(from: startRow, to: height, by: 2) {
                f.append(0x12)
                for col in 0..<width {
                    let v = indices4Bit[row * width + col] & 0x0F
                    if v == 0 {
                        f.append(contentsOf: [0x00, 0x01])
                    } else {
                        f.append(v)
                    }
                }
                f.append(contentsOf: [0x00, 0x00, 0xF0])
            }
            return f
        }
        let top = encodeField(startRow: 0)
        let bot = encodeField(startRow: 1)
        var ods = Data()
        V18FormatsAndContainers.appendBE(&ods, UInt16(0))
        ods.append(0x00)
        V18FormatsAndContainers.appendBE(&ods, UInt16(top.count))
        V18FormatsAndContainers.appendBE(&ods, UInt16(bot.count))
        ods.append(top)
        ods.append(bot)
        appendSegment(type: 0x13, payload: ods)

        appendSegment(type: 0x80, payload: Data())
        return out
    }

    public static func decodeDVBSubtitle(_ data: Data) throws -> SubtitleBitmap {
        let b = [UInt8](data)
        var x = 0; var y = 0; var width = 0; var height = 0
        var palette = [(UInt8, UInt8, UInt8, UInt8)](repeating: (0, 0, 0, 0), count: 256)
        var topData = Data(); var botData = Data()
        var off = 0
        while off + 6 <= b.count {
            guard b[off] == 0x0F else { off += 1; continue }
            let segType = b[off + 1]
            let segLen = Int(V18FormatsAndContainers.u16BE(b, off + 4))
            off += 6
            guard off + segLen <= b.count else { break }
            let seg = Array(b[off..<(off + segLen)])
            off += segLen

            switch segType {
            case 0x10 where seg.count >= 8:
                x = Int(V18FormatsAndContainers.u16BE(seg, 4))
                y = Int(V18FormatsAndContainers.u16BE(seg, 6))
            case 0x11 where seg.count >= 6:
                width = Int(V18FormatsAndContainers.u16BE(seg, 2))
                height = Int(V18FormatsAndContainers.u16BE(seg, 4))
            case 0x12:
                var p = 2
                while p + 2 <= seg.count {
                    let id = Int(seg[p])
                    let flags = seg[p + 1]
                    let fullRange = (flags & 0x01) != 0
                    if fullRange && p + 6 <= seg.count {
                        let yv = Double(seg[p + 2]) - 16.0
                        let cr = Double(seg[p + 3]) - 128.0
                        let cb = Double(seg[p + 4]) - 128.0
                        let a = 255 &- seg[p + 5]
                        let r = UInt8(clamping: Int((1.164 * yv + 1.596 * cr).rounded()))
                        let g = UInt8(clamping: Int((1.164 * yv - 0.392 * cb - 0.813 * cr).rounded()))
                        let bl = UInt8(clamping: Int((1.164 * yv + 2.017 * cb).rounded()))
                        palette[id] = (bl, g, r, a)
                        p += 6
                    } else if p + 4 <= seg.count {
                        p += 4
                    } else {
                        break
                    }
                }
            case 0x13 where seg.count >= 7:
                let topLen = Int(V18FormatsAndContainers.u16BE(seg, 3))
                let botLen = Int(V18FormatsAndContainers.u16BE(seg, 5))
                if 7 + topLen <= seg.count { topData = Data(seg[7..<(7 + topLen)]) }
                if 7 + topLen + botLen <= seg.count { botData = Data(seg[(7 + topLen)..<(7 + topLen + botLen)]) }
            case 0x80:
                break
            default: break
            }
        }
        guard width > 0 && height > 0 else {
            throw FFmpegError.mediaFailure("Invalid DVB subtitle: missing region dimensions")
        }
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        func decodeField(_ fd: Data, startRow: Int) {
            let fb = [UInt8](fd)
            var row = startRow
            var col = 0
            var i = 0
            func put(_ idx: Int, _ count: Int) {
                let c = palette[idx & 0xFF]
                for _ in 0..<count where col < width && row < height {
                    let p = (row * width + col) * 4
                    bgra[p] = c.0; bgra[p + 1] = c.1; bgra[p + 2] = c.2; bgra[p + 3] = c.3
                    col += 1
                }
            }
            while i < fb.count && row < height {
                let dt = fb[i]; i += 1
                if dt == 0xF0 {
                    col = 0; row += 2
                } else if dt == 0x12 {
                    while i < fb.count {
                        let v = fb[i]; i += 1
                        if v != 0 {
                            put(Int(v), 1)
                        } else {
                            guard i < fb.count else { break }
                            let sw = fb[i]; i += 1
                            if sw == 0 { break }
                            if (sw & 0x80) == 0 {
                                put(0, Int(sw & 0x7F))
                            } else {
                                guard i < fb.count else { break }
                                put(Int(fb[i]), Int(sw & 0x7F)); i += 1
                            }
                        }
                    }
                }
            }
        }
        decodeField(topData, startRow: 0)
        decodeField(botData, startRow: 1)
        return SubtitleBitmap(x: x, y: y, width: width, height: height, bgra: bgra)
    }


    public static func encodeXSUB(
        indices2Bit: [UInt8],
        width: Int,
        height: Int,
        paletteRGB: [(UInt8, UInt8, UInt8)],
        startMs: Int64 = 0,
        endMs: Int64 = 1000,
        x: Int = 0,
        y: Int = 0
    ) -> Data {
        func fmtTime(_ ms: Int64) -> String {
            let t = max(0, ms)
            let h = t / 3_600_000
            let m = (t / 60_000) % 60
            let s = (t / 1000) % 60
            let rem = t % 1000
            return String(format: "%02lld:%02lld:%02lld.%03lld", h, m, s, rem)
        }
        func encodeField(startRow: Int) -> Data {
            var nibs: [UInt8] = []
            for row in stride(from: startRow, to: height, by: 2) {
                var col = 0
                while col < width {
                    let c = indices2Bit[row * width + col] & 0x03
                    var run = 1
                    while col + run < width && run < 255 && (indices2Bit[row * width + col + run] & 0x03) == c {
                        run += 1
                    }
                    if run <= 3 {
                        nibs.append(UInt8((run << 2) | Int(c)))
                    } else if run <= 15 {
                        nibs.append(UInt8(run >> 2))
                        nibs.append(UInt8(((run & 3) << 2) | Int(c)))
                    } else if run <= 63 {
                        nibs.append(0)
                        nibs.append(UInt8(run >> 2))
                        nibs.append(UInt8(((run & 3) << 2) | Int(c)))
                    } else {
                        nibs.append(0); nibs.append(0)
                        nibs.append(UInt8(run >> 6))
                        nibs.append(UInt8((run >> 2) & 0x0F))
                        nibs.append(UInt8(((run & 3) << 2) | Int(c)))
                    }
                    col += run
                }
                if (nibs.count & 1) != 0 { nibs.append(0) }
            }
            var out = Data(capacity: nibs.count / 2)
            for i in stride(from: 0, to: nibs.count, by: 2) {
                out.append((nibs[i] << 4) | nibs[i + 1])
            }
            return out
        }

        let top = encodeField(startRow: 0)
        let bot = encodeField(startRow: 1)
        var out = Data("[\(fmtTime(startMs))-\(fmtTime(endMs))]".utf8)
        V18FormatsAndContainers.appendLE(&out, UInt16(width))
        V18FormatsAndContainers.appendLE(&out, UInt16(height))
        V18FormatsAndContainers.appendLE(&out, UInt16(x))
        V18FormatsAndContainers.appendLE(&out, UInt16(y))
        V18FormatsAndContainers.appendLE(&out, UInt16(x + width - 1))
        V18FormatsAndContainers.appendLE(&out, UInt16(y + height - 1))
        V18FormatsAndContainers.appendLE(&out, UInt16(top.count))
        for i in 0..<4 {
            let rgb = i < paletteRGB.count ? paletteRGB[i] : (0, 0, 0)
            out.append(contentsOf: [rgb.0, rgb.1, rgb.2])
        }
        out.append(top)
        out.append(bot)
        return out
    }

    public static func decodeXSUB(_ packet: Data) throws -> SubtitleBitmap {
        let b = [UInt8](packet)
        guard b.count >= 27 + 26, b[0] == 0x5B, b[26] == 0x5D else {
            throw FFmpegError.mediaFailure("Invalid XSUB timestamp header")
        }
        let w = Int(V18FormatsAndContainers.u16LE(b, 27))
        let h = Int(V18FormatsAndContainers.u16LE(b, 29))
        let x = Int(V18FormatsAndContainers.u16LE(b, 31))
        let y = Int(V18FormatsAndContainers.u16LE(b, 33))
        let rleLen = Int(V18FormatsAndContainers.u16LE(b, 39))
        var pal: [(UInt8, UInt8, UInt8, UInt8)] = []
        for i in 0..<4 {
            let o = 41 + i * 3
            pal.append((b[o + 2], b[o + 1], b[o], i == 0 ? 0 : 255))
        }
        let topOff = 53
        let botOff = min(b.count, topOff + rleLen)
        var bgra = [UInt8](repeating: 0, count: w * h * 4)

        func decodeField(offset: Int, limit: Int, startRow: Int) {
            var nibIdx = offset * 2
            let maxNib = limit * 2
            func nextNib() -> Int {
                guard nibIdx < maxNib else { return 0 }
                let byte = b[nibIdx >> 1]
                let v = (nibIdx & 1) == 0 ? Int(byte >> 4) : Int(byte & 0x0F)
                nibIdx += 1
                return v
            }
            for row in stride(from: startRow, to: h, by: 2) {
                var col = 0
                while col < w && nibIdx < maxNib {
                    var v = nextNib()
                    if v < 4 {
                        v = (v << 4) | nextNib()
                        if v < 16 {
                            v = (v << 4) | nextNib()
                            if v < 64 {
                                v = (v << 4) | nextNib()
                                if v < 256 { v = (v << 4) | nextNib() }
                            }
                        }
                    }
                    let c = pal[v & 3]
                    let len = (v >> 2) == 0 ? (w - col) : (v >> 2)
                    for _ in 0..<len where col < w {
                        let p = (row * w + col) * 4
                        bgra[p] = c.0; bgra[p + 1] = c.1; bgra[p + 2] = c.2; bgra[p + 3] = c.3
                        col += 1
                    }
                }
                if (nibIdx & 1) != 0 { nibIdx += 1 }
            }
        }
        decodeField(offset: topOff, limit: botOff, startRow: 0)
        decodeField(offset: botOff, limit: b.count, startRow: 1)
        return SubtitleBitmap(x: x, y: y, width: w, height: h, bgra: bgra)
    }
}
