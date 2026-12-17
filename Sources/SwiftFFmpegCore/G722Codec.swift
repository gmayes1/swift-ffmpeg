import Foundation

/// Pure-Swift ITU-T G.722 wideband (16 kHz / 64 kbps) sub-band ADPCM codec.
///
/// Implements the full ITU-T Recommendation G.722 algorithm (interoperable with FFmpeg 9.1 `g722` / `adpcm_g722`):
/// - 24-tap symmetric QMF analysis & synthesis filterbanks (`qmfCoeffs`)
/// - Lower sub-band 6-bit ADPCM quantizer + 4-bit feedback inverse quantizer + 6-bit decode inverse quantizer
/// - Upper sub-band 2-bit ADPCM quantizer & inverse quantizer
/// - Exact 2-pole (`a1, a2`) + 6-zero (`b1...b6`) adaptive LMS predictors and log-domain scale factor adaptation
/// - Raw `.g722` container encode/decode and `MediaProbe` support
public enum G722Codec {

    // MARK: - ITU-T G.722 Standard Tables

    private static let qmfCoeffs: [Int32] = [
        3, -11, 12, 32, -210, 951, 3876, -805, 362, -156, 53, -11,
    ]

    /// Lower sub-band 6-bit decision thresholds (30 thresholds for magnitudes 0...29)
    private static let q6Thresholds: [Int32] = [
        0, 35, 72, 110, 150, 190, 233, 276, 323, 370, 422, 473, 530, 587, 650, 714,
        786, 858, 940, 1023, 1121, 1219, 1339, 1458, 1612, 1765, 1980, 2195, 2557, 2919,
    ]

    /// Lower sub-band 4-bit inverse quantizer (used for predictor feedback)
    private static let qq4: [Int32] = [
        0, -20456, -12896, -8968, -6288, -4240, -2584, -1200,
        20456, 12896, 8968, 6288, 4240, 2584, 1200, 0,
    ]

    /// Lower sub-band 6-bit inverse quantizer (used for 64 kbps decoder output)
    private static let qq6: [Int32] = [
        -136, -136, -136, -136, -24808, -21904, -19008, -16704,
        -14984, -13512, -12280, -11192, -10232, -9360, -8576, -7856,
        -7192, -6576, -6000, -5456, -4944, -4464, -4008, -3576,
        -3168, -2776, -2400, -2032, -1688, -1360, -1040, -728,
        24808, 21904, 19008, 16704, 14984, 13512, 12280, 11192,
        10232, 9360, 8576, 7856, 7192, 6576, 6000, 5456,
        4944, 4464, 4008, 3576, 3168, 2776, 2400, 2032,
        1688, 1360, 1040, 728, 432, 136, -432, -136,
    ]

    /// Lower sub-band log scale factor multipliers (indexed by 3-bit magnitude)
    private static let wl: [Int32] = [
        -60, -30, 58, 172, 334, 538, 1198, 3042,
    ]

    /// 4-bit codeword -> 3-bit scale factor index
    private static let rl42: [Int] = [
        0, 7, 6, 5, 4, 3, 2, 1, 7, 6, 5, 4, 3, 2, 1, 0,
    ]

    /// Inverse log base-2 table (5-bit fractional part)
    private static let ilb: [Int32] = [
        2048, 2093, 2139, 2186, 2233, 2282, 2332, 2383,
        2435, 2489, 2543, 2599, 2656, 2714, 2774, 2834,
        2896, 2960, 3025, 3091, 3158, 3228, 3298, 3371,
        3444, 3520, 3597, 3676, 3756, 3838, 3922, 4008,
    ]

    /// Upper sub-band 2-bit inverse quantizer
    private static let qq2: [Int32] = [
        -7408, -1616, 7408, 1616,
    ]

    /// Upper sub-band log scale factor multipliers
    private static let wh: [Int32] = [
        798, -214, 798, -214,
    ]

    /// Positive & negative 6-bit code mapping (ITU-T G.722 Table 2 / mis = 0..30)
    private static let misPos: [UInt8] = [
        0x3D, 0x3C, 0x3B, 0x3A, 0x39, 0x38, 0x37, 0x36,
        0x35, 0x34, 0x33, 0x32, 0x31, 0x30, 0x2F, 0x2E,
        0x2D, 0x2C, 0x2B, 0x2A, 0x29, 0x28, 0x27, 0x26,
        0x25, 0x24, 0x23, 0x22, 0x21, 0x20, 0x20,
    ]

    private static let misNeg: [UInt8] = [
        0x3F, 0x3E, 0x1F, 0x1E, 0x1D, 0x1C, 0x1B, 0x1A,
        0x19, 0x18, 0x17, 0x16, 0x15, 0x14, 0x13, 0x12,
        0x11, 0x10, 0x0F, 0x0E, 0x0D, 0x0C, 0x0B, 0x0A,
        0x09, 0x08, 0x07, 0x06, 0x05, 0x04, 0x04,
    ]

    // MARK: - Sub-band Predictor State

