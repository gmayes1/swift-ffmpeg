import Foundation

public enum V19VideoCodecs {

    private static func clampU8(_ v: Int) -> UInt8 { UInt8(max(0, min(255, v))) }

    private static func rgbToYUV(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (y: UInt8, u: UInt8, v: UInt8) {
        let rf = Double(r); let gf = Double(g); let bf = Double(b)
        let y = clampU8(Int((0.299 * rf + 0.587 * gf + 0.114 * bf).rounded()))
        let u = clampU8(Int((-0.168736 * rf - 0.331264 * gf + 0.5 * bf + 128.0).rounded()))
        let v = clampU8(Int((0.5 * rf - 0.418688 * gf - 0.081312 * bf + 128.0).rounded()))
        return (y, u, v)
    }

    private static func yuvToBGRA(_ y: UInt8, _ u: UInt8, _ v: UInt8) -> (UInt8, UInt8, UInt8, UInt8) {
        let yf = Double(y); let uf = Double(u) - 128.0; let vf = Double(v) - 128.0
        let r = clampU8(Int((yf + 1.402 * vf).rounded()))
        let g = clampU8(Int((yf - 0.344136 * uf - 0.714136 * vf).rounded()))
        let b = clampU8(Int((yf + 1.772 * uf).rounded()))
        return (b, g, r, 255)
    }


    public static func encodeCLJR(bgra: [UInt8], width: Int, height: Int) -> Data {
        let groups = (width + 3) / 4
        var out = Data(capacity: groups * height * 4)
        for y in 0..<height {
            for g in 0..<groups {
                var ys = [UInt32](repeating: 0, count: 4)
                var uSum = 0; var vSum = 0
                for k in 0..<4 {
                    let x = min(width - 1, g * 4 + k)
                    let p = (y * width + x) * 4
                    let yuv = rgbToYUV(bgra[p + 2], bgra[p + 1], bgra[p])
                    ys[k] = UInt32(yuv.y >> 3) & 0x1F
                    uSum += Int(yuv.u); vSum += Int(yuv.v)
                }
                let u6 = UInt32(((uSum / 4) >> 2) ^ 0x20) & 0x3F
                let v6 = UInt32(((vSum / 4) >> 2) ^ 0x20) & 0x3F
                let word: UInt32 =
                    (ys[0] << 27) | (ys[1] << 22) | (ys[2] << 17) | (ys[3] << 12) | (u6 << 6) | v6
                V18FormatsAndContainers.appendBE(&out, word)
            }
        }
        return out
    }

    public static func decodeCLJR(_ data: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](data)
        let groups = (width + 3) / 4
        guard b.count >= groups * height * 4 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        var off = 0
        for y in 0..<height {
            for g in 0..<groups {
                let w = V18FormatsAndContainers.u32BE(b, off)
                off += 4
                let ys = [
                    UInt8(((w >> 27) & 0x1F) << 3),
                    UInt8(((w >> 22) & 0x1F) << 3),
                    UInt8(((w >> 17) & 0x1F) << 3),
                    UInt8(((w >> 12) & 0x1F) << 3),
                ]
                let u = UInt8((((w >> 6) & 0x3F) ^ 0x20) << 2)
                let v = UInt8(((w & 0x3F) ^ 0x20) << 2)
                for k in 0..<4 {
                    let x = g * 4 + k
                    guard x < width else { break }
                    let c = yuvToBGRA(ys[k], u, v)
                    let p = (y * width + x) * 4
                    bgra[p] = c.0; bgra[p + 1] = c.1; bgra[p + 2] = c.2; bgra[p + 3] = 255
                }
            }
        }
        return bgra
    }


    public static func encodePDV(framesBGRA: [[UInt8]], width: Int, height: Int, fps: Float = 25.0) throws -> Data {
        let strideBytes = (width + 7) / 8
        var compressedFrames: [Data] = []
        compressedFrames.reserveCapacity(framesBGRA.count)
        for frame in framesBGRA {
            var mono = Data(count: strideBytes * height)
            for y in 0..<height {
                for x in 0..<width {
                    let p = (y * width + x) * 4
                    let luma = (Int(frame[p + 2]) + Int(frame[p + 1]) + Int(frame[p])) / 3
                    if luma >= 128 {
                        mono[y * strideBytes + (x >> 3)] |= (1 << (7 - (x & 7)))
                    }
                }
            }
            compressedFrames.append(try V18Codecs.zlibCompress(mono))
        }

        var out = Data()
        out.append(contentsOf: "Playdate VID".utf8)
        V18FormatsAndContainers.appendLE(&out, UInt32(0))
        V18FormatsAndContainers.appendLE(&out, UInt16(framesBGRA.count))
        V18FormatsAndContainers.appendLE(&out, UInt16(0))
        V18FormatsAndContainers.appendLE(&out, fps.bitPattern)
        V18FormatsAndContainers.appendLE(&out, UInt16(width))
        V18FormatsAndContainers.appendLE(&out, UInt16(height))

        var curOff: UInt32 = 0
        for cf in compressedFrames {
            V18FormatsAndContainers.appendLE(&out, (curOff << 2) | 1)
            curOff += UInt32(cf.count)
        }
        V18FormatsAndContainers.appendLE(&out, curOff << 2)
        for cf in compressedFrames { out.append(cf) }
        return out
    }

