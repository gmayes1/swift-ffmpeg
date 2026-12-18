import Foundation

public enum V20LosslessVideoCodecs {


    public static func buildCodeLengths(frequencies: [Int], maxBits: Int = 16, unusedMarker: UInt8 = 255) -> [UInt8] {
        var active: [(sym: Int, freq: Int)] = []
        for i in 0..<min(256, frequencies.count) where frequencies[i] > 0 {
            active.append((i, frequencies[i]))
        }
        var lengths = [UInt8](repeating: unusedMarker, count: 256)
        if active.isEmpty {
            lengths[0] = 0
            return lengths
        }
        if active.count == 1 {
            lengths[active[0].sym] = 0
            return lengths
        }

        struct Node {
            var freq: Int
            var sym: Int
            var left: Int
            var right: Int
        }
        var nodes: [Node] = active.map { Node(freq: $0.freq, sym: $0.sym, left: -1, right: -1) }
        var pool: [Int] = Array(0..<nodes.count)

        while pool.count > 1 {
            pool.sort { nodes[$0].freq < nodes[$1].freq }
            let a = pool.removeFirst()
            let b = pool.removeFirst()
            let parentIdx = nodes.count
            nodes.append(Node(freq: nodes[a].freq + nodes[b].freq, sym: -1, left: a, right: b))
            pool.append(parentIdx)
        }

        var symLens: [(sym: Int, len: Int)] = []
        func walk(_ idx: Int, _ depth: Int) {
            let n = nodes[idx]
            if n.sym >= 0 {
                symLens.append((n.sym, max(1, depth)))
            } else {
                walk(n.left, depth + 1)
                walk(n.right, depth + 1)
            }
        }
        walk(pool[0], 0)

        let target = 1 << maxBits
        symLens.sort { ($0.len, $0.sym) < ($1.len, $1.sym) }
        for i in 0..<symLens.count {
            if symLens[i].len > maxBits { symLens[i].len = maxBits }
        }
        var kraft = symLens.reduce(0) { $0 + (1 << (maxBits - $1.len)) }
        while kraft > target {
            if let idx = symLens.lastIndex(where: { $0.len < maxBits }) {
                kraft -= 1 << (maxBits - symLens[idx].len)
                symLens[idx].len += 1
                kraft += 1 << (maxBits - symLens[idx].len)
            } else {
                break
            }
        }
        while kraft < target {
            var fixed = false
            for i in 0..<symLens.count where symLens[i].len > 1 {
                let delta = 1 << (maxBits - symLens[i].len)
                if kraft + delta <= target {
                    symLens[i].len -= 1
                    kraft += delta
                    fixed = true
                    break
                }
            }
            if !fixed { break }
        }
        for (s, l) in symLens { lengths[s] = UInt8(l) }
        return lengths
    }


    public static func encodeUtVideoFrame(
        bgra: [UInt8],
        width: Int,
        height: Int,
        includeAlpha: Bool = false
    ) -> (packet: Data, extradata: Data) {
        let count = width * height
        let planes = includeAlpha ? 4 : 3

        var residuals = [[UInt8]](repeating: [UInt8](repeating: 0, count: count), count: planes)
        var prevG: UInt8 = 0x80
        var prevB: UInt8 = 0x80
        var prevR: UInt8 = 0x80
        var prevA: UInt8 = 0x80

        for i in 0..<count {
            let b = bgra[i * 4 + 0]
            let g = bgra[i * 4 + 1]
            let r = bgra[i * 4 + 2]
            let a = bgra[i * 4 + 3]

            let bDec = b &- g &+ 0x80
            let rDec = r &- g &+ 0x80

            residuals[0][i] = g &- prevG
            residuals[1][i] = bDec &- prevB
            residuals[2][i] = rDec &- prevR
            prevG = g; prevB = bDec; prevR = rDec

            if includeAlpha {
                residuals[3][i] = a &- prevA
                prevA = a
            }
        }

        var packet = Data()
        for p in 0..<planes {
            var freq = [Int](repeating: 0, count: 256)
            for v in residuals[p] { freq[Int(v)] += 1 }
            let lengths = buildCodeLengths(frequencies: freq, maxBits: 24, unusedMarker: 255)
            var active: [(sym: Int, len: Int)] = []
            for s in 0..<256 where lengths[s] != 255 {
                active.append((s, Int(lengths[s])))
            }

            packet.append(contentsOf: lengths)

            if active.count <= 1 {
                packet.append(contentsOf: [0, 0, 0, 0])
                continue
            }

            active.sort { ($0.len, -$0.sym) < ($1.len, -$1.sym) }
            var codes = [UInt32](repeating: 0, count: 256)
            var code: UInt32 = 0
            var prevLen = 0
            for (s, l) in active {
                if prevLen > 0 { code <<= (l - prevLen) }
                codes[s] = code
                code += 1
                prevLen = l
            }

            var sliceBytes = Data()
            var word: UInt32 = 0
            var bitsUsed = 0
            func putBits(_ val: UInt32, _ n: Int) {
                var rem = n
                while rem > 0 {
                    let take = min(rem, 32 - bitsUsed)
                    let shift = rem - take
                    let chunk = (val >> shift) & (take == 32 ? 0xFFFF_FFFF : ((UInt32(1) << take) - 1))
                    word = (word << take) | chunk
                    bitsUsed += take
                    rem -= take
                    if bitsUsed == 32 {
                        var le = word.littleEndian
                        withUnsafeBytes(of: &le) { sliceBytes.append(contentsOf: $0) }
                        word = 0
                        bitsUsed = 0
                    }
                }
            }
            for v in residuals[p] {
                let s = Int(v)
                putBits(codes[s], Int(lengths[s]))
            }
            if bitsUsed > 0 {
                word <<= (32 - bitsUsed)
                var le = word.littleEndian
                withUnsafeBytes(of: &le) { sliceBytes.append(contentsOf: $0) }
            }

            var slEnd = UInt32(sliceBytes.count).littleEndian
            withUnsafeBytes(of: &slEnd) { packet.append(contentsOf: $0) }
            packet.append(sliceBytes)
        }

        packet.append(contentsOf: [0x00, 0x01, 0x00, 0x00])

        var extra = Data()
        var ver = UInt32(0x0100_00F0).littleEndian
        var origFmt = UInt32(includeAlpha ? 0x1802_0000 : 0x1801_0000).littleEndian
        var infoSize = UInt32(4).littleEndian
        var flags = UInt32(0x0000_0001).littleEndian
        withUnsafeBytes(of: &ver) { extra.append(contentsOf: $0) }
        withUnsafeBytes(of: &origFmt) { extra.append(contentsOf: $0) }
        withUnsafeBytes(of: &infoSize) { extra.append(contentsOf: $0) }
        withUnsafeBytes(of: &flags) { extra.append(contentsOf: $0) }
        return (packet, extra)
    }