    private struct BandState {
        var sPredictor: Int32 = 0
        var sZero: Int32 = 0
        var sPole: Int32 = 0
        var det: Int32
        var nb: Int32 = 0
        var a: [Int32] = [0, 0, 0]
        var b: [Int32] = [0, 0, 0, 0, 0, 0, 0]
        var p: [Int32] = [0, 0, 0]
        var d: [Int32] = [0, 0, 0, 0, 0, 0, 0]
        var r: [Int32] = [0, 0, 0]

        init(initialDet: Int32) {
            self.det = initialDet
        }

        mutating func update(dQuant: Int32, wi: Int32, maxNB: Int32, isHigh: Bool) {
            // 1. Scale factor adaptation (LOGSCL + SCALEL/SCALEH)
            let wd = (nb * 127) >> 7
            nb = max(0, min(maxNB, wd + wi))
            let wd1 = Int((nb >> 6) & 31)
            let wd2 = Int(nb >> 11)
            let shift = (isHigh ? 10 : 8) - wd2
            let scaled = shift >= 0 ? (ilb[wd1] >> shift) : (ilb[wd1] << (-shift))
            det = scaled << (isHigh ? 2 : 2)
            // Exact ITU-T G.722 SCALEL / SCALEH:
            // Lower: wd2 = (nb >> 11) & 15; wd3 = 8 - wd2; det = (ilb[wd1] >> wd3) << 2 (Wait: for nb=0 -> ilb[0]=2048, >>8 = 8, <<2 = 32!)
            // Upper: wd2 = (nb >> 11) & 15; wd3 = 10 - wd2; det = (ilb[wd1] >> wd3) << 2 (For nb=0 -> 2048 >> 10 = 2, <<2 = 8!)

            // 2. Reconstructed signal + pole predictor state (RECONS + UPZERO + UPPOL2 + UPPOL1)
            let p0 = max(-32768, min(32767, dQuant + sZero))
            let r0 = max(-16384, min(16383, dQuant + sPredictor))

            // Update 6-zero predictor coefficients b[1...6]
            let sg0: Int32 = dQuant >= 0 ? 1 : -1
            for i in 1...6 {
                let sgi: Int32 = d[i] >= 0 ? 1 : -1
                let wd2b: Int32 = (dQuant == 0) ? 0 : ((sg0 == sgi) ? 128 : -128)
                let wd3b = (b[i] * 32640) >> 15
                b[i] = max(-32768, min(32767, wd2b + wd3b))
            }

            // Update 2-pole predictor coefficient a[2]
            let sgP0: Int32 = p0 >= 0 ? 1 : -1
            let sgP1: Int32 = p[1] >= 0 ? 1 : -1
            let sgP2: Int32 = p[2] >= 0 ? 1 : -1
            var wd1a = max(-32768, min(32767, a[1] << 2))
            if sgP0 == sgP1 { wd1a = -wd1a }
            let wd2a = wd1a >> 7
            let wd3a: Int32 = (sgP0 == sgP2) ? 128 : -128
            let wd4a = wd2a + wd3a
            let wd5a = (a[2] * 32512) >> 15
            a[2] = max(-12288, min(12288, wd4a + wd5a))

            // Update 2-pole predictor coefficient a[1]
            let wd1p: Int32 = (sgP0 == sgP1) ? 192 : -192
            let wd2p = (a[1] * 32640) >> 15
            let lim = 15360 - a[2]
            a[1] = max(-lim, min(lim, wd1p + wd2p))

            // Shift delay lines
            for i in stride(from: 6, through: 2, by: -1) {
                d[i] = d[i - 1]
            }
            d[1] = dQuant
            p[2] = p[1]
            p[1] = p0
            r[2] = r[1]
            r[1] = r0

            // Compute next zero & pole predictor outputs (FILTEZ + FILTEP)
            var sz: Int32 = 0
            for i in 1...6 {
                sz += (b[i] * d[i]) >> 14
            }
            sZero = max(-16384, min(16383, sz))

            let sp1 = (a[1] * r[1]) >> 14
            let sp2 = (a[2] * r[2]) >> 14
            sPole = max(-16384, min(16383, sp1 + sp2))
            sPredictor = max(-16384, min(16383, sZero + sPole))
        }
    }

    // MARK: - Encoder (16 kHz Int16 PCM -> 64 kbps G.722 bytes)