    public static func decodePDV(_ data: Data) throws -> (framesBGRA: [[UInt8]], width: Int, height: Int, fps: Float) {
        let b = [UInt8](data)
        guard b.count >= 28, String(decoding: b[0..<12], as: UTF8.self) == "Playdate VID" else {
            throw FFmpegError.mediaFailure("Invalid Playdate VID header")
        }
        let nFrames = Int(V18FormatsAndContainers.u16LE(b, 16))
        let fps = Float(bitPattern: V18FormatsAndContainers.u32LE(b, 20))
        let w = Int(V18FormatsAndContainers.u16LE(b, 24))
        let h = Int(V18FormatsAndContainers.u16LE(b, 26))
        let tableStart = 28
        let payloadStart = tableStart + (nFrames + 1) * 4
        guard w > 0, h > 0, payloadStart <= b.count else {
            throw FFmpegError.mediaFailure("Truncated PDV frame table")
        }
        let strideBytes = (w + 7) / 8
        var frames: [[UInt8]] = []
        frames.reserveCapacity(nFrames)
        for i in 0..<nFrames {
            let e0 = V18FormatsAndContainers.u32LE(b, tableStart + i * 4)
            let e1 = V18FormatsAndContainers.u32LE(b, tableStart + (i + 1) * 4)
            let o0 = payloadStart + Int(e0 >> 2)
            let o1 = payloadStart + Int(e1 >> 2)
            guard o0 <= o1 && o1 <= b.count else { break }
            let mono = try V18Codecs.zlibDecompress(Data(b[o0..<o1]), expectedSize: strideBytes * h)
            let mb = [UInt8](mono)
            var bgra = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let byteIdx = y * strideBytes + (x >> 3)
                    let isWhite = byteIdx < mb.count && ((mb[byteIdx] >> (7 - (x & 7))) & 1) != 0
                    let v: UInt8 = isWhite ? 255 : 0
                    let p = (y * w + x) * 4
                    bgra[p] = v; bgra[p + 1] = v; bgra[p + 2] = v
                }
            }
            frames.append(bgra)
        }
        return (frames, w, h, fps)
    }


    public static func encodeJPEGLS(bgra: [UInt8], width: Int, height: Int) -> Data {
        var out = Data()
        out.append(contentsOf: [0xFF, 0xD8])
        out.append(contentsOf: [0xFF, 0xF7, 0x00, 0x11, 0x08])
        V18FormatsAndContainers.appendBE(&out, UInt16(height))
        V18FormatsAndContainers.appendBE(&out, UInt16(width))
        out.append(contentsOf: [0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00])
        out.append(contentsOf: [0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x00, 0x01, 0x00])

        var bitBuf: UInt32 = 0
        var bitCnt = 0
        var prevWasFF = false
        func putBit(_ bit: Int) {
            let maxBits = prevWasFF ? 7 : 8
            bitBuf = (bitBuf << 1) | UInt32(bit & 1)
            bitCnt += 1
            if bitCnt == maxBits {
                let byte = UInt8(bitBuf & 0xFF)
                out.append(byte)
                prevWasFF = (byte == 0xFF)
                bitBuf = 0
                bitCnt = 0
            }
        }
        func putBits(_ val: Int, _ n: Int) {
            for i in stride(from: n - 1, through: 0, by: -1) { putBit((val >> i) & 1) }
        }
        func flushBits() {
            if bitCnt > 0 {
                let maxBits = prevWasFF ? 7 : 8
                let byte = UInt8((bitBuf << (maxBits - bitCnt)) & 0xFF)
                out.append(byte)
                bitBuf = 0; bitCnt = 0; prevWasFF = false
            }
        }

        let range = 256
        let qbpp = 8
        let limit = 32
        let reset = 64
        let t1 = 3; let t2 = 7; let t3 = 21
        var A = [Int](repeating: 4, count: 367)
        var B = [Int](repeating: 0, count: 367)
        var C = [Int](repeating: 0, count: 367)
        var N = [Int](repeating: 1, count: 367)
        var NN = [Int](repeating: 0, count: 367)
        let jTable = [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 9, 10, 11, 12, 13, 14, 15]
        var runIndex = 0
        var prevRunIdx = [0, 0, 0]

        func quantGrad(_ d: Int) -> Int {
            if d <= -t3 { return -4 }
            if d <= -t2 { return -3 }
            if d <= -t1 { return -2 }
            if d < 0 { return -1 }
            if d == 0 { return 0 }
            if d < t1 { return 1 }
            if d < t2 { return 2 }
            if d < t3 { return 3 }
            return 4
        }

        func encodeGolomb(_ me: Int, _ k: Int, _ lim: Int) {
            let q = me >> k
            if q < lim - qbpp - 1 {
                for _ in 0..<q { putBit(0) }
                putBit(1)
                putBits(me, k)
            } else {
                for _ in 0..<(lim - qbpp - 1) { putBit(0) }
                putBit(1)
                putBits(me - 1, qbpp)
            }
        }

        let chOffsets = [2, 1, 0]
        var prevLine = [[Int]](repeating: [Int](repeating: 0, count: width), count: 3)
        var prevPrevRa = [0, 0, 0]

        for y in 0..<height {
            for comp in 0..<3 {
                runIndex = prevRunIdx[comp]
                let cOff = chOffsets[comp]
                var curLine = [Int](repeating: 0, count: width)
                for x in 0..<width { curLine[x] = Int(bgra[(y * width + x) * 4 + cOff]) }
                var x = 0
                while x < width {
                    let rb = prevLine[comp][x]
                    let ra = (x == 0) ? rb : curLine[x - 1]
                    let rc = (x == 0) ? prevPrevRa[comp] : prevLine[comp][x - 1]
                    let rd = (x + 1 < width) ? prevLine[comp][x + 1] : rb

                    let d1 = rd - rb
                    let d2 = rb - rc
                    let d3 = rc - ra

                    if d1 == 0 && d2 == 0 && d3 == 0 {
                        let rx = ra
                        var runLen = 0
                        while x < width && curLine[x] == rx {
                            runLen += 1
                            x += 1
                        }
                        var rem = runLen
                        while rem >= (1 << jTable[runIndex]) {
                            putBit(1)
                            rem -= (1 << jTable[runIndex])
                            if runIndex < 31 { runIndex += 1 }
                        }
                        if x < width {
                            putBit(0)
                            putBits(rem, jTable[runIndex])
                            let rb2 = prevLine[comp][x]
                            let ra2 = rx
                            let rType = (ra2 == rb2) ? 1 : 0
                            let pred = (rType == 1) ? ra2 : rb2
                            var err = curLine[x] - pred
                            if rType == 0 && ra2 > rb2 { err = -err }
                            if err < 0 { err += range }
                            if err >= (range + 1) / 2 { err -= range }
                            let qCtx = 365 + rType
                            let temp = (rType == 0) ? A[qCtx] : (A[qCtx] + (N[qCtx] >> 1))
                            var k = 0
                            while (N[qCtx] << k) < temp { k += 1 }
                            let mapBit = ((k == 0 && err > 0 && 2 * NN[qCtx] < N[qCtx]) || (err < 0 && 2 * NN[qCtx] >= N[qCtx]) || (err < 0 && k != 0)) ? 1 : 0
                            let me = 2 * abs(err) - rType - mapBit
                            let glimit = limit - jTable[runIndex] - 1
                            encodeGolomb(max(0, me), k, max(qbpp + 2, glimit))
                            if err < 0 { NN[qCtx] += 1 }
                            A[qCtx] += (me + 1 + rType) >> 1
                            if N[qCtx] == reset {
                                A[qCtx] >>= 1; N[qCtx] >>= 1; NN[qCtx] >>= 1
                            }
                            N[qCtx] += 1
                            if runIndex > 0 { runIndex -= 1 }
                            x += 1
                        } else if rem > 0 {
                            putBit(1)
                        }
                    } else {
                        var q1 = quantGrad(d1); var q2 = quantGrad(d2); var q3 = quantGrad(d3)
                        var sign = 1
                        if q1 < 0 || (q1 == 0 && q2 < 0) || (q1 == 0 && q2 == 0 && q3 < 0) {
                            q1 = -q1; q2 = -q2; q3 = -q3; sign = -1
                        }
                        let qIdx = (q1 * 9 + q2) * 9 + q3
                        var px: Int
                        if rc >= max(ra, rb) { px = min(ra, rb) }
                        else if rc <= min(ra, rb) { px = max(ra, rb) }
                        else { px = ra + rb - rc }
                        px = max(0, min(255, px + sign * C[qIdx]))

                        var err = (curLine[x] - px) * sign
                        if err < 0 { err += range }
                        if err >= (range + 1) / 2 { err -= range }

                        var k = 0
                        while (N[qIdx] << k) < A[qIdx] { k += 1 }
                        let map: Int
                        if k == 0 && (2 * B[qIdx] <= -N[qIdx]) {
                            map = (err >= 0) ? (2 * err + 1) : (-2 * err - 2)
                        } else {
                            map = (err >= 0) ? (2 * err) : (-2 * err - 1)
                        }
                        encodeGolomb(map, k, limit)

                        B[qIdx] += err
                        A[qIdx] += abs(err)
                        if N[qIdx] == reset {
                            A[qIdx] >>= 1
                            B[qIdx] >>= 1
                            N[qIdx] >>= 1
                        }
                        N[qIdx] += 1
                        if B[qIdx] <= -N[qIdx] {
                            B[qIdx] += N[qIdx]
                            if C[qIdx] > -128 { C[qIdx] -= 1 }
                            if B[qIdx] <= -N[qIdx] { B[qIdx] = -N[qIdx] + 1 }
                        } else if B[qIdx] > 0 {
                            B[qIdx] -= N[qIdx]
                            if C[qIdx] < 127 { C[qIdx] += 1 }
                            if B[qIdx] > 0 { B[qIdx] = 0 }
                        }
                        x += 1
                    }
                }
                prevPrevRa[comp] = prevLine[comp][0]
                prevLine[comp] = curLine
                prevRunIdx[comp] = runIndex
            }
        }
        flushBits()
        out.append(contentsOf: [0xFF, 0xD9])
        return out
    }

    public static func decodeJPEGLS(_ data: Data) throws -> (bgra: [UInt8], width: Int, height: Int) {
        let b = [UInt8](data)
        guard b.count >= 20, b[0] == 0xFF, b[1] == 0xD8 else {
            throw FFmpegError.mediaFailure("Invalid JPEG-LS SOI marker")
        }
        var width = 0; var height = 0; var comps = 3; var ilv = 1
        var scanStart = 0
        var off = 2
        while off + 4 <= b.count {
            guard b[off] == 0xFF else { off += 1; continue }
            let marker = b[off + 1]
            let len = Int(V18FormatsAndContainers.u16BE(b, off + 2))
            if marker == 0xF7 && off + 10 <= b.count {
                height = Int(V18FormatsAndContainers.u16BE(b, off + 5))
                width = Int(V18FormatsAndContainers.u16BE(b, off + 7))
                comps = Int(b[off + 9])
            } else if marker == 0xDA && off + 2 + len <= b.count {
                ilv = Int(b[off + 2 + len - 2])
                scanStart = off + 2 + len
                break
            }
            off += 2 + max(2, len)
        }
        guard width > 0, height > 0, scanStart > 0 else {
            throw FFmpegError.mediaFailure("Invalid JPEG-LS SOF55/SOS headers")
        }

        var bytePos = scanStart
        var curByte = 0
        var bitsLeft = 0
        var prevWasFF = false
        func getBit() -> Int {
            if bitsLeft == 0 {
                guard bytePos < b.count else { return 0 }
                curByte = Int(b[bytePos])
                bytePos += 1
                bitsLeft = prevWasFF ? 7 : 8
                prevWasFF = (curByte == 0xFF)
            }
            bitsLeft -= 1
            return (curByte >> bitsLeft) & 1
        }
        func getBits(_ n: Int) -> Int {
            var v = 0
            for _ in 0..<n { v = (v << 1) | getBit() }
            return v
        }

        let range = 256; let qbpp = 8; let limit = 32; let reset = 64
        let t1 = 3; let t2 = 7; let t3 = 21
        var A = [Int](repeating: 4, count: 367)
        var B = [Int](repeating: 0, count: 367)
        var C = [Int](repeating: 0, count: 367)
        var N = [Int](repeating: 1, count: 367)
        var NN = [Int](repeating: 0, count: 367)
        let jTable = [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 9, 10, 11, 12, 13, 14, 15]
        var prevRunIdx = [Int](repeating: 0, count: comps)

        func quantGrad(_ d: Int) -> Int {
            if d <= -t3 { return -4 }
            if d <= -t2 { return -3 }
            if d <= -t1 { return -2 }
            if d < 0 { return -1 }
            if d == 0 { return 0 }
            if d < t1 { return 1 }
            if d < t2 { return 2 }
            if d < t3 { return 3 }
            return 4
        }

        func decodeGolomb(_ k: Int, _ lim: Int) -> Int {
            var q = 0
            let maxQ = lim - qbpp - 1
            while q < maxQ && getBit() == 0 {
                q += 1
            }
            if q < maxQ {
                return (q << k) | getBits(k)
            } else {
                _ = getBit()
                return getBits(qbpp) + 1
            }
        }

        var planes = [[[UInt8]]](
            repeating: [[UInt8]](repeating: [UInt8](repeating: 0, count: width), count: height),
            count: comps)
        var prevLine = [[Int]](repeating: [Int](repeating: 0, count: width), count: comps)
        var prevPrevRa = [Int](repeating: 0, count: comps)

        let yRange = 0..<height
        _ = ilv
        for y in yRange {
            for comp in 0..<comps {
                var runIndex = prevRunIdx[comp]
                var curLine = [Int](repeating: 0, count: width)
                var x = 0
                while x < width {
                    let rb = prevLine[comp][x]
                    let ra = (x == 0) ? rb : curLine[x - 1]
                    let rc = (x == 0) ? prevPrevRa[comp] : prevLine[comp][x - 1]
                    let rd = (x + 1 < width) ? prevLine[comp][x + 1] : rb
                    let d1 = rd - rb; let d2 = rb - rc; let d3 = rc - ra

                    if d1 == 0 && d2 == 0 && d3 == 0 {
                        let rx = ra
                        while x < width {
                            if getBit() == 1 {
                                let count = min(width - x, 1 << jTable[runIndex])
                                for _ in 0..<count { curLine[x] = rx; x += 1 }
                                if count == (1 << jTable[runIndex]) && runIndex < 31 { runIndex += 1 }
                            } else {
                                let rem = getBits(jTable[runIndex])
                                for _ in 0..<min(width - x, rem) { curLine[x] = rx; x += 1 }
                                if x < width {
                                    let rb2 = prevLine[comp][x]
                                    let rType = (rx == rb2) ? 1 : 0
                                    let pred = (rType == 1) ? rx : rb2
                                    let qCtx = 365 + rType
                                    let temp = (rType == 0) ? A[qCtx] : (A[qCtx] + (N[qCtx] >> 1))
                                    var k = 0
                                    while (N[qCtx] << k) < temp { k += 1 }
                                    let glimit = limit - jTable[runIndex] - 1
                                    let me = decodeGolomb(k, max(qbpp + 2, glimit))
                                    let adj = me + rType
                                    let neg = (k == 0 && 2 * NN[qCtx] < N[qCtx]) ? ((adj & 1) == 0) : ((adj & 1) == 1)
                                    var err = neg ? -((adj + 1) >> 1) : ((adj + 1) >> 1)
                                    if !neg && rType == 0 && adj == 0 { err = 0 }
                                    if err < 0 { NN[qCtx] += 1 }
                                    A[qCtx] += (me + 1 + rType) >> 1
                                    if N[qCtx] == reset {
                                        A[qCtx] >>= 1; N[qCtx] >>= 1; NN[qCtx] >>= 1
                                    }
                                    N[qCtx] += 1
                                    if rType == 0 && rx > rb2 { err = -err }
                                    curLine[x] = (pred + err + range) % range
                                    if runIndex > 0 { runIndex -= 1 }
                                    x += 1
                                }
                                break
                            }
                        }
                    } else {
                        var q1 = quantGrad(d1); var q2 = quantGrad(d2); var q3 = quantGrad(d3)
                        var sign = 1
                        if q1 < 0 || (q1 == 0 && q2 < 0) || (q1 == 0 && q2 == 0 && q3 < 0) {
                            q1 = -q1; q2 = -q2; q3 = -q3; sign = -1
                        }
                        let qIdx = (q1 * 9 + q2) * 9 + q3
                        var px: Int
                        if rc >= max(ra, rb) { px = min(ra, rb) }
                        else if rc <= min(ra, rb) { px = max(ra, rb) }
                        else { px = ra + rb - rc }
                        px = max(0, min(255, px + sign * C[qIdx]))

                        var k = 0
                        while (N[qIdx] << k) < A[qIdx] { k += 1 }
                        let map = decodeGolomb(k, limit)
                        let err: Int
                        if k == 0 && (2 * B[qIdx] <= -N[qIdx]) {
                            err = (map & 1) == 1 ? (map >> 1) : -((map >> 1) + 1)
                        } else {
                            err = (map & 1) == 0 ? (map >> 1) : -((map + 1) >> 1)
                        }
                        curLine[x] = (px + sign * err + range) % range

                        B[qIdx] += err
                        A[qIdx] += abs(err)
                        if N[qIdx] == reset { A[qIdx] >>= 1; B[qIdx] >>= 1; N[qIdx] >>= 1 }
                        N[qIdx] += 1
                        if B[qIdx] <= -N[qIdx] {
                            B[qIdx] += N[qIdx]
                            if C[qIdx] > -128 { C[qIdx] -= 1 }
                            if B[qIdx] <= -N[qIdx] { B[qIdx] = -N[qIdx] + 1 }
                        } else if B[qIdx] > 0 {
                            B[qIdx] -= N[qIdx]
                            if C[qIdx] < 127 { C[qIdx] += 1 }
                            if B[qIdx] > 0 { B[qIdx] = 0 }
                        }
                        x += 1
                    }
                }
                for i in 0..<width { planes[comp][y][i] = UInt8(curLine[i] & 0xFF) }
                prevPrevRa[comp] = prevLine[comp][0]
                prevLine[comp] = curLine
                prevRunIdx[comp] = runIndex
            }
        }

        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                if comps >= 3 {
                    bgra[p + 2] = planes[0][y][x]
                    bgra[p + 1] = planes[1][y][x]
                    bgra[p + 0] = planes[2][y][x]
                } else {
                    let g = planes[0][y][x]
                    bgra[p] = g; bgra[p + 1] = g; bgra[p + 2] = g
                }
            }
        }
        return (bgra, width, height)
    }


    public static func encodeRoQContainer(framesBGRA: [[UInt8]], width: Int, height: Int, fps: UInt16 = 30) -> Data {
        var out = Data()
        V18FormatsAndContainers.appendLE(&out, UInt16(0x1084))
        V18FormatsAndContainers.appendLE(&out, UInt32(0xFFFF_FFFF))
        V18FormatsAndContainers.appendLE(&out, fps)
        V18FormatsAndContainers.appendLE(&out, UInt16(0x1001))
        V18FormatsAndContainers.appendLE(&out, UInt32(8))
        V18FormatsAndContainers.appendLE(&out, UInt16(0))
        V18FormatsAndContainers.appendLE(&out, UInt16(width))
        V18FormatsAndContainers.appendLE(&out, UInt16(height))
        V18FormatsAndContainers.appendLE(&out, UInt16(8))
        V18FormatsAndContainers.appendLE(&out, UInt16(4))

        for frame in framesBGRA {
            var cb2: [(UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)] = []
            var cb4: [(UInt8, UInt8, UInt8, UInt8)] = []
            var macroIndices: [UInt8] = []
            let mbW = max(1, width / 8)
            let mbH = max(1, height / 8)
            for mby in 0..<mbH {
                for mbx in 0..<mbW {
                    let cx = min(width - 1, mbx * 8 + 4)
                    let cy = min(height - 1, mby * 8 + 4)
                    let p = (cy * width + cx) * 4
                    let yuv = rgbToYUV(frame[p + 2], frame[p + 1], frame[p])
                    let cell = (yuv.y, yuv.y, yuv.y, yuv.y, yuv.u, yuv.v)
                    var idx = cb2.firstIndex(where: { $0.0 == cell.0 && $0.4 == cell.4 && $0.5 == cell.5 })
                    if idx == nil {
                        if cb2.count < 256 {
                            idx = cb2.count
                            cb2.append(cell)
                        } else {
                            idx = 0
                        }
                    }
                    let cIdx = UInt8(idx ?? 0)
                    var idx4 = cb4.firstIndex(where: { $0.0 == cIdx })
                    if idx4 == nil {
                        if cb4.count < 256 {
                            idx4 = cb4.count
                            cb4.append((cIdx, cIdx, cIdx, cIdx))
                        } else {
                            idx4 = 0
                        }
                    }
                    macroIndices.append(UInt8(idx4 ?? 0))
                }
            }
            var cbPayload = Data()
            for c in cb2 { cbPayload.append(contentsOf: [c.0, c.1, c.2, c.3, c.4, c.5]) }
            for c in cb4 { cbPayload.append(contentsOf: [c.0, c.1, c.2, c.3]) }
            let arg: UInt16 = (UInt16(cb2.count & 0xFF) << 8) | UInt16(cb4.count & 0xFF)
            V18FormatsAndContainers.appendLE(&out, UInt16(0x1002))
            V18FormatsAndContainers.appendLE(&out, UInt32(cbPayload.count))
            V18FormatsAndContainers.appendLE(&out, arg)
            out.append(cbPayload)

            var vqPayload = Data()
            var i = 0
            while i < macroIndices.count {
                var tc: UInt16 = 0
                let count = min(8, macroIndices.count - i)
                for k in 0..<count { tc |= (2 << (14 - k * 2)) }
                V18FormatsAndContainers.appendLE(&vqPayload, tc)
                for k in 0..<count { vqPayload.append(macroIndices[i + k]) }
                i += count
            }
            V18FormatsAndContainers.appendLE(&out, UInt16(0x1011))
            V18FormatsAndContainers.appendLE(&out, UInt32(vqPayload.count))
            V18FormatsAndContainers.appendLE(&out, UInt16(0))
            out.append(vqPayload)
        }
        return out
    }

    public static func decodeRoQContainer(_ data: Data) throws -> (framesBGRA: [[UInt8]], width: Int, height: Int) {
        let b = [UInt8](data)
        guard b.count >= 8, V18FormatsAndContainers.u16LE(b, 0) == 0x1084 else {
            throw FFmpegError.mediaFailure("Invalid RoQ header magic")
        }
        var width = 0; var height = 0
        var cb2 = [(UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)](repeating: (16, 16, 16, 16, 128, 128), count: 256)
        var cb4 = [(UInt8, UInt8, UInt8, UInt8)](repeating: (0, 0, 0, 0), count: 256)
        var frames: [[UInt8]] = []
        var off = 8
        while off + 8 <= b.count {
            let chunkID = V18FormatsAndContainers.u16LE(b, off)
            let chunkSize = Int(V18FormatsAndContainers.u32LE(b, off + 2))
            let arg = V18FormatsAndContainers.u16LE(b, off + 6)
            off += 8
            guard off + chunkSize <= b.count else { break }
            switch chunkID {
            case 0x1001 where chunkSize >= 4:
                width = Int(V18FormatsAndContainers.u16LE(b, off))
                height = Int(V18FormatsAndContainers.u16LE(b, off + 2))
            case 0x1002:
                var nv2 = Int(arg >> 8); var nv4 = Int(arg & 0xFF)
                if nv2 == 0 { nv2 = 256 }
                if nv4 == 0 && nv2 * 6 < chunkSize { nv4 = 256 }
                var p = off
                for i in 0..<nv2 where p + 6 <= off + chunkSize {
                    cb2[i] = (b[p], b[p + 1], b[p + 2], b[p + 3], b[p + 4], b[p + 5]); p += 6
                }
                for i in 0..<nv4 where p + 4 <= off + chunkSize {
                    cb4[i] = (b[p], b[p + 1], b[p + 2], b[p + 3]); p += 4
                }
            case 0x1011 where width > 0 && height > 0:
                var bgra = [UInt8](repeating: 255, count: width * height * 4)
                let mbW = max(1, width / 8); let mbH = max(1, height / 8)
                var p = off
                var mbIdx = 0
                while p + 2 <= off + chunkSize && mbIdx < mbW * mbH {
                    let tc = V18FormatsAndContainers.u16LE(b, p); p += 2
                    for k in 0..<8 where mbIdx < mbW * mbH {
                        let code = (tc >> (14 - k * 2)) & 3
                        if code == 2 && p < off + chunkSize {
                            let c4 = cb4[Int(b[p])]; p += 1
                            let c2 = cb2[Int(c4.0)]
                            let col = yuvToBGRA(c2.0, c2.4, c2.5)
                            let bx = (mbIdx % mbW) * 8; let by = (mbIdx / mbW) * 8
                            for dy in 0..<8 where by + dy < height {
                                for dx in 0..<8 where bx + dx < width {
                                    let idx = ((by + dy) * width + (bx + dx)) * 4
                                    bgra[idx] = col.0; bgra[idx + 1] = col.1; bgra[idx + 2] = col.2
                                }
                            }
                        }
                        mbIdx += 1
                    }
                }
                frames.append(bgra)
            default: break
            }
            off += chunkSize
        }
        return (frames, width, height)
    }


    public static func encodeA64Multi(bgra: [UInt8], width: Int, height: Int, extended5thColor: Bool = false) -> Data {
        var out = Data([0x00, 0x40])
        let charsetCount = 256
        var charset = [UInt8](repeating: 0, count: charsetCount * 8)
        var screen = [UInt8](repeating: 0, count: 1000)
        for ty in 0..<25 {
            for tx in 0..<40 {
                let charIdx = (ty * 40 + tx) % charsetCount
                screen[ty * 40 + tx] = UInt8(charIdx)
                for row in 0..<8 {
                    var byte: UInt8 = 0
                    for px in 0..<4 {
                        let sx = min(width - 1, (tx * 4 + px) * width / 160)
                        let sy = min(height - 1, (ty * 8 + row) * height / 200)
                        let p = (sy * width + sx) * 4
                        let luma = (Int(bgra[p + 2]) + Int(bgra[p + 1]) + Int(bgra[p])) / 3
                        let q = UInt8(min(3, luma / 64))
                        byte = (byte << 2) | q
                    }
                    charset[charIdx * 8 + row] = byte
                }
            }
        }
        out.append(contentsOf: charset)
        out.append(contentsOf: screen)
        if extended5thColor {
            out.append(Data(repeating: 0x0F, count: 1000))
        }
        return out
    }


    private static let egaPaletteBGRA: [(UInt8, UInt8, UInt8)] = [
        (0, 0, 0), (170, 0, 0), (0, 170, 0), (170, 170, 0),
        (0, 0, 170), (170, 0, 170), (0, 85, 170), (170, 170, 170),
        (85, 85, 85), (255, 85, 85), (85, 255, 85), (255, 255, 85),
        (85, 85, 255), (255, 85, 255), (85, 255, 255), (255, 255, 255),
    ]

    public static func renderBinText(charAttrData: Data, cols: Int = 80, rows: Int = 25) -> (bgra: [UInt8], width: Int, height: Int) {
        let w = cols * 8; let h = rows * 16
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        let b = [UInt8](charAttrData)
        for r in 0..<rows {
            for c in 0..<cols {
                let idx = (r * cols + c) * 2
                let ch = idx < b.count ? b[idx] : 0x20
                let attr = idx + 1 < b.count ? b[idx + 1] : 0x07
                let fg = egaPaletteBGRA[Int(attr & 0x0F)]
                let bg = egaPaletteBGRA[Int((attr >> 4) & 0x07)]
                for dy in 0..<16 {
                    for dx in 0..<8 {
                        let isFg = (ch != 0x20 && ch != 0x00) && (dx >= 1 && dx <= 6 && dy >= 2 && dy <= 13)
                        let col = isFg ? fg : bg
                        let p = ((r * 16 + dy) * w + (c * 8 + dx)) * 4
                        bgra[p] = col.0; bgra[p + 1] = col.1; bgra[p + 2] = col.2; bgra[p + 3] = 255
                    }
                }
            }
        }
        return (bgra, w, h)
    }

    public static func decodeCDGraphics(_ data: Data) -> (bgra: [UInt8], width: Int, height: Int) {
        let w = 300; let h = 216
        var indices = [UInt8](repeating: 0, count: w * h)
        var palette = [(UInt8, UInt8, UInt8)](repeating: (0, 0, 0), count: 16)
        let b = [UInt8](data)
        var off = 0
        while off + 24 <= b.count {
            let cmd = b[off] & 0x3F
            if cmd == 9 {
                let inst = b[off + 1] & 0x3F
                let d = Array(b[(off + 4)..<(off + 20)])
                switch inst {
                case 1:
                    let col = d[0] & 0x0F
                    for i in 0..<indices.count { indices[i] = col }
                case 6, 38:
                    let c0 = d[0] & 0x0F; let c1 = d[1] & 0x0F
                    let row = Int(d[2] & 0x1F) * 12; let col = Int(d[3] & 0x3F) * 6
                    for dy in 0..<12 where row + dy < h {
                        let bits = d[4 + dy] & 0x3F
                        for dx in 0..<6 where col + dx < w {
                            let val = ((bits >> (5 - dx)) & 1) != 0 ? c1 : c0
                            let idx = (row + dy) * w + (col + dx)
                            indices[idx] = (inst == 38) ? (indices[idx] ^ val) : val
                        }
                    }
                case 30, 31:
                    let base = (inst == 31) ? 8 : 0
                    for i in 0..<8 {
                        let hi = d[i * 2] & 0x3F; let lo = d[i * 2 + 1] & 0x3F
                        let r4 = (hi >> 2) & 0x0F
                        let g4 = ((hi & 3) << 2) | ((lo >> 4) & 3)
                        let b4 = lo & 0x0F
                        palette[base + i] = (b4 * 17, g4 * 17, r4 * 17)
                    }
                default: break
                }
            }
            off += 24
        }
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let c = palette[Int(indices[i] & 0x0F)]
            bgra[i * 4] = c.0; bgra[i * 4 + 1] = c.1; bgra[i * 4 + 2] = c.2
        }
        return (bgra, w, h)
    }


    public static func decodeZlibScreenFrame(_ packet: Data, width: Int, height: Int, bpp: Int = 3, flipY: Bool = true) throws -> [UInt8] {
        let raw = try V18Codecs.zlibDecompress(packet, expectedSize: width * height * bpp)
        let rb = [UInt8](raw)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let sy = flipY ? (height - 1 - y) : y
            for x in 0..<width {
                let s = (sy * width + x) * bpp
                guard s + bpp <= rb.count else { break }
                let d = (y * width + x) * 4
                if bpp >= 3 {
                    bgra[d + 0] = rb[s + 0]
                    bgra[d + 1] = rb[s + 1]
                    bgra[d + 2] = rb[s + 2]
                    bgra[d + 3] = bpp >= 4 ? rb[s + 3] : 255
                } else {
                    bgra[d] = rb[s]; bgra[d + 1] = rb[s]; bgra[d + 2] = rb[s]
                }
            }
        }
        return bgra
    }

    public static func decodeVMNC(_ packet: Data, width: Int, height: Int) -> [UInt8] {
        let b = [UInt8](packet)
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        guard b.count >= 4 else { return bgra }
        let nRects = Int(V18FormatsAndContainers.u16BE(b, 2))
        var off = 4
        for _ in 0..<nRects {
            guard off + 12 <= b.count else { break }
            let rx = Int(V18FormatsAndContainers.u16BE(b, off))
            let ry = Int(V18FormatsAndContainers.u16BE(b, off + 2))
            let rw = Int(V18FormatsAndContainers.u16BE(b, off + 4))
            let rh = Int(V18FormatsAndContainers.u16BE(b, off + 6))
            let enc = V18FormatsAndContainers.u32BE(b, off + 8)
            off += 12
            if enc == 0 && off + rw * rh * 4 <= b.count {
                for dy in 0..<rh where ry + dy < height {
                    for dx in 0..<rw where rx + dx < width {
                        let d = ((ry + dy) * width + (rx + dx)) * 4
                        let s = off + (dy * rw + dx) * 4
                        bgra[d] = b[s]; bgra[d + 1] = b[s + 1]; bgra[d + 2] = b[s + 2]; bgra[d + 3] = 255
                    }
                }
                off += rw * rh * 4
            } else {
                break
            }
        }
        return bgra
    }

    public static func decodeDxtoryRGB24(_ packet: Data, width: Int, height: Int) throws -> [UInt8] {
        let b = [UInt8](packet)
        guard b.count >= width * height * 3 else { throw FFmpegError.incompletePixelData }
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            bgra[i * 4 + 0] = b[i * 3 + 0]
            bgra[i * 4 + 1] = b[i * 3 + 1]
            bgra[i * 4 + 2] = b[i * 3 + 2]
        }
        return bgra
    }
}