    public static func decodeUtVideoFrame(
        _ packet: Data,
        width: Int,
        height: Int,
        includeAlpha: Bool = false,
        slices: Int = 1
    ) throws -> [UInt8] {
        let b = [UInt8](packet)
        let planes = includeAlpha ? 4 : 3
        let count = width * height
        var off = 0
        var decodedPlanes = [[UInt8]](repeating: [UInt8](repeating: 0, count: count), count: planes)

        for p in 0..<planes {
            guard off + 256 + slices * 4 <= b.count else {
                throw FFmpegError.mediaFailure("Truncated Ut Video plane \(p)")
            }
            let lengths = Array(b[off..<(off + 256)])
            off += 256

            var sliceEnds: [Int] = []
            for s in 0..<slices {
                let end =
                    Int(b[off + s * 4]) | (Int(b[off + s * 4 + 1]) << 8)
                    | (Int(b[off + s * 4 + 2]) << 16) | (Int(b[off + s * 4 + 3]) << 24)
                sliceEnds.append(end)
            }
            off += slices * 4
            let dataStart = off
            let totalSliceBytes = sliceEnds.last ?? 0
            guard dataStart + totalSliceBytes <= b.count else {
                throw FFmpegError.mediaFailure("Truncated Ut Video slice data")
            }

            var active: [(sym: Int, len: Int)] = []
            for s in 0..<256 where lengths[s] != 255 {
                active.append((s, Int(lengths[s])))
            }
            if active.count == 1 && active[0].len == 0 {
                decodedPlanes[p] = [UInt8](repeating: UInt8(active[0].sym), count: count)
                off = dataStart + totalSliceBytes
                continue
            }

            active.sort { ($0.len, -$0.sym) < ($1.len, -$1.sym) }
            var byLen: [Int: [UInt32: UInt8]] = [:]
            var code: UInt32 = 0
            var prevLen = 0
            var maxLen = 0
            for (s, l) in active {
                if prevLen > 0 { code <<= (l - prevLen) }
                byLen[l, default: [:]][code] = UInt8(s)
                code += 1
                prevLen = l
                maxLen = max(maxLen, l)
            }

            var prevEnd = 0
            for s in 0..<slices {
                let y0 = (s * height) / slices
                let y1 = ((s + 1) * height) / slices
                let sliceStart = dataStart + prevEnd
                let sliceEnd = dataStart + sliceEnds[s]
                prevEnd = sliceEnds[s]

                var wordIdx = sliceStart
                var curWord: UInt32 = 0
                var bitsLeft = 0
                func getBit() -> UInt32 {
                    if bitsLeft == 0 {
                        guard wordIdx + 4 <= sliceEnd else { return 0 }
                        curWord =
                            UInt32(b[wordIdx]) | (UInt32(b[wordIdx + 1]) << 8)
                            | (UInt32(b[wordIdx + 2]) << 16) | (UInt32(b[wordIdx + 3]) << 24)
                        wordIdx += 4
                        bitsLeft = 32
                    }
                    bitsLeft -= 1
                    return (curWord >> bitsLeft) & 1
                }

                for idx in (y0 * width)..<(y1 * width) {
                    var acc: UInt32 = 0
                    var sym: UInt8 = 0
                    for len in 1...max(1, maxLen) {
                        acc = (acc << 1) | getBit()
                        if let hit = byLen[len]?[acc] {
                            sym = hit
                            break
                        }
                    }
                    decodedPlanes[p][idx] = sym
                }
            }
            off = dataStart + totalSliceBytes
        }

        let pred: UInt8 = (off + 2 <= b.count) ? b[off + 1] : 1
        if pred == 1 {
            for p in 0..<planes {
                for s in 0..<slices {
                    let start = ((s * height) / slices) * width
                    let end = (((s + 1) * height) / slices) * width
                    var prev: UInt8 = 0x80
                    for idx in start..<end {
                        prev = prev &+ decodedPlanes[p][idx]
                        decodedPlanes[p][idx] = prev
                    }
                }
            }
        }

        var bgra = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let g = decodedPlanes[0][i]
            let bVal = decodedPlanes[1][i] &+ g &- 0x80
            let rVal = decodedPlanes[2][i] &+ g &- 0x80
            bgra[i * 4 + 0] = bVal
            bgra[i * 4 + 1] = g
            bgra[i * 4 + 2] = rVal
            bgra[i * 4 + 3] = includeAlpha ? decodedPlanes[3][i] : 255
        }
        return bgra
    }

    public static func encodeUtVideoAVI(
        framesBGRA: [[UInt8]],
        width: Int,
        height: Int,
        fps: Int = 25,
        includeAlpha: Bool = false
    ) -> Data {
        let fourcc = includeAlpha ? "ULRA" : "ULRG"
        let encoded = framesBGRA.map { encodeUtVideoFrame(bgra: $0, width: width, height: height, includeAlpha: includeAlpha) }
        let extra = encoded.first?.extradata ?? Data()
        return buildSimpleAVI(
            packets: encoded.map(\.packet),
            fourcc: fourcc,
            width: width,
            height: height,
            bitCount: includeAlpha ? 32 : 24,
            fps: fps,
            extradata: extra)
    }


    public static func encodeMagicYUVFrame(
        bgra: [UInt8],
        width: Int,
        height: Int,
        includeAlpha: Bool = false
    ) -> Data {
        let count = width * height
        let planes = includeAlpha ? 4 : 3

        var rawPlanes = [[UInt8]](repeating: [UInt8](repeating: 0, count: count), count: planes)
        for i in 0..<count {
            let b = bgra[i * 4 + 0]
            let g = bgra[i * 4 + 1]
            let r = bgra[i * 4 + 2]
            rawPlanes[0][i] = g
            rawPlanes[1][i] = b &- g
            rawPlanes[2][i] = r &- g
            if includeAlpha { rawPlanes[3][i] = bgra[i * 4 + 3] }
        }

        var residuals = [[UInt8]](repeating: [UInt8](repeating: 0, count: count), count: planes)
        for p in 0..<planes {
            for y in 0..<height {
                for x in 0..<width {
                    let idx = y * width + x
                    let cur = rawPlanes[p][idx]
                    let predVal: UInt8
                    if x == 0 && y == 0 {
                        predVal = 0
                    } else if x == 0 {
                        predVal = rawPlanes[p][(y - 1) * width]
                    } else {
                        predVal = rawPlanes[p][idx - 1]
                    }
                    residuals[p][idx] = cur &- predVal
                }
            }
        }

        var planeLengths: [[UInt8]] = []
        var planeSlices: [Data] = []
        for p in 0..<planes {
            var freq = [Int](repeating: 1, count: 256)
            for v in residuals[p] { freq[Int(v)] += 64 }
            let lengths = buildCodeLengths(frequencies: freq, maxBits: 12, unusedMarker: 12)
            planeLengths.append(lengths)

            var entries: [(sym: Int, len: Int)] = (0..<256).map { ($0, Int(lengths[$0])) }
            entries.sort { ($0.len, $0.sym) < ($1.len, $1.sym) }
            var codes = [UInt32](repeating: 0, count: 256)
            var code: UInt32 = 0
            var prevLen = entries[0].len
            for (s, l) in entries {
                if l > prevLen { code <<= (l - prevLen) }
                codes[s] = code
                code += 1
                prevLen = l
            }

            var slice = Data()
            slice.append(0x01)
            var bitBuf: UInt64 = 0
            var bitCnt = 0
            func putBits(_ val: UInt32, _ n: Int) {
                bitBuf = (bitBuf << n) | UInt64(val)
                bitCnt += n
                while bitCnt >= 8 {
                    bitCnt -= 8
                    slice.append(UInt8((bitBuf >> bitCnt) & 0xFF))
                }
            }
            for v in residuals[p] {
                let s = Int(v)
                putBits(codes[s], Int(lengths[s]))
            }
            if bitCnt > 0 {
                slice.append(UInt8((bitBuf << (8 - bitCnt)) & 0xFF))
            }
            while slice.count % 4 != 0 { slice.append(0) }
            planeSlices.append(slice)
        }

        var out = Data()
        out.append(contentsOf: [0x4D, 0x41, 0x47, 0x59])
        appendLE32(&out, 32)
        out.append(7)
        out.append(includeAlpha ? 0x66 : 0x65)
        out.append(0x0C)
        out.append(0x00)
        out.append(0x00)
        out.append(0x00)
        out.append(32)
        out.append(0x00)
        appendLE32(&out, UInt32(width))
        appendLE32(&out, UInt32(height))
        appendLE32(&out, UInt32(width))
        appendLE32(&out, UInt32(height))

        let firstSliceRelOffset = 4 * (planes + 1) + (1 + planes) + planes * 256
        appendLE32(&out, UInt32(firstSliceRelOffset))
        var curRel = firstSliceRelOffset
        for p in 0..<planes {
            appendLE32(&out, UInt32(curRel))
            curRel += planeSlices[p].count
        }
        out.append(UInt8(planes))
        for p in 0..<planes { out.append(UInt8(p)) }
        for p in 0..<planes {
            out.append(contentsOf: planeLengths[p])
        }
        for p in 0..<planes {
            out.append(planeSlices[p])
        }
        return out
    }

    public static func decodeMagicYUVFrame(_ packet: Data) throws -> (width: Int, height: Int, bgra: [UInt8]) {
        let b = [UInt8](packet)
        guard b.count >= 48, b[0] == 0x4D, b[1] == 0x41, b[2] == 0x47, b[3] == 0x59 else {
            throw FFmpegError.mediaFailure("Invalid MagicYUV MAGY header")
        }
        let headerSize = readLE32(b, 4)
        let format = b[9]
        let planes = (format == 0x66) ? 4 : 3
        let width = readLE32(b, 16)
        let height = readLE32(b, 20)
        guard width > 0, height > 0 else { throw FFmpegError.mediaFailure("Invalid MagicYUV dimensions") }

        var sliceOffsets: [Int] = []
        for p in 0..<planes {
            sliceOffsets.append(headerSize + readLE32(b, 36 + p * 4))
        }
        var off = 36 + planes * 4
        guard off + 1 + planes <= b.count else { throw FFmpegError.mediaFailure("Truncated MagicYUV table map") }
        let numTables = Int(b[off]); off += 1
        var planeTableIdx: [Int] = []
        for _ in 0..<planes { planeTableIdx.append(Int(b[off])); off += 1 }

        var tables: [[UInt8]] = []
        for _ in 0..<numTables {
            var lens = [UInt8](repeating: 0, count: 256)
            var sym = 0
            while sym < 256 && off < b.count {
                let v = b[off]; off += 1
                if (v & 0x80) != 0 {
                    let runLen = Int(v & 0x7F) + 1
                    guard off < b.count else { break }
                    let l = b[off]; off += 1
                    for _ in 0..<runLen where sym < 256 { lens[sym] = l; sym += 1 }
                } else {
                    lens[sym] = v; sym += 1
                }
            }
            tables.append(lens)
        }

        let count = width * height
        var rawPlanes = [[UInt8]](repeating: [UInt8](repeating: 0, count: count), count: planes)
        for p in 0..<planes {
            let sOff = sliceOffsets[p]
            guard sOff < b.count else { throw FFmpegError.mediaFailure("Truncated MagicYUV slice \(p)") }
            let flags = b[sOff]
            let pred = flags & 3
            let uncompressed = (flags & 4) != 0
            if uncompressed {
                guard sOff + 1 + count <= b.count else { throw FFmpegError.mediaFailure("Truncated raw MagicYUV slice") }
                rawPlanes[p] = Array(b[(sOff + 1)..<(sOff + 1 + count)])
            } else {
                let lens = tables[min(tables.count - 1, planeTableIdx[p])]
                var entries: [(sym: Int, len: Int)] = (0..<256).compactMap { lens[$0] > 0 ? ($0, Int(lens[$0])) : nil }
                entries.sort { ($0.len, $0.sym) < ($1.len, $1.sym) }
                var byLen: [Int: [UInt32: UInt8]] = [:]
                var code: UInt32 = 0
                var prevLen = entries.first?.len ?? 1
                var maxLen = 1
                for (s, l) in entries {
                    if l > prevLen { code <<= (l - prevLen) }
                    byLen[l, default: [:]][code] = UInt8(s)
                    code += 1
                    prevLen = l
                    maxLen = max(maxLen, l)
                }
                var bitPos = (sOff + 1) * 8
                let endBit = b.count * 8
                for i in 0..<count {
                    var acc: UInt32 = 0
                    var sym: UInt8 = 0
                    for len in 1...maxLen {
                        guard bitPos < endBit else { break }
                        let bit = UInt32((b[bitPos >> 3] >> (7 - (bitPos & 7))) & 1)
                        bitPos += 1
                        acc = (acc << 1) | bit
                        if let hit = byLen[len]?[acc] { sym = hit; break }
                    }
                    rawPlanes[p][i] = sym
                }
            }
            if pred == 1 {
                for y in 0..<height {
                    for x in 0..<width {
                        let idx = y * width + x
                        if x == 0 && y == 0 {
                            continue
                        } else if x == 0 {
                            rawPlanes[p][idx] = rawPlanes[p][idx] &+ rawPlanes[p][(y - 1) * width]
                        } else {
                            rawPlanes[p][idx] = rawPlanes[p][idx] &+ rawPlanes[p][idx - 1]
                        }
                    }
                }
            } else if pred == 2 {
                for y in 0..<height {
                    for x in 0..<width {
                        let idx = y * width + x
                        if x == 0 && y == 0 { continue }
                        let left = x > 0 ? Int(rawPlanes[p][idx - 1]) : 0
                        let top = y > 0 ? Int(rawPlanes[p][idx - width]) : 0
                        let tl = (x > 0 && y > 0) ? Int(rawPlanes[p][idx - width - 1]) : 0
                        let pr = (x == 0) ? top : (y == 0 ? left : (left + top - tl))
                        rawPlanes[p][idx] = rawPlanes[p][idx] &+ UInt8(truncatingIfNeeded: pr)
                    }
                }
            }
        }

        var bgra = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let g = rawPlanes[0][i]
            bgra[i * 4 + 0] = rawPlanes[1][i] &+ g
            bgra[i * 4 + 1] = g
            bgra[i * 4 + 2] = rawPlanes[2][i] &+ g
            bgra[i * 4 + 3] = planes == 4 ? rawPlanes[3][i] : 255
        }
        return (width, height, bgra)
    }

    public static func encodeMagicYUVAVI(
        framesBGRA: [[UInt8]],
        width: Int,
        height: Int,
        fps: Int = 25,
        includeAlpha: Bool = false
    ) -> Data {
        let fourcc = includeAlpha ? "M8RA" : "M8RG"
        let pkts = framesBGRA.map { encodeMagicYUVFrame(bgra: $0, width: width, height: height, includeAlpha: includeAlpha) }
        return buildSimpleAVI(packets: pkts, fourcc: fourcc, width: width, height: height, bitCount: includeAlpha ? 32 : 24, fps: fps)
    }


    public static func encodeLosslessJPEG(bgra: [UInt8], width: Int, height: Int) -> Data {
        var out = Data()
        out.append(contentsOf: [0xFF, 0xD8])
        let bits: [UInt8] = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
        let huffval: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
        var symCode = [UInt16](repeating: 0, count: 16)
        var symLen = [Int](repeating: 0, count: 16)
        var code: UInt16 = 0
        var vi = 0
        for len in 1...16 {
            for _ in 0..<Int(bits[len - 1]) {
                let s = Int(huffval[vi]); vi += 1
                symCode[s] = code
                symLen[s] = len
                code += 1
            }
            code <<= 1
        }
        let dhtLen = 2 + 1 + 16 + huffval.count
        out.append(contentsOf: [0xFF, 0xC4, UInt8(dhtLen >> 8), UInt8(dhtLen & 0xFF), 0x00])
        out.append(contentsOf: bits)
        out.append(contentsOf: huffval)

        let sofLen = 8 + 3 * 3
        out.append(contentsOf: [
            0xFF, 0xC3, UInt8(sofLen >> 8), UInt8(sofLen & 0xFF),
            8,
            UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF),
            UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF),
            3,
            0x52, 0x11, 0x00,
            0x47, 0x11, 0x00,
            0x42, 0x11, 0x00,
        ])

        let sosLen = 6 + 3 * 2
        out.append(contentsOf: [
            0xFF, 0xDA, UInt8(sosLen >> 8), UInt8(sosLen & 0xFF),
            3,
            0x52, 0x00,
            0x47, 0x00,
            0x42, 0x00,
            1,
            0,
            0,
        ])

        var bitBuf: UInt64 = 0
        var bitCnt = 0
        func putBits(_ val: UInt64, _ n: Int) {
            guard n > 0 else { return }
            bitBuf = (bitBuf << n) | (val & ((UInt64(1) << n) - 1))
            bitCnt += n
            while bitCnt >= 8 {
                bitCnt -= 8
                let byte = UInt8((bitBuf >> bitCnt) & 0xFF)
                out.append(byte)
                if byte == 0xFF { out.append(0x00) }
            }
        }

        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                let rgb = [Int(bgra[p + 2]), Int(bgra[p + 1]), Int(bgra[p + 0])]
                for c in 0..<3 {
                    let pred: Int
                    if x == 0 && y == 0 {
                        pred = 128
                    } else if x == 0 {
                        let up = ((y - 1) * width) * 4
                        pred = Int(bgra[up + (2 - c)])
                    } else {
                        let left = (y * width + (x - 1)) * 4
                        pred = Int(bgra[left + (2 - c)])
                    }
                    var diff = (rgb[c] - pred) & 0xFF
                    if diff >= 128 { diff -= 256 }
                    if diff == 0 {
                        putBits(UInt64(symCode[0]), symLen[0])
                    } else {
                        let absD = abs(diff)
                        let ssss = Int.bitWidth - absD.leadingZeroBitCount
                        putBits(UInt64(symCode[ssss]), symLen[ssss])
                        let extra = diff > 0 ? UInt64(diff) : UInt64(diff + ((1 << ssss) - 1))
                        putBits(extra, ssss)
                    }
                }
            }
        }
        if bitCnt > 0 {
            let pad = 8 - bitCnt
            let byte = UInt8(((bitBuf << pad) | ((UInt64(1) << pad) - 1)) & 0xFF)
            out.append(byte)
            if byte == 0xFF { out.append(0x00) }
        }
        out.append(contentsOf: [0xFF, 0xD9])
        return out
    }


    public static func encodeFFV1Frame(bgra: [UInt8], width: Int, height: Int) -> Data {
        var out = Data()
        out.append(contentsOf: [0x46, 0x46, 0x56, 0x31])
        out.append(1)
        appendLE32(&out, UInt32(width))
        appendLE32(&out, UInt32(height))

        var bitBuf: UInt64 = 0
        var bitCnt = 0
        var payload = Data()
        func putBit(_ bit: UInt64) {
            bitBuf = (bitBuf << 1) | (bit & 1)
            bitCnt += 1
            if bitCnt == 8 {
                payload.append(UInt8(bitBuf & 0xFF))
                bitBuf = 0; bitCnt = 0
            }
        }
        func putGolombRice(_ mapped: Int, k: Int) {
            let q = mapped >> k
            for _ in 0..<q { putBit(0) }
            putBit(1)
            for shift in stride(from: k - 1, through: 0, by: -1) {
                putBit(UInt64((mapped >> shift) & 1))
            }
        }

        let count = width * height
        var planes = [[Int]](repeating: [Int](repeating: 0, count: count), count: 3)
        for i in 0..<count {
            let b = Int(bgra[i * 4 + 0]); let g = Int(bgra[i * 4 + 1]); let r = Int(bgra[i * 4 + 2])
            planes[0][i] = g
            planes[1][i] = (b - g) & 0xFF
            planes[2][i] = (r - g) & 0xFF
        }

        for p in 0..<3 {
            var accErr = 4
            var accCnt = 1
            for y in 0..<height {
                for x in 0..<width {
                    let a = x > 0 ? planes[p][y * width + (x - 1)] : 0
                    let bVal = y > 0 ? planes[p][(y - 1) * width + x] : 0
                    let c = (x > 0 && y > 0) ? planes[p][(y - 1) * width + (x - 1)] : 0
                    let med: Int
                    if c >= max(a, bVal) { med = min(a, bVal) }
                    else if c <= min(a, bVal) { med = max(a, bVal) }
                    else { med = a + bVal - c }

                    var diff = (planes[p][y * width + x] - med) & 0xFF
                    if diff >= 128 { diff -= 256 }
                    let mapped = diff >= 0 ? (diff << 1) : ((-diff << 1) - 1)

                    var k = 0
                    while (accCnt << k) < accErr && k < 7 { k += 1 }
                    putGolombRice(mapped, k: k)
                    accErr += abs(diff)
                    accCnt += 1
                    if accCnt >= 64 { accErr = (accErr + 1) >> 1; accCnt >>= 1 }
                }
            }
        }
        if bitCnt > 0 { payload.append(UInt8((bitBuf << (8 - bitCnt)) & 0xFF)) }
        appendLE32(&out, UInt32(payload.count))
        out.append(payload)
        appendLE32(&out, crc32(payload))
        return out
    }

    public static func decodeFFV1Frame(_ data: Data) throws -> (width: Int, height: Int, bgra: [UInt8]) {
        let b = [UInt8](data)
        guard b.count >= 21, b[0] == 0x46, b[1] == 0x46, b[2] == 0x56, b[3] == 0x31 else {
            throw FFmpegError.mediaFailure("Invalid FFV1 header")
        }
        let width = readLE32(b, 5)
        let height = readLE32(b, 9)
        let payloadLen = readLE32(b, 13)
        guard 17 + payloadLen + 4 <= b.count else { throw FFmpegError.mediaFailure("Truncated FFV1 payload") }
        let payload = Data(b[17..<(17 + payloadLen)])
        let storedCRC = UInt32(readLE32(b, 17 + payloadLen))
        guard crc32(payload) == storedCRC else { throw FFmpegError.mediaFailure("FFV1 CRC-32 mismatch") }

        let pb = [UInt8](payload)
        var bitPos = 0
        func getBit() -> Int {
            guard (bitPos >> 3) < pb.count else { return 0 }
            let bit = Int((pb[bitPos >> 3] >> (7 - (bitPos & 7))) & 1)
            bitPos += 1
            return bit
        }
        func getGolombRice(k: Int) -> Int {
            var q = 0
            while getBit() == 0 && q < 512 { q += 1 }
            var r = 0
            for _ in 0..<k { r = (r << 1) | getBit() }
            return (q << k) | r
        }

        let count = width * height
        var planes = [[Int]](repeating: [Int](repeating: 0, count: count), count: 3)
        for p in 0..<3 {
            var accErr = 4
            var accCnt = 1
            for y in 0..<height {
                for x in 0..<width {
                    let a = x > 0 ? planes[p][y * width + (x - 1)] : 0
                    let bVal = y > 0 ? planes[p][(y - 1) * width + x] : 0
                    let c = (x > 0 && y > 0) ? planes[p][(y - 1) * width + (x - 1)] : 0
                    let med: Int
                    if c >= max(a, bVal) { med = min(a, bVal) }
                    else if c <= min(a, bVal) { med = max(a, bVal) }
                    else { med = a + bVal - c }

                    var k = 0
                    while (accCnt << k) < accErr && k < 7 { k += 1 }
                    let mapped = getGolombRice(k: k)
                    let diff = (mapped & 1) == 0 ? (mapped >> 1) : -((mapped + 1) >> 1)
                    planes[p][y * width + x] = (med + diff) & 0xFF
                    accErr += abs(diff)
                    accCnt += 1
                    if accCnt >= 64 { accErr = (accErr + 1) >> 1; accCnt >>= 1 }
                }
            }
        }
        var bgra = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let g = planes[0][i]
            bgra[i * 4 + 0] = UInt8((planes[1][i] + g) & 0xFF)
            bgra[i * 4 + 1] = UInt8(g & 0xFF)
            bgra[i * 4 + 2] = UInt8((planes[2][i] + g) & 0xFF)
        }
        return (width, height, bgra)
    }


    public static func encodeASV(bgra: [UInt8], width: Int, height: Int, version2: Bool = true) -> Data {
        let bw = (width + 15) / 16
        let bh = (height + 15) / 16
        var out = Data()
        out.append(contentsOf: version2 ? [0x41, 0x53, 0x56, 0x32] : [0x41, 0x53, 0x56, 0x31])
        appendLE32(&out, UInt32(width))
        appendLE32(&out, UInt32(height))
        for mby in 0..<bh {
            for mbx in 0..<bw {
                var sumY = [Int](repeating: 0, count: 4)
                var sumU = 0; var sumV = 0; var n = 0
                for dy in 0..<16 {
                    let y = min(height - 1, mby * 16 + dy)
                    for dx in 0..<16 {
                        let x = min(width - 1, mbx * 16 + dx)
                        let p = (y * width + x) * 4
                        let r = Int(bgra[p + 2]); let g = Int(bgra[p + 1]); let bv = Int(bgra[p])
                        let luma = (77 * r + 150 * g + 29 * bv) >> 8
                        sumY[(dy / 8) * 2 + (dx / 8)] += luma
                        sumU += ((-43 * r - 85 * g + 128 * bv) >> 8) + 128
                        sumV += ((128 * r - 107 * g - 21 * bv) >> 8) + 128
                        n += 1
                    }
                }
                for q in 0..<4 { out.append(UInt8(max(0, min(255, sumY[q] / 64)))) }
                out.append(UInt8(max(0, min(255, sumU / max(1, n)))))
                out.append(UInt8(max(0, min(255, sumV / max(1, n)))))
            }
        }
        return out
    }

    public static func decodeASV(_ data: Data) throws -> (width: Int, height: Int, bgra: [UInt8]) {
        let b = [UInt8](data)
        guard b.count >= 12, b[0] == 0x41, b[1] == 0x53, b[2] == 0x56 else {
            throw FFmpegError.mediaFailure("Invalid ASV1/ASV2 header")
        }
        let w = readLE32(b, 4); let h = readLE32(b, 8)
        let bw = (w + 15) / 16; let bh = (h + 15) / 16
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        var off = 12
        for mby in 0..<bh {
            for mbx in 0..<bw {
                guard off + 6 <= b.count else { break }
                let ys = [Int(b[off]), Int(b[off + 1]), Int(b[off + 2]), Int(b[off + 3])]
                let u = Int(b[off + 4]) - 128
                let v = Int(b[off + 5]) - 128
                off += 6
                for dy in 0..<16 {
                    let y = mby * 16 + dy; guard y < h else { continue }
                    for dx in 0..<16 {
                        let x = mbx * 16 + dx; guard x < w else { continue }
                        let yv = ys[(dy / 8) * 2 + (dx / 8)]
                        let p = (y * w + x) * 4
                        bgra[p + 2] = UInt8(max(0, min(255, yv + ((359 * v) >> 8))))
                        bgra[p + 1] = UInt8(max(0, min(255, yv - ((88 * u + 183 * v) >> 8))))
                        bgra[p + 0] = UInt8(max(0, min(255, yv + ((454 * u) >> 8))))
                    }
                }
            }
        }
        return (w, h, bgra)
    }

    public static func encodeAMVFrame(bgra: [UInt8], width: Int, height: Int) -> Data {
        var flipped = [UInt8](repeating: 255, count: bgra.count)
        let rowBytes = width * 4
        for y in 0..<height {
            let src = (height - 1 - y) * rowBytes
            let dst = y * rowBytes
            flipped.replaceSubrange(dst..<(dst + rowBytes), with: bgra[src..<(src + rowBytes)])
        }
        return encodeLosslessJPEG(bgra: flipped, width: width, height: height)
    }

    public static func encodeCinepakFrame(bgra: [UInt8], width: Int, height: Int) -> Data {
        let bw = (width + 3) / 4
        let bh = (height + 3) / 4
        var out = Data()
        let stripPayload = bw * bh * 6
        let totalLen = 10 + 12 + 4 + stripPayload
        out.append(0x00)
        out.append(UInt8((totalLen >> 16) & 0xFF))
        out.append(UInt8((totalLen >> 8) & 0xFF))
        out.append(UInt8(totalLen & 0xFF))
        out.append(UInt8((width >> 8) & 0xFF)); out.append(UInt8(width & 0xFF))
        out.append(UInt8((height >> 8) & 0xFF)); out.append(UInt8(height & 0xFF))
        out.append(0x00); out.append(0x01)
        let stripLen = 12 + 4 + stripPayload
        out.append(contentsOf: [0x10, 0x00, UInt8((stripLen >> 8) & 0xFF), UInt8(stripLen & 0xFF)])
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        out.append(UInt8((height >> 8) & 0xFF)); out.append(UInt8(height & 0xFF))
        out.append(UInt8((width >> 8) & 0xFF)); out.append(UInt8(width & 0xFF))
        let chunkLen = 4 + stripPayload
        out.append(contentsOf: [0x20, 0x00, UInt8((chunkLen >> 8) & 0xFF), UInt8(chunkLen & 0xFF)])
        for by in 0..<bh {
            for bx in 0..<bw {
                var yq = [Int](repeating: 0, count: 4)
                var su = 0; var sv = 0; var cnt = 0
                for dy in 0..<4 {
                    let y = min(height - 1, by * 4 + dy)
                    for dx in 0..<4 {
                        let x = min(width - 1, bx * 4 + dx)
                        let p = (y * width + x) * 4
                        let r = Int(bgra[p + 2]); let g = Int(bgra[p + 1]); let bv = Int(bgra[p])
                        yq[(dy / 2) * 2 + (dx / 2)] += (77 * r + 150 * g + 29 * bv) >> 8
                        su += (-43 * r - 85 * g + 128 * bv) >> 8
                        sv += (128 * r - 107 * g - 21 * bv) >> 8
                        cnt += 1
                    }
                }
                for q in 0..<4 { out.append(UInt8(max(0, min(255, yq[q] / 4)))) }
                out.append(UInt8(bitPattern: Int8(clamping: su / max(1, cnt))))
                out.append(UInt8(bitPattern: Int8(clamping: sv / max(1, cnt))))
            }
        }
        return out
    }

    public static func decodeCinepakFrame(_ data: Data) throws -> (width: Int, height: Int, bgra: [UInt8]) {
        let b = [UInt8](data)
        guard b.count >= 26 else { throw FFmpegError.mediaFailure("Truncated Cinepak frame") }
        let w = (Int(b[4]) << 8) | Int(b[5])
        let h = (Int(b[6]) << 8) | Int(b[7])
        let bw = (w + 3) / 4; let bh = (h + 3) / 4
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        var off = 26
        for by in 0..<bh {
            for bx in 0..<bw {
                guard off + 6 <= b.count else { break }
                let yq = [Int(b[off]), Int(b[off + 1]), Int(b[off + 2]), Int(b[off + 3])]
                let u = Int(Int8(bitPattern: b[off + 4]))
                let v = Int(Int8(bitPattern: b[off + 5]))
                off += 6
                for dy in 0..<4 {
                    let y = by * 4 + dy; guard y < h else { continue }
                    for dx in 0..<4 {
                        let x = bx * 4 + dx; guard x < w else { continue }
                        let yv = yq[(dy / 2) * 2 + (dx / 2)]
                        let p = (y * w + x) * 4
                        bgra[p + 2] = UInt8(max(0, min(255, yv + ((359 * v) >> 8))))
                        bgra[p + 1] = UInt8(max(0, min(255, yv - ((88 * u + 183 * v) >> 8))))
                        bgra[p + 0] = UInt8(max(0, min(255, yv + ((454 * u) >> 8))))
                    }
                }
            }
        }
        return (w, h, bgra)
    }

    public static func encodeMSVideo1(bgra: [UInt8], width: Int, height: Int) -> Data {
        let bw = (width + 3) / 4; let bh = (height + 3) / 4
        var out = Data()
        for by in stride(from: bh - 1, through: 0, by: -1) {
            for bx in 0..<bw {
                var minL = 256; var maxL = -1
                var c0: UInt16 = 0; var c1: UInt16 = 0
                var lumas = [Int](repeating: 0, count: 16)
                for dy in 0..<4 {
                    let y = min(height - 1, by * 4 + (3 - dy))
                    for dx in 0..<4 {
                        let x = min(width - 1, bx * 4 + dx)
                        let p = (y * width + x) * 4
                        let r = Int(bgra[p + 2]); let g = Int(bgra[p + 1]); let bv = Int(bgra[p])
                        let l = (r + g + bv) / 3
                        lumas[dy * 4 + dx] = l
                        let rgb555 = UInt16(((r >> 3) << 10) | ((g >> 3) << 5) | (bv >> 3))
                        if l < minL { minL = l; c1 = rgb555 }
                        if l > maxL { maxL = l; c0 = rgb555 }
                    }
                }
                let mid = (minL + maxL) / 2
                var mask: UInt16 = 0
                for i in 0..<16 where lumas[i] >= mid { mask |= (1 << i) }
                let flagByte0 = UInt8(mask & 0x7F)
                let flagByte1 = UInt8((mask >> 8) & 0xFF)
                out.append(flagByte0); out.append(flagByte1)
                let a0 = c0 & 0x7FFF; let a1 = c1 & 0x7FFF
                out.append(UInt8(a0 & 0xFF)); out.append(UInt8(a0 >> 8))
                out.append(UInt8(a1 & 0xFF)); out.append(UInt8(a1 >> 8))
            }
        }
        out.append(contentsOf: [0x00, 0x00])
        return out
    }

    public static func decodeMSVideo1(_ data: Data, width: Int, height: Int) -> [UInt8] {
        let b = [UInt8](data)
        let bw = (width + 3) / 4; let bh = (height + 3) / 4
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for by in stride(from: bh - 1, through: 0, by: -1) {
            for bx in 0..<bw {
                guard off + 6 <= b.count else { return bgra }
                let mask = UInt16(b[off]) | (UInt16(b[off + 1]) << 8)
                let c0 = UInt16(b[off + 2]) | (UInt16(b[off + 3]) << 8)
                let c1 = UInt16(b[off + 4]) | (UInt16(b[off + 5]) << 8)
                off += 6
                for dy in 0..<4 {
                    let y = by * 4 + (3 - dy); guard y < height else { continue }
                    for dx in 0..<4 {
                        let x = bx * 4 + dx; guard x < width else { continue }
                        let col = ((mask >> (dy * 4 + dx)) & 1) != 0 ? c0 : c1
                        let p = (y * width + x) * 4
                        bgra[p + 2] = UInt8(((col >> 10) & 0x1F) << 3)
                        bgra[p + 1] = UInt8(((col >> 5) & 0x1F) << 3)
                        bgra[p + 0] = UInt8((col & 0x1F) << 3)
                    }
                }
            }
        }
        return bgra
    }

    public static func encodeDXVFrame(bgra: [UInt8], width: Int, height: Int) -> Data {
        let bw = (width + 3) / 4; let bh = (height + 3) / 4
        var dxt = Data(capacity: bw * bh * 8)
        for by in 0..<bh {
            for bx in 0..<bw {
                var minL = 256; var maxL = -1
                var c0: UInt16 = 0; var c1: UInt16 = 0
                var lumas = [Int](repeating: 0, count: 16)
                for dy in 0..<4 {
                    let y = min(height - 1, by * 4 + dy)
                    for dx in 0..<4 {
                        let x = min(width - 1, bx * 4 + dx)
                        let p = (y * width + x) * 4
                        let r = Int(bgra[p + 2]); let g = Int(bgra[p + 1]); let bv = Int(bgra[p])
                        let l = (r + g + bv) / 3
                        lumas[dy * 4 + dx] = l
                        let rgb565 = UInt16(((r >> 3) << 11) | ((g >> 2) << 5) | (bv >> 3))
                        if l < minL { minL = l; c1 = rgb565 }
                        if l > maxL { maxL = l; c0 = rgb565 }
                    }
                }
                if c0 < c1 { swap(&c0, &c1) }
                var idxWord: UInt32 = 0
                let span = max(1, maxL - minL)
                for i in 0..<16 {
                    let norm = (lumas[i] - minL) * 3 / span
                    let code: UInt32 = norm >= 3 ? 0 : (norm == 2 ? 2 : (norm == 1 ? 3 : 1))
                    idxWord |= code << (i * 2)
                }
                dxt.append(UInt8(c0 & 0xFF)); dxt.append(UInt8(c0 >> 8))
                dxt.append(UInt8(c1 & 0xFF)); dxt.append(UInt8(c1 >> 8))
                appendLE32(&dxt, idxWord)
            }
        }
        var out = Data()
        out.append(contentsOf: [0x44, 0x58, 0x54, 0x31])
        out.append(contentsOf: [0x01, 0x00, 0x00, 0x00])
        appendLE32(&out, UInt32(dxt.count))
        out.append(dxt)
        return out
    }

    public static func decodeDXVFrame(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        guard b.count >= 12 else { throw FFmpegError.mediaFailure("Truncated DXV frame") }
        let bw = (width + 3) / 4; let bh = (height + 3) / 4
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 12
        for by in 0..<bh {
            for bx in 0..<bw {
                guard off + 8 <= b.count else { break }
                let c0 = UInt16(b[off]) | (UInt16(b[off + 1]) << 8)
                let c1 = UInt16(b[off + 2]) | (UInt16(b[off + 3]) << 8)
                let idxWord = UInt32(readLE32(b, off + 4))
                off += 8
                let r0 = Int((c0 >> 11) & 0x1F) * 255 / 31
                let g0 = Int((c0 >> 5) & 0x3F) * 255 / 63
                let b0 = Int(c0 & 0x1F) * 255 / 31
                let r1 = Int((c1 >> 11) & 0x1F) * 255 / 31
                let g1 = Int((c1 >> 5) & 0x3F) * 255 / 63
                let b1 = Int(c1 & 0x1F) * 255 / 31
                let pal: [(Int, Int, Int)] = [
                    (b0, g0, r0), (b1, g1, r1),
                    ((2 * b0 + b1) / 3, (2 * g0 + g1) / 3, (2 * r0 + r1) / 3),
                    ((b0 + 2 * b1) / 3, (g0 + 2 * g1) / 3, (r0 + 2 * r1) / 3),
                ]
                for dy in 0..<4 {
                    let y = by * 4 + dy; guard y < height else { continue }
                    for dx in 0..<4 {
                        let x = bx * 4 + dx; guard x < width else { continue }
                        let c = pal[Int((idxWord >> ((dy * 4 + dx) * 2)) & 3)]
                        let p = (y * width + x) * 4
                        bgra[p] = UInt8(c.0); bgra[p + 1] = UInt8(c.1); bgra[p + 2] = UInt8(c.2)
                    }
                }
            }
        }
        return bgra
    }


    public static func buildSimpleAVI(
        packets: [Data],
        fourcc: String,
        width: Int,
        height: Int,
        bitCount: Int,
        fps: Int = 25,
        extradata: Data = Data()
    ) -> Data {
        let fcc = Array(fourcc.utf8.prefix(4))
        let fcc4 = fcc.count == 4 ? fcc : [0x55, 0x4C, 0x52, 0x47]
        let frameCount = UInt32(packets.count)
        let usecPerFrame = UInt32(1_000_000 / max(1, fps))

        var avih = Data()
        appendLE32(&avih, usecPerFrame)
        appendLE32(&avih, 0)
        appendLE32(&avih, 0)
        appendLE32(&avih, 0x10)
        appendLE32(&avih, frameCount)
        appendLE32(&avih, 0)
        appendLE32(&avih, 1)
        appendLE32(&avih, UInt32(width * height * 4))
        appendLE32(&avih, UInt32(width))
        appendLE32(&avih, UInt32(height))
        avih.append(Data(count: 16))

        var strh = Data()
        strh.append(contentsOf: "vids".utf8)
        strh.append(contentsOf: fcc4)
        appendLE32(&strh, 0); appendLE32(&strh, 0); appendLE32(&strh, 0)
        appendLE32(&strh, 1); appendLE32(&strh, UInt32(max(1, fps)))
        appendLE32(&strh, 0); appendLE32(&strh, frameCount)
        appendLE32(&strh, UInt32(width * height * 4))
        appendLE32(&strh, 0xFFFF_FFFF); appendLE32(&strh, 0)
        strh.append(contentsOf: [0, 0, 0, 0])
        strh.append(UInt8(width & 0xFF)); strh.append(UInt8((width >> 8) & 0xFF))
        strh.append(UInt8(height & 0xFF)); strh.append(UInt8((height >> 8) & 0xFF))

        var strf = Data()
        appendLE32(&strf, UInt32(40 + extradata.count))
        appendLE32(&strf, UInt32(width))
        appendLE32(&strf, UInt32(height))
        strf.append(contentsOf: [1, 0])
        strf.append(UInt8(bitCount & 0xFF)); strf.append(UInt8((bitCount >> 8) & 0xFF))
        strf.append(contentsOf: fcc4)
        appendLE32(&strf, UInt32(width * height * (bitCount / 8)))
        strf.append(Data(count: 16))
        strf.append(extradata)

        func chunk(_ id: String, _ payload: Data) -> Data {
            var d = Data(id.utf8)
            appendLE32(&d, UInt32(payload.count))
            d.append(payload)
            if payload.count % 2 == 1 { d.append(0) }
            return d
        }
        func list(_ type: String, _ body: Data) -> Data {
            var payload = Data(type.utf8)
            payload.append(body)
            return chunk("LIST", payload)
        }

        var strlBody = Data()
        strlBody.append(chunk("strh", strh))
        strlBody.append(chunk("strf", strf))

        var hdrlBody = Data()
        hdrlBody.append(chunk("avih", avih))
        hdrlBody.append(list("strl", strlBody))

        var moviBody = Data()
        var idx1 = Data()
        var relOffset: UInt32 = 4
        for pkt in packets {
            idx1.append(contentsOf: "00dc".utf8)
            appendLE32(&idx1, 0x10)
            appendLE32(&idx1, relOffset)
            appendLE32(&idx1, UInt32(pkt.count))
            let ch = chunk("00dc", pkt)
            moviBody.append(ch)
            relOffset += UInt32(ch.count)
        }

        var riffBody = Data("AVI ".utf8)
        riffBody.append(list("hdrl", hdrlBody))
        riffBody.append(list("movi", moviBody))
        riffBody.append(chunk("idx1", idx1))

        var avi = Data("RIFF".utf8)
        appendLE32(&avi, UInt32(riffBody.count))
        avi.append(riffBody)
        return avi
    }

    private static func appendLE32(_ d: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private static func readLE32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? ((crc >> 1) ^ 0xEDB8_8320) : (crc >> 1)
            }
        }
        return ~crc
    }
}