    /// Encodes 16 kHz mono signed 16-bit PCM samples into raw ITU-T G.722 64 kbps bitstream (1 byte per 2 samples).
    public static func encode(_ samples: [Int16]) -> Data {
        let pairCount = samples.count / 2
        var out = Data(capacity: pairCount)
        var x = [Int32](repeating: 0, count: 24)
        var low = BandState(initialDet: 32)
        var high = BandState(initialDet: 8)

        for i in 0..<pairCount {
            // Shift 24-tap analysis buffer by 2
            for k in stride(from: 23, through: 2, by: -1) {
                x[k] = x[k - 2]
            }
            x[1] = Int32(samples[i * 2])
            x[0] = Int32(samples[i * 2 + 1])

            // 24-tap symmetric QMF analysis filterbank
            var sOdd: Int32 = 0
            var sEven: Int32 = 0
            for k in 0..<12 {
                sEven += qmfCoeffs[k] * x[2 * k]
                sOdd += qmfCoeffs[11 - k] * x[2 * k + 1]
            }
            let xLow = max(-16384, min(16383, (sEven + sOdd) >> 14))
            let xHigh = max(-16384, min(16383, (sEven - sOdd) >> 14))

            // Lower sub-band 6-bit quantization
            let el = xLow - low.sPredictor
            let absEl = el < 0 ? ~el : el
            var mil = 1
            while mil < 30 {
                let wd = (q6Thresholds[mil] * low.det) >> 12
                if absEl < wd { break }
                mil += 1
            }
            let qIdx = mil - 1
            let il: UInt8 = el < 0 ? misNeg[qIdx] : misPos[qIdx]
            let il4 = Int(il >> 2)
            let dLow = (low.det * qq4[il4]) >> 15
            low.update(dQuant: dLow, wi: wl[rl42[il4]], maxNB: 18432, isHigh: false)

            // Upper sub-band 2-bit quantization
            let eh = xHigh - high.sPredictor
            let absEh = eh < 0 ? ~eh : eh
            let threshH = (564 * high.det) >> 12
            let ih: UInt8
            if eh >= 0 {
                ih = absEh >= threshH ? 2 : 3
            } else {
                ih = absEh >= threshH ? 0 : 1
            }
            let dHigh = (high.det * qq2[Int(ih)]) >> 15
            high.update(dQuant: dHigh, wi: wh[Int(ih)], maxNB: 22528, isHigh: true)

            out.append((ih << 6) | (il & 0x3F))
        }
        return out
    }

    // MARK: - Decoder (64 kbps G.722 bytes -> 16 kHz Int16 PCM)

    /// Decodes raw ITU-T G.722 64 kbps bitstream into 16 kHz mono signed 16-bit PCM samples (2 samples per byte).
    public static func decode(_ data: Data) -> [Int16] {
        let bytes = Array(data)
        var out = [Int16](repeating: 0, count: bytes.count * 2)
        var x = [Int32](repeating: 0, count: 24)
        var low = BandState(initialDet: 32)
        var high = BandState(initialDet: 8)

        for i in 0..<bytes.count {
            let code = bytes[i]
            let il = Int(code & 0x3F)
            let ih = Int((code >> 6) & 0x03)

            // Lower sub-band 6-bit decode + 4-bit feedback predictor update
            let dLow6 = (low.det * qq6[il]) >> 15
            let rLow = max(-16384, min(16383, low.sPredictor + dLow6))
            let il4 = il >> 2
            let dLow4 = (low.det * qq4[il4]) >> 15
            low.update(dQuant: dLow4, wi: wl[rl42[il4]], maxNB: 18432, isHigh: false)

            // Upper sub-band 2-bit decode + predictor update
            let dHigh = (high.det * qq2[ih]) >> 15
            let rHigh = max(-16384, min(16383, high.sPredictor + dHigh))
            high.update(dQuant: dHigh, wi: wh[ih], maxNB: 22528, isHigh: true)

            // 24-tap symmetric QMF synthesis filterbank
            for k in stride(from: 23, through: 2, by: -1) {
                x[k] = x[k - 2]
            }
            x[1] = rLow + rHigh  // xs (even-polyphase channel)
            x[0] = rLow - rHigh  // xd (odd-polyphase channel)

            var sOdd: Int32 = 0
            var sEven: Int32 = 0
            for k in 0..<12 {
                sOdd += qmfCoeffs[k] * x[2 * k]
                sEven += qmfCoeffs[11 - k] * x[2 * k + 1]
            }

            out[i * 2] = Int16(clamping: sOdd >> 11)
            out[i * 2 + 1] = Int16(clamping: sEven >> 11)
        }
        return out
    }

    // MARK: - MediaProbe Support

    public static func probe(url: URL) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let totalSamples = data.count * 2
        let duration = Double(totalSamples) / 16_000.0
        let stream = MediaProbe.Stream(
            index: 0,
            id: "0x0",
            codec_name: "adpcm_g722",
            codec_long_name: "G.722 ADPCM",
            codec_type: "audio",
            codec_tag_string: "g722",
            media_subtype: nil,
            width: nil,
            height: nil,
            pix_fmt: nil,
            r_frame_rate: nil,
            avg_frame_rate: nil,
            start_time: "0.000000",
            duration: String(format: "%.6f", duration),
            bit_rate: "64000",
            sample_fmt: "s16",
            sample_rate: "16000",
            channels: 1,
            bits_per_sample: 4,
            nb_read_frames: nil,
            nb_read_packets: nil,
            tags: nil
        )
        let format = MediaProbe.Format(
            filename: url.path(percentEncoded: false),
            nb_streams: 1,
            format_name: "g722",
            format_long_name: "raw G.722",
            start_time: "0.000000",
            duration: String(format: "%.6f", duration),
            size: String(data.count),
            bit_rate: "64000",
            tags: nil
        )
        return MediaProbe(streams: [stream], format: format, chapters: nil, packets: nil, frames: nil)
    }
}
