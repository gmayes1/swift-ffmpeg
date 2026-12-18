import Accelerate
import Foundation

public enum V19AudioCodecs {


    private static let sbcProto8: [Double] = [
        0.00000000e+00, 5.36548976e-04, 1.49188357e-03, 2.73370904e-03,
        3.83720193e-03, 3.89205149e-03, 1.86581691e-03, -3.06012286e-03,
        1.09137620e-02, 2.04385087e-02, 2.88757392e-02, 3.21939290e-02,
        2.58767811e-02, 6.13245186e-03, -2.88217274e-02, -7.76463494e-02,
        1.35593274e-01, 1.94987841e-01, 2.46636662e-01, 2.81828203e-01,
        2.94315332e-01, 2.81828203e-01, 2.46636662e-01, 1.94987841e-01,
        -1.35593274e-01, -7.76463494e-02, -2.88217274e-02, 6.13245186e-03,
        2.58767811e-02, 3.21939290e-02, 2.88757392e-02, 2.04385087e-02,
        -1.09137620e-02, -3.06012286e-03, 1.86581691e-03, 3.89205149e-03,
        3.83720193e-03, 2.73370904e-03, 1.49188357e-03, 5.36548976e-04,
    ]

    private static let sbcCRC8Table: [UInt8] = {
        var tab = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt8(i)
            for _ in 0..<8 {
                c = (c & 0x80) != 0 ? ((c << 1) ^ 0x1D) : (c << 1)
            }
            tab[i] = c
        }
        return tab
    }()

    public static func sbcCRC8(headerBytes: [UInt8], bitCount: Int) -> UInt8 {
        var crc: UInt8 = 0x0F
        let fullBytes = bitCount / 8
        for i in 0..<fullBytes {
            crc = sbcCRC8Table[Int(crc ^ headerBytes[i])]
        }
        let remBits = bitCount % 8
        if remBits > 0 && fullBytes < headerBytes.count {
            var b = headerBytes[fullBytes]
            for _ in 0..<remBits {
                let bit = ((crc ^ b) & 0x80) != 0
                crc <<= 1
                if bit { crc ^= 0x1D }
                b <<= 1
            }
        }
        return crc
    }

    public static func encodeSBC(
        samples: [Int16],
        sampleRate: Int = 48_000,
        channels: Int = 2,
        bitpool: Int = 35
    ) -> Data {
        let ch = max(1, min(2, channels))
        let subbands = 8
        let blocks = 16
        let srCode: UInt8
        switch sampleRate {
        case 16_000: srCode = 0
        case 32_000: srCode = 1
        case 44_100: srCode = 2
        default: srCode = 3
        }
        let modeCode: UInt8 = (ch == 1) ? 0 : 2
        let allocCode: UInt8 = 1
        let bp = UInt8(max(8, min(64, bitpool)))
        let framesPerSBCFrame = blocks * subbands

        var rawC = [Double](repeating: 0, count: 80)
        var sumC = 0.0
        for n in 0..<80 {
            let x = Double(n) - 39.5
            let sinc = abs(x) < 1e-9 ? 1.0 : sin(.pi * 1.16 * x / 16.0) / (.pi * 1.16 * x / 16.0)
            let w = 0.54 - 0.46 * cos(2.0 * .pi * Double(n) / 79.0)
            rawC[n] = sinc * w
            sumC += rawC[n]
        }
        var C = [Double](repeating: 0, count: 80)
        for n in 0..<80 {
            let flip: Double = ((n / 16) % 2 == 1) ? -1.0 : 1.0
            C[n] = (2.0 * rawC[n] / sumC) * flip
        }
        var cosMat = [[Double]](repeating: [Double](repeating: 0, count: 16), count: 8)
        for k in 0..<8 {
            for i in 0..<16 {
                cosMat[k][i] = cos((Double(k) + 0.5) * (Double(i) - 4.0) * .pi / 8.0)
            }
        }

        var xBuf = [[Double]](repeating: [Double](repeating: 0, count: 80), count: ch)
        let totalFrames = samples.count / ch
        var out = Data()
        var pos = 0

        while pos < totalFrames {
            var sbSamples = [[[Double]]](
                repeating: [[Double]](repeating: [Double](repeating: 0, count: subbands), count: blocks),
                count: ch)
            for blk in 0..<blocks {
                for c in 0..<ch {
                    for i in stride(from: 79, through: 8, by: -1) { xBuf[c][i] = xBuf[c][i - 8] }
                    for i in 0..<8 {
                        let idx = pos + blk * 8 + i
                        xBuf[c][7 - i] = (idx < totalFrames) ? Double(samples[idx * ch + c]) : 0.0
                    }
                    var Y = [Double](repeating: 0, count: 16)
                    for i in 0..<16 {
                        var acc = 0.0
                        for j in 0..<5 {
                            acc += xBuf[c][i + 16 * j] * C[i + 16 * j]
                        }
                        Y[i] = acc
                    }
                    for k in 0..<8 {
                        var s = 0.0
                        for i in 0..<16 { s += cosMat[k][i] * Y[i] }
                        sbSamples[c][blk][k] = s
                    }
                }
            }

            var scaleFactors = [[Int]](repeating: [Int](repeating: 0, count: subbands), count: ch)
            for c in 0..<ch {
                for sb in 0..<subbands {
                    var peak = 0.0
                    for blk in 0..<blocks { peak = max(peak, abs(sbSamples[c][blk][sb])) }
                    var sf = 0
                    while sf < 15 && Double(1 << (sf + 1)) <= peak { sf += 1 }
                    scaleFactors[c][sb] = sf
                }
            }

            var bits = [[Int]](repeating: [Int](repeating: 0, count: subbands), count: ch)
            let bitneed = scaleFactors
            var maxBitneed = 0
            for c in 0..<ch { for sb in 0..<subbands { maxBitneed = max(maxBitneed, bitneed[c][sb]) } }
            var bitcount = 0
            var slicecount = 0
            var bitslice = maxBitneed + 1
            repeat {
                bitslice -= 1
                bitcount += slicecount
                slicecount = 0
                for c in 0..<ch {
                    for sb in 0..<subbands {
                        let bn = bitneed[c][sb]
                        if bn > bitslice + 1 && bn < bitslice + 16 {
                            slicecount += 1
                        } else if bn == bitslice + 1 {
                            slicecount += 2
                        }
                    }
                }
            } while bitcount + slicecount < Int(bp)

            if bitcount + slicecount == Int(bp) {
                bitcount += slicecount
                bitslice -= 1
            }
            for c in 0..<ch {
                for sb in 0..<subbands {
                    let bn = bitneed[c][sb]
                    if bn < bitslice + 2 {
                        bits[c][sb] = 0
                    } else {
                        bits[c][sb] = min(16, bn - bitslice)
                    }
                }
            }
            var cIdx = 0; var sbIdx = 0
            while bitcount < Int(bp) && sbIdx < subbands {
                if bits[cIdx][sbIdx] >= 2 && bits[cIdx][sbIdx] < 16 {
                    bits[cIdx][sbIdx] += 1; bitcount += 1
                } else if bitneed[cIdx][sbIdx] == bitslice + 1 && Int(bp) > bitcount + 1 {
                    bits[cIdx][sbIdx] = 2; bitcount += 2
                }
                if ch == 2 {
                    cIdx += 1
                    if cIdx == 2 { cIdx = 0; sbIdx += 1 }
                } else {
                    sbIdx += 1
                }
            }
            cIdx = 0; sbIdx = 0
            while bitcount < Int(bp) && sbIdx < subbands {
                if bits[cIdx][sbIdx] < 16 {
                    bits[cIdx][sbIdx] += 1; bitcount += 1
                }
                if ch == 2 {
                    cIdx += 1
                    if cIdx == 2 { cIdx = 0; sbIdx += 1 }
                } else {
                    sbIdx += 1
                }
            }

            let hdr1: UInt8 = (srCode << 6) | (3 << 4) | (modeCode << 2) | (allocCode << 1) | 1
            var crcInput: [UInt8] = [hdr1, bp]
            for c in 0..<ch {
                for sb in stride(from: 0, to: subbands, by: 2) {
                    crcInput.append(UInt8((scaleFactors[c][sb] << 4) | scaleFactors[c][sb + 1]))
                }
            }
            let crc = sbcCRC8(headerBytes: crcInput, bitCount: 16 + ch * subbands * 4)

            var frame = Data()
            frame.append(0x9C)
            frame.append(hdr1)
            frame.append(bp)
            frame.append(crc)
            for c in 0..<ch {
                for sb in stride(from: 0, to: subbands, by: 2) {
                    frame.append(UInt8((scaleFactors[c][sb] << 4) | scaleFactors[c][sb + 1]))
                }
            }

            var bitBuf: UInt64 = 0
            var bitCnt = 0
            func putBits(_ val: UInt64, _ n: Int) {
                guard n > 0 else { return }
                bitBuf = (bitBuf << n) | (val & ((UInt64(1) << n) - 1))
                bitCnt += n
                while bitCnt >= 8 {
                    bitCnt -= 8
                    frame.append(UInt8((bitBuf >> bitCnt) & 0xFF))
                }
            }
            for blk in 0..<blocks {
                for c in 0..<ch {
                    for sb in 0..<subbands {
                        let nb = bits[c][sb]
                        guard nb > 0 else { continue }
                        let levels = Double((1 << nb) - 1)
                        let sf = Double(1 << (scaleFactors[c][sb] + 1))
                        let q = Int(floor((sbSamples[c][blk][sb] / sf + 1.0) * levels / 2.0))
                        let clamped = max(0, min((1 << nb) - 2, q))
                        putBits(UInt64(clamped), nb)
                    }
                }
            }
            if bitCnt > 0 {
                frame.append(UInt8((bitBuf << (8 - bitCnt)) & 0xFF))
            }
            out.append(frame)
            pos += framesPerSBCFrame
        }
        return out
    }

    public static func decodeSBC(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        let srates = [16_000, 32_000, 44_100, 48_000]
        var outSamples: [Int16] = []
        var detectedSR = 48_000
        var detectedCh = 2

        var rawD = [Double](repeating: 0, count: 80)
        var sumD = 0.0
        for n in 0..<80 {
            let x = Double(n) - 39.5
            let sinc = abs(x) < 1e-9 ? 1.0 : sin(.pi * 1.16 * x / 16.0) / (.pi * 1.16 * x / 16.0)
            let w = 0.54 - 0.46 * cos(2.0 * .pi * Double(n) / 79.0)
            rawD[n] = sinc * w
            sumD += rawD[n]
        }
        var D80 = [Double](repeating: 0, count: 80)
        for n in 0..<80 {
            let flip: Double = ((n / 16) % 2 == 1) ? -1.0 : 1.0
            D80[n] = (-16.0 * rawD[n] / sumD) * flip
        }
        var cosSynth = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 16)
        for i in 0..<16 {
            for k in 0..<8 {
                cosSynth[i][k] = cos((Double(i) + 4.0) * (Double(k) + 0.5) * .pi / 8.0)
            }
        }
        var V = [[Double]](repeating: [Double](repeating: 0, count: 160), count: 2)

        var off = 0
        while off + 4 <= b.count {
            guard b[off] == 0x9C else { off += 1; continue }
            let h1 = b[off + 1]
            let bp = Int(b[off + 2])
            let sr = srates[Int((h1 >> 6) & 3)]
            let blocks = (Int((h1 >> 4) & 3) + 1) * 4
            let mode = Int((h1 >> 2) & 3)
            let allocSNR = ((h1 >> 1) & 1) == 1
            let subbands = (h1 & 1) == 1 ? 8 : 4
            let ch = (mode == 0) ? 1 : 2
            let joint = (mode == 3) ? 1 : 0
            detectedSR = sr
            detectedCh = ch

            let frameLen: Int
            if mode == 0 || mode == 1 {
                frameLen = 4 + (4 * subbands * ch) / 8 + (blocks * ch * bp + 7) / 8
            } else {
                frameLen = 4 + (4 * subbands * ch) / 8 + (joint * subbands + blocks * bp + 7) / 8
            }
            guard off + frameLen <= b.count else { break }

            var bitPos = (off + 4) * 8
            func getBits(_ n: Int) -> Int {
                var v = 0
                for _ in 0..<n {
                    let byte = b[bitPos >> 3]
                    v = (v << 1) | Int((byte >> (7 - (bitPos & 7))) & 1)
                    bitPos += 1
                }
                return v
            }
            var joinMask = 0
            if joint == 1 { joinMask = getBits(subbands) }
            var sf = [[Int]](repeating: [Int](repeating: 0, count: subbands), count: ch)
            for c in 0..<ch {
                for sb in 0..<subbands { sf[c][sb] = getBits(4) }
            }

            let loudness8: [[Int]] = [
                [-2, 0, 0, 0, 0, 0, 0, 1], [-3, 0, 0, 0, 0, 0, 1, 2],
                [-4, 0, 0, 0, 0, 0, 1, 2], [-4, 0, 0, 0, 0, 0, 1, 2],
            ]
            let srIdx = Int((h1 >> 6) & 3)
            var bitneed = [[Int]](repeating: [Int](repeating: 0, count: subbands), count: ch)
            for c in 0..<ch {
                for sb in 0..<subbands {
                    if allocSNR {
                        bitneed[c][sb] = sf[c][sb]
                    } else {
                        if sf[c][sb] == 0 {
                            bitneed[c][sb] = -5
                        } else {
                            let loud = sf[c][sb] - (subbands == 8 ? loudness8[srIdx][sb] : 0)
                            bitneed[c][sb] = loud > 0 ? (loud / 2) : loud
                        }
                    }
                }
            }
            var bits = [[Int]](repeating: [Int](repeating: 0, count: subbands), count: ch)
            let isJointOrStereo = (mode == 2 || mode == 3)
            let chGroups = isJointOrStereo ? 1 : ch
            for g in 0..<chGroups {
                let cStart = isJointOrStereo ? 0 : g
                let cEnd = isJointOrStereo ? ch : g + 1
                var maxBN = -5
                for c in cStart..<cEnd { for sb in 0..<subbands { maxBN = max(maxBN, bitneed[c][sb]) } }
                var bc = 0; var sc = 0; var slice = maxBN + 1
                repeat {
                    slice -= 1; bc += sc; sc = 0
                    for c in cStart..<cEnd {
                        for sb in 0..<subbands {
                            let bn = bitneed[c][sb]
                            if bn > slice + 1 && bn < slice + 16 { sc += 1 }
                            else if bn == slice + 1 { sc += 2 }
                        }
                    }
                } while bc + sc < bp
                if bc + sc == bp { bc += sc; slice -= 1 }
                for c in cStart..<cEnd {
                    for sb in 0..<subbands {
                        bits[c][sb] = (bitneed[c][sb] < slice + 2) ? 0 : min(16, bitneed[c][sb] - slice)
                    }
                }
                var sb = 0; var c = cStart
                while bc < bp && sb < subbands {
                    if bits[c][sb] >= 2 && bits[c][sb] < 16 { bits[c][sb] += 1; bc += 1 }
                    else if bitneed[c][sb] == slice + 1 && bp > bc + 1 { bits[c][sb] = 2; bc += 2 }
                    c += 1; if c == cEnd { c = cStart; sb += 1 }
                }
                sb = 0; c = cStart
                while bc < bp && sb < subbands {
                    if bits[c][sb] < 16 { bits[c][sb] += 1; bc += 1 }
                    c += 1; if c == cEnd { c = cStart; sb += 1 }
                }
            }

            var sbOut = [[[Double]]](
                repeating: [[Double]](repeating: [Double](repeating: 0, count: subbands), count: blocks),
                count: ch)
            for blk in 0..<blocks {
                for c in 0..<ch {
                    for sb in 0..<subbands {
                        let nb = bits[c][sb]
                        if nb == 0 {
                            sbOut[c][blk][sb] = 0
                        } else {
                            let q = Double(getBits(nb))
                            let levels = Double((1 << nb) - 1)
                            let scale = Double(1 << (sf[c][sb] + 1))
                            sbOut[c][blk][sb] = ((q * 2.0 + 1.0) / levels - 1.0) * scale
                        }
                    }
                }
                if joint == 1 && ch == 2 {
                    for sb in 0..<(subbands - 1) {
                        if (joinMask & (1 << (subbands - 1 - sb))) != 0 {
                            let s0 = sbOut[0][blk][sb]; let s1 = sbOut[1][blk][sb]
                            sbOut[0][blk][sb] = s0 + s1
                            sbOut[1][blk][sb] = s0 - s1
                        }
                    }
                }
            }

            if subbands == 8 {
                for blk in 0..<blocks {
                    var pcmBlk = [[Int16]](repeating: [Int16](repeating: 0, count: 8), count: ch)
                    for c in 0..<ch {
                        for i in stride(from: 159, through: 16, by: -1) { V[c][i] = V[c][i - 16] }
                        for i in 0..<16 {
                            var acc = 0.0
                            for k in 0..<8 { acc += cosSynth[i][k] * sbOut[c][blk][k] }
                            V[c][i] = acc
                        }
                        var U = [Double](repeating: 0, count: 80)
                        for i in 0..<5 {
                            for j in 0..<8 {
                                U[i * 16 + j] = V[c][i * 32 + j]
                                U[i * 16 + 8 + j] = V[c][i * 32 + 24 + j]
                            }
                        }
                        for j in 0..<8 {
                            var s = 0.0
                            for i in 0..<10 { s += U[i * 8 + j] * D80[i * 8 + j] }
                            pcmBlk[c][j] = Int16(clamping: Int(s.rounded()))
                        }
                    }
                    for j in 0..<8 {
                        for c in 0..<ch { outSamples.append(pcmBlk[c][j]) }
                    }
                }
            }
            off += frameLen
        }
        return .init(samples: outSamples, sampleRate: detectedSR, channels: detectedCh)
    }


    public static func encodeAptX(_ stereoSamples: [Int16], hd: Bool = false) -> Data {
        let frames = stereoSamples.count / 2
        let blockCount = (frames + 3) / 4
        let bytesPerBlock = hd ? 6 : 4
        var out = Data(capacity: blockCount * bytesPerBlock)
        var prev = [[Int]](repeating: [0, 0, 0, 0], count: 2)
        var step = [[Int]](repeating: [64, 64, 64, 64], count: 2)
        let bitsPerBand = hd ? [9, 6, 4, 5] : [7, 4, 2, 3]

        for blk in 0..<blockCount {
            for ch in 0..<2 {
                var x = [Int](repeating: 0, count: 4)
                for i in 0..<4 {
                    let f = blk * 4 + i
                    x[i] = f < frames ? Int(stereoSamples[f * 2 + ch]) : 0
                }
                let l0 = (x[0] + x[1]) >> 1; let h0 = (x[0] - x[1]) >> 1
                let l1 = (x[2] + x[3]) >> 1; let h1 = (x[2] - x[3]) >> 1
                let sub = [(l0 + l1) >> 1, (l0 - l1) >> 1, (h0 + h1) >> 1, (h0 - h1) >> 1]

                var word: UInt32 = 0
                var shiftPos = 0
                for bIdx in 0..<4 {
                    let nb = bitsPerBand[bIdx]
                    let half = 1 << (nb - 1)
                    let diff = sub[bIdx] - prev[ch][bIdx]
                    let st = max(1, step[ch][bIdx])
                    let q = max(-half, min(half - 1, (diff >= 0 ? (diff + st / 2) : (diff - st / 2)) / st))
                    let recon = max(-32_768, min(32_767, prev[ch][bIdx] + q * st))
                    prev[ch][bIdx] = recon
                    step[ch][bIdx] = (abs(q) >= (half >> 1)) ? min(2048, (st * 5) / 4 + 1) : max(8, (st * 7) / 8)
                    let mask = UInt32((1 << nb) - 1)
                    word |= (UInt32(bitPattern: Int32(q)) & mask) << shiftPos
                    shiftPos += nb
                }
                if hd {
                    out.append(UInt8((word >> 16) & 0xFF))
                    out.append(UInt8((word >> 8) & 0xFF))
                    out.append(UInt8(word & 0xFF))
                } else {
                    out.append(UInt8((word >> 8) & 0xFF))
                    out.append(UInt8(word & 0xFF))
                }
            }
        }
        return out
    }

    public static func decodeAptX(_ data: Data, hd: Bool = false) -> [Int16] {
        let b = [UInt8](data)
        let bytesPerCh = hd ? 3 : 2
        let blockBytes = bytesPerCh * 2
        let blocks = b.count / blockBytes
        var out = [Int16]()
        out.reserveCapacity(blocks * 8)
        var prev = [[Int]](repeating: [0, 0, 0, 0], count: 2)
        var step = [[Int]](repeating: [64, 64, 64, 64], count: 2)
        let bitsPerBand = hd ? [9, 6, 4, 5] : [7, 4, 2, 3]

        for blk in 0..<blocks {
            var chSamples = [[Int16]](repeating: [0, 0, 0, 0], count: 2)
            for ch in 0..<2 {
                let off = blk * blockBytes + ch * bytesPerCh
                let word: UInt32 =
                    hd
                    ? ((UInt32(b[off]) << 16) | (UInt32(b[off + 1]) << 8) | UInt32(b[off + 2]))
                    : ((UInt32(b[off]) << 8) | UInt32(b[off + 1]))
                var shiftPos = 0
                var sub = [Int](repeating: 0, count: 4)
                for bIdx in 0..<4 {
                    let nb = bitsPerBand[bIdx]
                    let half = 1 << (nb - 1)
                    var q = Int((word >> shiftPos) & UInt32((1 << nb) - 1))
                    if q >= half { q -= (1 << nb) }
                    shiftPos += nb
                    let st = max(1, step[ch][bIdx])
                    let recon = max(-32_768, min(32_767, prev[ch][bIdx] + q * st))
                    prev[ch][bIdx] = recon
                    step[ch][bIdx] = (abs(q) >= (half >> 1)) ? min(2048, (st * 5) / 4 + 1) : max(8, (st * 7) / 8)
                    sub[bIdx] = recon
                }
                let l0 = sub[0] + sub[1]; let l1 = sub[0] - sub[1]
                let h0 = sub[2] + sub[3]; let h1 = sub[2] - sub[3]
                chSamples[ch][0] = Int16(clamping: l0 + h0)
                chSamples[ch][1] = Int16(clamping: l0 - h0)
                chSamples[ch][2] = Int16(clamping: l1 + h1)
                chSamples[ch][3] = Int16(clamping: l1 - h1)
            }
            for i in 0..<4 {
                out.append(chSamples[0][i])
                out.append(chSamples[1][i])
            }
        }
        return out
    }


    public static func encodeMP2(
        samples: [Int16],
        sampleRate: Int = 48_000,
        channels: Int = 2
    ) -> Data {
        let ch = max(1, min(2, channels))
        let srIdx: UInt8
        let effSR: Int
        switch sampleRate {
        case 44_100: srIdx = 0; effSR = 44_100
        case 32_000: srIdx = 2; effSR = 32_000
        default: srIdx = 1; effSR = 48_000
        }
        let brIdx: UInt8 = (ch == 2) ? 14 : 10
        let bitrate = (ch == 2) ? 384_000 : 192_000
        let frameBytes = (144 * bitrate) / effSR

        let sfTable: [Double] = (0..<63).map { 2.0 * pow(2.0, -Double($0) / 3.0) }

        var rawWin = [Double](repeating: 0, count: 512)
        var winSum = 0.0
        for n in 0..<512 {
            let x = Double(n) - 255.5
            let sinc = abs(x) < 1e-9 ? 1.0 : sin(.pi * x / 64.0) / (.pi * x / 64.0)
            let w = 0.42 - 0.50 * cos(2.0 * .pi * Double(n) / 511.0) + 0.08 * cos(4.0 * .pi * Double(n) / 511.0)
            rawWin[n] = sinc * w
            winSum += rawWin[n]
        }
        var anaWin = [Double](repeating: 0, count: 512)
        for n in 0..<512 {
            let sign: Double = ((n / 64) % 2 == 1) ? -1.0 : 1.0
            anaWin[n] = (2.0 * rawWin[n] / winSum) * sign
        }
        var M = [[Double]](repeating: [Double](repeating: 0, count: 64), count: 32)
        for k in 0..<32 {
            for i in 0..<64 {
                M[k][i] = cos(Double(2 * k + 1) * Double(i - 16) * .pi / 64.0)
            }
        }

        let sblimit = 27
        let nbal: [Int] = (0..<sblimit).map { sb in
            if sb < 3 { return 4 }
            if sb < 11 { return 4 }
            if sb < 23 { return 3 }
            return 2
        }
        func allocEntry(sb: Int) -> (idx: Int, bits: Int) {
            if sb < 3 { return (7, 8) }
            if sb < 11 { return (8, 7) }
            if sb < 19 { return (5, 4) }
            return (0, 0)
        }

        var xBuf = [[Double]](repeating: [Double](repeating: 0, count: 512), count: ch)
        let totalFrames = samples.count / ch
        var out = Data()
        var pos = 0

        while pos < totalFrames {
            var sbData = [[[Double]]](
                repeating: [[Double]](repeating: [Double](repeating: 0, count: sblimit), count: 36),
                count: ch)
            for slot in 0..<36 {
                for c in 0..<ch {
                    for i in stride(from: 511, through: 32, by: -1) { xBuf[c][i] = xBuf[c][i - 32] }
                    for i in 0..<32 {
                        let f = pos + slot * 32 + i
                        xBuf[c][31 - i] = (f < totalFrames) ? (Double(samples[f * ch + c]) / 32768.0) : 0.0
                    }
                    var Y = [Double](repeating: 0, count: 64)
                    for i in 0..<64 {
                        var s = 0.0
                        for j in 0..<8 { s += anaWin[i + 64 * j] * xBuf[c][i + 64 * j] }
                        Y[i] = s
                    }
                    for k in 0..<sblimit {
                        var acc = 0.0
                        for i in 0..<64 { acc += M[k][i] * Y[i] }
                        sbData[c][slot][k] = acc
                    }
                }
            }

            var sfs = [[[Int]]](repeating: [[Int]](repeating: [62, 62, 62], count: sblimit), count: ch)
            for c in 0..<ch {
                for sb in 0..<sblimit where allocEntry(sb: sb).idx > 0 {
                    for grp in 0..<3 {
                        var peak = 0.0
                        for s in (grp * 12)..<((grp + 1) * 12) { peak = max(peak, abs(sbData[c][s][sb])) }
                        var idx = 62
                        while idx > 0 && sfTable[idx] < peak { idx -= 1 }
                        sfs[c][sb][grp] = idx
                    }
                }
            }

            var frame = Data(capacity: frameBytes)
            frame.append(0xFF)
            frame.append(0xFD)
            frame.append((brIdx << 4) | (srIdx << 2))
            frame.append(((ch == 1 ? 3 : 0) << 6) | 0x04)

            var bitBuf: UInt64 = 0
            var bitCnt = 0
            func putBits(_ val: UInt64, _ n: Int) {
                guard n > 0 else { return }
                bitBuf = (bitBuf << n) | (val & ((UInt64(1) << n) - 1))
                bitCnt += n
                while bitCnt >= 8 {
                    bitCnt -= 8
                    frame.append(UInt8((bitBuf >> bitCnt) & 0xFF))
                }
            }

            for sb in 0..<sblimit {
                let idx = allocEntry(sb: sb).idx
                for _ in 0..<ch { putBits(UInt64(idx), nbal[sb]) }
            }
            for sb in 0..<sblimit where allocEntry(sb: sb).idx > 0 {
                for _ in 0..<ch { putBits(0, 2) }
            }
            for sb in 0..<sblimit where allocEntry(sb: sb).idx > 0 {
                for c in 0..<ch {
                    for grp in 0..<3 { putBits(UInt64(sfs[c][sb][grp]), 6) }
                }
            }
            for gran in 0..<12 {
                let grp = gran / 4
                for sb in 0..<sblimit {
                    let entry = allocEntry(sb: sb)
                    guard entry.idx > 0 else { continue }
                    let nb = entry.bits
                    let levels = Double((1 << nb) - 1)
                    let cScale = (levels - 1.0) / (levels + 1.0)
                    for c in 0..<ch {
                        let sf = sfTable[sfs[c][sb][grp]]
                        for t in 0..<3 {
                            let v = max(-1.0, min(1.0, sbData[c][gran * 3 + t][sb] / max(1e-12, sf)))
                            let q = max(0, min((1 << nb) - 2, Int(floor((v * cScale + 1.0) * Double(1 << (nb - 1))))))
                            putBits(UInt64(q), nb)
                        }
                    }
                }
            }
            if bitCnt > 0 { frame.append(UInt8((bitBuf << (8 - bitCnt)) & 0xFF)) }
            if frame.count < frameBytes { frame.append(Data(count: frameBytes - frame.count)) }
            out.append(frame.prefix(frameBytes))
            pos += 1152
        }
        return out
    }


    private static let eaTable: [Int] = [0, 240, 460, 392, 0, 0, -208, -220, 0, 1, 3, 4, 7, 8, 10, 11, 0, -1, -3, -4]
    private static let n64FilterPos: [Int] = [0, 60, 115, 98, 122, 60, 115, 98]
    private static let n64FilterNeg: [Int] = [0, 0, -52, -55, -60, 0, -52, -55]

    private static func clamp16(_ v: Int) -> Int16 { Int16(max(-32_768, min(32_767, v))) }

    public static func decodeADPCMEA(_ data: Data, channels: Int = 1) -> [Int16] {
        let b = [UInt8](data)
        let ch = max(1, min(2, channels))
        var out: [Int16] = []
        var s1 = [Int](repeating: 0, count: ch)
        var s2 = [Int](repeating: 0, count: ch)
        var off = 0
        while off + 15 * ch <= b.count {
            var c1 = [Int](repeating: 0, count: ch)
            var c2 = [Int](repeating: 0, count: ch)
            var sh = [Int](repeating: 0, count: ch)
            for c in 0..<ch {
                let byte = b[off]; off += 1
                let idx = Int(byte >> 4) & 3
                c1[c] = eaTable[idx]; c2[c] = eaTable[idx + 4]
                sh[c] = Int(byte & 0x0F) + 8
            }
            for _ in 0..<28 {
                for c in 0..<ch {
                    guard off < b.count else { break }
                    let byte = b[off]
                    var nib = Int(byte >> 4); if nib >= 8 { nib -= 16 }
                    let next = ((nib << sh[c]) + s1[c] * c1[c] + s2[c] * c2[c] + 128) >> 8
                    let clamped = Int(clamp16(next))
                    s2[c] = s1[c]; s1[c] = clamped
                    out.append(Int16(clamped))
                    off += 1
                }
            }
        }
        return out
    }

    public static func decodeADPCMGCFilter(_ data: Data, coefs: [(Int, Int)]? = nil) -> [Int16] {
        let b = [UInt8](data)
        let filters = coefs ?? [(0, 0), (2048, 0), (0, 2048), (1024, 1024), (4096, -2048), (3584, -1536), (3072, -1024), (4608, -2560)]
        var s1 = 0; var s2 = 0
        var out: [Int16] = []
        var off = 0
        while off + 9 <= b.count {
            let hdr = b[off]; off += 1
            let scale = 1 << Int(hdr & 0x0F)
            let fi = min(filters.count - 1, Int(hdr >> 4))
            let (c1, c2) = filters[fi]
            for i in 0..<16 {
                let byte = b[off + i / 2]
                var nib = Int((i & 1) == 0 ? (byte >> 4) : (byte & 0x0F))
                if nib >= 8 { nib -= 16 }
                let s = Int(clamp16(((nib * scale) << 11 + c1 * s1 + c2 * s2 + 1024) >> 11))
                s2 = s1; s1 = s
                out.append(Int16(s))
            }
            off += 8
        }
        return out
    }

    public static func decodeIMAVariant(_ data: Data, highNibbleFirst: Bool, channels: Int = 1) -> [Int16] {
        highNibbleFirst
            ? V18Codecs.decodeADPCMIMAHighNibble(data, channels: channels)
            : V18Codecs.decodeADPCMIMAWS(data, channels: channels)
    }

    public static func decodeWadyDPCM(_ data: Data) -> [Int16] {
        var pred = 0
        var out: [Int16] = []
        out.reserveCapacity(data.count)
        for byte in data {
            let delta = Int(Int8(bitPattern: byte)) * 128
            pred = Int(clamp16(pred + delta))
            out.append(Int16(pred))
        }
        return out
    }

    public static func synthesizeWaveSynth(
        frequenciesHz: [(freq: Double, amp: Double)],
        sampleRate: Int = 44_100,
        frameCount: Int = 4410
    ) -> [Int16] {
        var out = [Int16](repeating: 0, count: frameCount)
        let invSR = 2.0 * .pi / Double(max(1, sampleRate))
        for i in 0..<frameCount {
            var acc = 0.0
            for (f, a) in frequenciesHz {
                acc += sin(Double(i) * invSR * f) * a
            }
            out[i] = Int16(clamping: Int((max(-1.0, min(1.0, acc)) * 32767.0).rounded()))
        }
        return out
    }
}
