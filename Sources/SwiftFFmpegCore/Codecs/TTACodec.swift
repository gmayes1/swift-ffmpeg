import Foundation

/// Pure-Swift TTA1 (True Audio) lossless audio codec, container muxer/demuxer, and MediaProbe inspector.
///
/// Implements the complete TTA1 specification bit-exact with FFmpeg 9.1 (`tta` demuxer/muxer/decoder/encoder):
/// - Optional leading ID3v2 tag skipping and trailing APEv2/ID3v1 tag tolerance
/// - 22-byte `TTA1` header + IEEE 802.3 CRC-32 verification
/// - Per-frame seek table + CRC-32 verification (`frameLen = (sampleRate * 256) / 245`)
/// - Multi-channel decorrelation (mono, stereo, and arbitrary N-channel surround)
/// - Fixed 1st-order predictor (`k = 4` for 8-bit, `k = 5` for 16/24-bit)
/// - 8-tap adaptive NLMS integer filter accelerated with `SIMD8<Int32>` (32-bit wrapping arithmetic)
/// - Dual adaptive Golomb-Rice entropy coding (`k0`/`k1`, LSB-first bitstream)
/// - Full 8-bit (`u8`), 16-bit (`s16le`), and 24-bit (`s24le`) PCM support
public enum TTACodec {

    public struct Header: Sendable, Equatable {
        public let audioFormat: UInt16
        public let channels: Int
        public let bitsPerSample: Int
        public let sampleRate: Int
        public let dataLength: Int
        public let frameLength: Int
        public let frameCount: Int
        public let frameSizes: [UInt32]
        public let headerCRC32: UInt32
        public let seekTableCRC32: UInt32
        public let audioDataOffset: Int

        public var durationSeconds: Double {
            guard sampleRate > 0 else { return 0 }
            return Double(dataLength) / Double(sampleRate)
        }

        public var bytesPerSample: Int {
            (bitsPerSample + 7) / 8
        }

        public var sampleFormatName: String {
            switch bytesPerSample {
            case 1: "u8"
            case 2: "s16"
            case 3: "s32"  // FFmpeg AVSampleFormat represents 24-bit PCM as s32 with bits_per_sample = 24
            default: "s32"
            }
        }
    }

    public struct DecodedAudio: Sendable {
        public let header: Header
        /// Interleaved signed PCM samples (`-128...127` for 8-bit, `-32768...32767` for 16-bit,
        /// `-8388608...8388607` for 24-bit).
        public let samples: [Int32]

        /// Converts decoded samples to raw interleaved PCM bytes matching FFmpeg's native sample format
        /// (`u8` for 8-bit, `s16le` for 16-bit, `s24le` for 24-bit).
        public func toRawPCMBytes() -> Data {
            switch header.bytesPerSample {
            case 1:
                var out = [UInt8](repeating: 0, count: samples.count)
                for i in 0..<samples.count {
                    out[i] = UInt8(clamping: samples[i] + 128)
                }
                return Data(out)
            case 2:
                var out = [UInt8](repeating: 0, count: samples.count * 2)
                for i in 0..<samples.count {
                    let s = Int16(clamping: samples[i])
                    let u = UInt16(bitPattern: s)
                    out[i * 2] = UInt8(u & 0xFF)
                    out[i * 2 + 1] = UInt8((u >> 8) & 0xFF)
                }
                return Data(out)
            case 3:
                var out = [UInt8](repeating: 0, count: samples.count * 3)
                for i in 0..<samples.count {
                    let s = max(-8_388_608, min(8_388_607, samples[i]))
                    let u = UInt32(bitPattern: s)
                    out[i * 3] = UInt8(u & 0xFF)
                    out[i * 3 + 1] = UInt8((u >> 8) & 0xFF)
                    out[i * 3 + 2] = UInt8((u >> 16) & 0xFF)
                }
                return Data(out)
            default:
                var out = [UInt8](repeating: 0, count: samples.count * 4)
                for i in 0..<samples.count {
                    let u = UInt32(bitPattern: samples[i])
                    out[i * 4] = UInt8(u & 0xFF)
                    out[i * 4 + 1] = UInt8((u >> 8) & 0xFF)
                    out[i * 4 + 2] = UInt8((u >> 16) & 0xFF)
                    out[i * 4 + 3] = UInt8((u >> 24) & 0xFF)
                }
                return Data(out)
            }
        }

        /// Converts decoded samples to normalized `[-1.0, 1.0]` interleaved `Float` samples.
        public func toFloatSamples() -> [Float] {
            let invScale: Float =
                switch header.bytesPerSample {
                case 1: 1.0 / 128.0
                case 2: 1.0 / 32768.0
                case 3: 1.0 / 8_388_608.0
                default: 1.0 / 2_147_483_648.0
                }
            var out = [Float](repeating: 0, count: samples.count)
            for i in 0..<samples.count {
                out[i] = Float(samples[i]) * invScale
            }
            return out
        }

        /// Wraps decoded samples in a lossless PCM RIFF/WAVE container preserving exact bit depth.
        public func toWAVData() -> Data {
            let pcm = toRawPCMBytes()
            let channels = UInt16(header.channels)
            let sampleRate = UInt32(header.sampleRate)
            let bps = UInt16(header.bytesPerSample * 8)
            let blockAlign = channels &* UInt16(header.bytesPerSample)
            let byteRate = sampleRate &* UInt32(blockAlign)
            let dataSize = UInt32(pcm.count)
            let riffSize = UInt32(36) &+ dataSize

            var wav = Data(capacity: 44 + pcm.count)
            wav.append(contentsOf: "RIFF".utf8)
            appendLE32(&wav, riffSize)
            wav.append(contentsOf: "WAVE".utf8)
            wav.append(contentsOf: "fmt ".utf8)
            appendLE32(&wav, 16)  // PCM fmt chunk size
            appendLE16(&wav, 1)  // PCM format
            appendLE16(&wav, channels)
            appendLE32(&wav, sampleRate)
            appendLE32(&wav, byteRate)
            appendLE16(&wav, blockAlign)
            appendLE16(&wav, bps)
            wav.append(contentsOf: "data".utf8)
            appendLE32(&wav, dataSize)
            wav.append(pcm)
            return wav
        }
    }

    // MARK: - IEEE 802.3 CRC-32

    private static let crc32Table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    public static func crc32(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            let idx = Int((crc ^ UInt32(b)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    public static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            return crc32(buf)
        }
    }

    private static func crc32(_ bytes: [UInt8], offset: Int, count: Int) -> UInt32 {
        guard count > 0 else { return 0 }
        return bytes.withUnsafeBufferPointer { buf in
            let slice = UnsafeBufferPointer(start: buf.baseAddress!.advanced(by: offset), count: count)
            return crc32(slice)
        }
    }

    // MARK: - Constants & Tables

    private static let shift16: [UInt64] = (0..<40).map { UInt64(1) << ($0 + 4) }

    public static func standardFrameLength(sampleRate: Int) -> Int {
        (sampleRate * 256) / 245
    }

    private static func filterShift(bytesPerSample: Int) throws -> Int32 {
        switch bytesPerSample {
        case 1: return 10
        case 2: return 9
        case 3: return 10
        default:
            throw FFmpegError.invalidArguments(
                "TTA1 only supports 8-bit, 16-bit, or 24-bit PCM (got \(bytesPerSample * 8)-bit)")
        }
    }

    private static func predictorShift(bytesPerSample: Int) -> Int32 {
        bytesPerSample == 1 ? 4 : 5
    }

    // MARK: - SIMD8 Adaptive Hybrid Filter

    private struct TTAFilter {
        let shift: Int32
        let round: Int32
        var error: Int32 = 0
        var qm: SIMD8<Int32> = .zero
        var dx: SIMD8<Int32> = .zero
        var dl: SIMD8<Int32> = .zero

        init(shift: Int32) {
            self.shift = shift
            self.round = Int32(1) << (shift - 1)
        }

        @inline(__always)
        mutating func decode(_ input: Int32) -> Int32 {
            if error < 0 {
                qm &-= dx
            } else if error > 0 {
                qm &+= dx
            }
            let prod = dl &* qm
            let sum =
                round
                &+ prod[0] &+ prod[1] &+ prod[2] &+ prod[3]
                &+ prod[4] &+ prod[5] &+ prod[6] &+ prod[7]

            let d4 = dl[4]
            let d5 = dl[5]
            let d6 = dl[6]
            let d7 = dl[7]

            dx = SIMD8<Int32>(
                dx[1], dx[2], dx[3], dx[4],
                (d4 >> 30) | 1,
                ((d5 >> 30) | 2) & ~1,
                ((d6 >> 30) | 2) & ~1,
                ((d7 >> 30) | 4) & ~3
            )

            error = input
            let val = input &+ (sum >> shift)

            let new6 = val &- d7
            let new5 = (0 &- d6) &+ new6
            let new4 = (0 &- d5) &+ new5
            dl = SIMD8<Int32>(dl[1], dl[2], dl[3], d4, new4, new5, new6, val)
            return val
        }

        @inline(__always)
        mutating func encode(_ input: Int32) -> Int32 {
            if error < 0 {
                qm &-= dx
            } else if error > 0 {
                qm &+= dx
            }
            let prod = dl &* qm
            let sum =
                round
                &+ prod[0] &+ prod[1] &+ prod[2] &+ prod[3]
                &+ prod[4] &+ prod[5] &+ prod[6] &+ prod[7]

            let d4 = dl[4]
            let d5 = dl[5]
            let d6 = dl[6]
            let d7 = dl[7]

            dx = SIMD8<Int32>(
                dx[1], dx[2], dx[3], dx[4],
                (d4 >> 30) | 1,
                ((d5 >> 30) | 2) & ~1,
                ((d6 >> 30) | 2) & ~1,
                ((d7 >> 30) | 4) & ~3
            )

            let val = input &- (sum >> shift)
            error = val

            let new6 = input &- d7
            let new5 = (0 &- d6) &+ new6
            let new4 = (0 &- d5) &+ new5
            dl = SIMD8<Int32>(dl[1], dl[2], dl[3], d4, new4, new5, new6, input)
            return val
        }
    }

    // MARK: - Dual Golomb-Rice State

    private struct TTARice {
        var k0: Int = 10
        var k1: Int = 10
        var sum0: UInt64 = 1 << 14
        var sum1: UInt64 = 1 << 14

        @inline(__always)
        mutating func update0(_ value: UInt64) {
            sum0 = (sum0 - (sum0 >> 4)) &+ value
            if k0 > 0 && sum0 < TTACodec.shift16[k0] {
                k0 -= 1
            } else if k0 < 31 && sum0 > TTACodec.shift16[k0 + 1] {
                k0 += 1
            }
        }

        @inline(__always)
        mutating func update1(_ value: UInt64) {
            sum1 = (sum1 - (sum1 >> 4)) &+ value
            if k1 > 0 && sum1 < TTACodec.shift16[k1] {
                k1 -= 1
            } else if k1 < 31 && sum1 > TTACodec.shift16[k1 + 1] {
                k1 += 1
            }
        }
    }

    // MARK: - LSB-First Bitstream Reader & Writer

    private struct LSBReader {
        let bytes: [UInt8]
        var pos: Int
        let end: Int
        var cache: UInt64 = 0
        var bitCount: Int = 0

        init(bytes: [UInt8], start: Int, end: Int) {
            self.bytes = bytes
            self.pos = start
            self.end = end
        }

        @inline(__always)
        mutating func fill(_ needed: Int) {
            while bitCount < needed {
                let b: UInt64 = pos < end ? UInt64(bytes[pos]) : 0
                pos += 1
                cache |= b << bitCount
                bitCount += 8
            }
        }

        @inline(__always)
        mutating func readBits(_ count: Int) -> UInt64 {
            if count == 0 { return 0 }
            fill(count)
            let mask: UInt64 = count == 64 ? UInt64.max : ((UInt64(1) << count) - 1)
            let value = cache & mask
            cache >>= count
            bitCount -= count
            return value
        }

        @inline(__always)
        mutating func readUnary() throws -> UInt64 {
            var unary: UInt64 = 0
            while true {
                if bitCount == 0 {
                    if pos >= end {
                        throw FFmpegError.mediaFailure("Truncated TTA1 bitstream while reading unary prefix")
                    }
                    fill(8)
                }
                let trailingOnes = (~cache).trailingZeroBitCount
                if trailingOnes < bitCount {
                    unary &+= UInt64(trailingOnes)
                    cache >>= (trailingOnes + 1)
                    bitCount -= (trailingOnes + 1)
                    return unary
                }
                unary &+= UInt64(bitCount)
                cache = 0
                bitCount = 0
                if unary > 1_000_000 {
                    throw FFmpegError.mediaFailure("Corrupt TTA1 bitstream: unary prefix overflow")
                }
            }
        }
    }

    private struct LSBWriter {
        var bytes: [UInt8]
        var cache: UInt64 = 0
        var bitCount: Int = 0

        init(capacity: Int) {
            self.bytes = []
            self.bytes.reserveCapacity(capacity)
        }

        @inline(__always)
        mutating func writeBits(_ value: UInt64, count: Int) {
            if count == 0 { return }
            let mask: UInt64 = count == 64 ? UInt64.max : ((UInt64(1) << count) - 1)
            cache |= (value & mask) << bitCount
            bitCount += count
            while bitCount >= 8 {
                bytes.append(UInt8(cache & 0xFF))
                cache >>= 8
                bitCount -= 8
            }
        }

        @inline(__always)
        mutating func writeUnary(_ count: UInt64) {
            var rem = count
            while rem > 0 {
                let chunk = Int(min(rem, 32))
                let ones = (UInt64(1) << chunk) - 1
                writeBits(ones, count: chunk)
                rem -= UInt64(chunk)
            }
            writeBits(0, count: 1)
        }

        mutating func flush() {
            if bitCount > 0 {
                bytes.append(UInt8(cache & 0xFF))
                cache = 0
                bitCount = 0
            }
        }
    }

    // MARK: - Little-Endian Helpers

    @inline(__always)
    private static func readLE16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    @inline(__always)
    private static func readLE32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    @inline(__always)
    private static func appendLE16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    @inline(__always)
    private static func appendLE32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    // MARK: - Container Header & Seek Table Parsing

    /// Skips an optional leading ID3v2 tag before the `TTA1` header.
    private static func skipLeadingID3v2(_ bytes: [UInt8]) -> Int {
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else {
            return 0
        }
        let size =
            (Int(bytes[6] & 0x7F) << 21)
            | (Int(bytes[7] & 0x7F) << 14)
            | (Int(bytes[8] & 0x7F) << 7)
            | Int(bytes[9] & 0x7F)
        let hasFooter = (bytes[5] & 0x10) != 0
        let total = 10 + size + (hasFooter ? 10 : 0)
        return total <= bytes.count ? total : 0
    }

    public static func parseHeader(_ data: Data) throws -> Header {
        let bytes = Array(data)
        return try parseHeader(bytes)
    }

    private static func parseHeader(_ bytes: [UInt8]) throws -> Header {
        let off = skipLeadingID3v2(bytes)
        guard off + 22 <= bytes.count else {
            throw FFmpegError.mediaFailure("TTA1 file too short for 22-byte header")
        }
        guard bytes[off] == 0x54, bytes[off + 1] == 0x54, bytes[off + 2] == 0x41, bytes[off + 3] == 0x31
        else {
            throw FFmpegError.mediaFailure("Invalid TTA1 signature (expected 'TTA1')")
        }

        let audioFormat = readLE16(bytes, at: off + 4)
        let channels = Int(readLE16(bytes, at: off + 6))
        let bitsPerSample = Int(readLE16(bytes, at: off + 8))
        let sampleRate = Int(readLE32(bytes, at: off + 10))
        let dataLength = Int(readLE32(bytes, at: off + 14))
        let headerCRC = readLE32(bytes, at: off + 18)

        let computedHeaderCRC = crc32(bytes, offset: off, count: 18)
        guard computedHeaderCRC == headerCRC else {
            throw FFmpegError.mediaFailure(
                String(
                    format: "TTA1 header CRC-32 mismatch (expected 0x%08X, got 0x%08X)",
                    headerCRC, computedHeaderCRC))
        }
        guard audioFormat == 1 else {
            throw FFmpegError.unsupportedFormat("Unsupported TTA1 audio format \(audioFormat) (expected 1=PCM)")
        }
        guard channels >= 1 && channels <= 255 else {
            throw FFmpegError.mediaFailure("Invalid TTA1 channel count \(channels)")
        }
        guard bitsPerSample >= 1 && bitsPerSample <= 24 else {
            throw FFmpegError.unsupportedFormat("Unsupported TTA1 bits per sample \(bitsPerSample)")
        }
        guard sampleRate >= 1 && sampleRate <= 1_000_000 else {
            throw FFmpegError.mediaFailure("Invalid TTA1 sample rate \(sampleRate)")
        }

        let frameLen = standardFrameLength(sampleRate: sampleRate)
        guard frameLen > 0 else {
            throw FFmpegError.mediaFailure("Invalid TTA1 frame length for sample rate \(sampleRate)")
        }
        let frameCount = dataLength == 0 ? 0 : (dataLength + frameLen - 1) / frameLen
        let seekTableOffset = off + 22
        let seekTableBytes = frameCount * 4
        guard seekTableOffset + seekTableBytes + 4 <= bytes.count else {
            throw FFmpegError.mediaFailure("TTA1 file truncated in seek table")
        }

        let seekCRC = readLE32(bytes, at: seekTableOffset + seekTableBytes)
        let computedSeekCRC = crc32(bytes, offset: seekTableOffset, count: seekTableBytes)
        guard computedSeekCRC == seekCRC else {
            throw FFmpegError.mediaFailure(
                String(
                    format: "TTA1 seek table CRC-32 mismatch (expected 0x%08X, got 0x%08X)",
                    seekCRC, computedSeekCRC))
        }

        var frameSizes = [UInt32](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            frameSizes[i] = readLE32(bytes, at: seekTableOffset + i * 4)
        }

        return Header(
            audioFormat: audioFormat,
            channels: channels,
            bitsPerSample: bitsPerSample,
            sampleRate: sampleRate,
            dataLength: dataLength,
            frameLength: frameLen,
            frameCount: frameCount,
            frameSizes: frameSizes,
            headerCRC32: headerCRC,
            seekTableCRC32: seekCRC,
            audioDataOffset: seekTableOffset + seekTableBytes + 4
        )
    }

    // MARK: - Decoder

    /// Decodes a complete `.tta` TTA1 container into exact interleaved signed PCM samples.
    public static func decode(_ data: Data) throws -> DecodedAudio {
        let bytes = Array(data)
        let header = try parseHeader(bytes)
        let channels = header.channels
        let bpsBytes = header.bytesPerSample
        let fShift = try filterShift(bytesPerSample: bpsBytes)
        let pShift = predictorShift(bytesPerSample: bpsBytes)

        var output = [Int32](repeating: 0, count: header.dataLength * channels)
        var frameOffset = header.audioDataOffset
        var remainingFrames = header.dataLength
        var outCursor = 0

        var filters = [TTAFilter](repeating: TTAFilter(shift: fShift), count: channels)
        var rices = [TTARice](repeating: TTARice(), count: channels)
        var lasts = [Int32](repeating: 0, count: channels)
        var row = [Int32](repeating: 0, count: channels)

        for (frameIndex, frameSizeU32) in header.frameSizes.enumerated() {
            let frameSize = Int(frameSizeU32)
            guard frameSize >= 4, frameOffset + frameSize <= bytes.count else {
                throw FFmpegError.mediaFailure("TTA1 frame \(frameIndex) truncated or invalid size \(frameSize)")
            }
            let payloadLen = frameSize - 4
            let expectedCRC = readLE32(bytes, at: frameOffset + payloadLen)
            let actualCRC = crc32(bytes, offset: frameOffset, count: payloadLen)
            guard actualCRC == expectedCRC else {
                throw FFmpegError.mediaFailure(
                    String(
                        format: "TTA1 frame %d CRC-32 mismatch (expected 0x%08X, got 0x%08X)",
                        frameIndex, expectedCRC, actualCRC))
            }

            let sampleFramesInBlock = min(header.frameLength, remainingFrames)
            remainingFrames -= sampleFramesInBlock

            for c in 0..<channels {
                filters[c] = TTAFilter(shift: fShift)
                rices[c] = TTARice()
                lasts[c] = 0
            }

            var reader = LSBReader(bytes: bytes, start: frameOffset, end: frameOffset + payloadLen)

            for _ in 0..<sampleFramesInBlock {
                for c in 0..<channels {
                    let unary = try reader.readUnary()
                    let k: Int
                    let depth: Int
                    let adjUnary: UInt64
                    if unary == 0 {
                        k = rices[c].k0
                        depth = 0
                        adjUnary = 0
                    } else {
                        k = rices[c].k1
                        depth = 1
                        adjUnary = unary - 1
                    }

                    var value = (adjUnary << k) | reader.readBits(k)
                    if depth == 1 {
                        rices[c].update1(value)
                        value &+= UInt64(1) << rices[c].k0
                    }
                    rices[c].update0(value)

                    var sample: Int32 =
                        (value & 1) != 0
                        ? Int32(truncatingIfNeeded: (value &+ 1) >> 1)
                        : 0 &- Int32(truncatingIfNeeded: value >> 1)

                    sample = filters[c].decode(sample)
                    let predicted = Int32(
                        truncatingIfNeeded: ((Int64(lasts[c]) << pShift) - Int64(lasts[c])) >> pShift)
                    sample = sample &+ predicted
                    lasts[c] = sample
                    row[c] = sample
                }

                if channels > 1 {
                    // C integer division toward zero matches TTA1 stereo/multi-channel decorrelation
                    var prev = row[channels - 1] &+ (row[channels - 2] / 2)
                    row[channels - 1] = prev
                    var c = channels - 2
                    while c >= 0 {
                        prev = prev &- row[c]
                        row[c] = prev
                        c -= 1
                    }
                }

                for c in 0..<channels {
                    output[outCursor] = row[c]
                    outCursor += 1
                }
            }

            frameOffset += frameSize
        }

        return DecodedAudio(header: header, samples: output)
    }

    // MARK: - Encoder

    /// Encodes interleaved signed PCM samples (`Int32`) into a complete `.tta` TTA1 container.
    ///
    /// Sample ranges:
    /// - 8-bit (`bitsPerSample == 8`): `-128...127` (centered from `u8` via `Int32(u) - 128`)
    /// - 16-bit (`bitsPerSample == 16`): `-32768...32767`
    /// - 24-bit (`bitsPerSample == 24`): `-8388608...8388607`
    public static func encode(
        samples: [Int32],
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int = 16
    ) throws -> Data {
        guard channels >= 1 && channels <= 255 else {
            throw FFmpegError.invalidArguments("TTA1 channels must be between 1 and 255 (got \(channels))")
        }
        guard bitsPerSample == 8 || bitsPerSample == 16 || bitsPerSample == 24 else {
            throw FFmpegError.invalidArguments(
                "TTA1 bitsPerSample must be 8, 16, or 24 (got \(bitsPerSample))")
        }
        guard sampleRate >= 1 && sampleRate <= 1_000_000 else {
            throw FFmpegError.invalidArguments("TTA1 sampleRate out of range (\(sampleRate))")
        }
        guard samples.count % channels == 0 else {
            throw FFmpegError.invalidArguments(
                "Sample count \(samples.count) is not divisible by channel count \(channels)")
        }

        let dataLength = samples.count / channels
        let frameLen = standardFrameLength(sampleRate: sampleRate)
        let bpsBytes = (bitsPerSample + 7) / 8
        let fShift = try filterShift(bytesPerSample: bpsBytes)
        let pShift = predictorShift(bytesPerSample: bpsBytes)

        var encodedFrames: [Data] = []
        let expectedFrameCount = dataLength == 0 ? 0 : (dataLength + frameLen - 1) / frameLen
        encodedFrames.reserveCapacity(expectedFrameCount)

        var filters = [TTAFilter](repeating: TTAFilter(shift: fShift), count: channels)
        var rices = [TTARice](repeating: TTARice(), count: channels)
        var lasts = [Int32](repeating: 0, count: channels)
        var row = [Int32](repeating: 0, count: channels)

        var frameStart = 0
        while frameStart < dataLength {
            let blockFrames = min(frameLen, dataLength - frameStart)
            var writer = LSBWriter(capacity: blockFrames * channels * bpsBytes + 64)

            for c in 0..<channels {
                filters[c] = TTAFilter(shift: fShift)
                rices[c] = TTARice()
                lasts[c] = 0
            }

            for f in 0..<blockFrames {
                let base = (frameStart + f) * channels
                if channels == 1 {
                    row[0] = samples[base]
                } else {
                    for c in 0..<(channels - 1) {
                        row[c] = samples[base + c + 1] &- samples[base + c]
                    }
                    row[channels - 1] = samples[base + channels - 1] &- (row[channels - 2] / 2)
                }

                for c in 0..<channels {
                    let orig = row[c]
                    let predicted = Int32(
                        truncatingIfNeeded: ((Int64(lasts[c]) << pShift) - Int64(lasts[c])) >> pShift)
                    lasts[c] = orig
                    var val = orig &- predicted
                    val = filters[c].encode(val)

                    let folded: UInt64 =
                        val > 0
                        ? (UInt64(val) &* 2) &- 1
                        : (UInt64(-Int64(val)) &* 2)

                    let k0 = rices[c].k0
                    let threshold = UInt64(1) << k0
                    if folded < threshold {
                        writer.writeUnary(0)
                        writer.writeBits(folded, count: k0)
                    } else {
                        let rem = folded - threshold
                        let k1 = rices[c].k1
                        let unary = 1 + (rem >> k1)
                        writer.writeUnary(unary)
                        let k1Mask: UInt64 = k1 == 0 ? 0 : ((UInt64(1) << k1) - 1)
                        writer.writeBits(rem & k1Mask, count: k1)
                        rices[c].update1(rem)
                    }
                    rices[c].update0(folded)
                }
            }

            writer.flush()
            let frameCRC = crc32(writer.bytes, offset: 0, count: writer.bytes.count)
            var frameData = Data(capacity: writer.bytes.count + 4)
            frameData.append(contentsOf: writer.bytes)
            appendLE32(&frameData, frameCRC)
            encodedFrames.append(frameData)

            frameStart += blockFrames
        }

        let totalPayload = encodedFrames.reduce(0) { $0 + $1.count }
        var out = Data(capacity: 22 + encodedFrames.count * 4 + 4 + totalPayload)

        // 22-byte TTA1 Header
        var hdr = Data(capacity: 22)
        hdr.append(contentsOf: "TTA1".utf8)
        appendLE16(&hdr, 1)  // PCM
        appendLE16(&hdr, UInt16(channels))
        appendLE16(&hdr, UInt16(bitsPerSample))
        appendLE32(&hdr, UInt32(sampleRate))
        appendLE32(&hdr, UInt32(dataLength))
        let hdrCRC = crc32(hdr)
        appendLE32(&hdr, hdrCRC)
        out.append(hdr)

        // Seek table + CRC-32
        var seekTable = Data(capacity: encodedFrames.count * 4 + 4)
        for frame in encodedFrames {
            appendLE32(&seekTable, UInt32(frame.count))
        }
        let seekCRC = crc32(seekTable)
        appendLE32(&seekTable, seekCRC)
        out.append(seekTable)

        // Encoded frames
        for frame in encodedFrames {
            out.append(frame)
        }

        return out
    }

    /// Convenience encoder for 16-bit interleaved PCM `[Int16]`.
    public static func encode(samples: [Int16], sampleRate: Int, channels: Int) throws -> Data {
        try encode(
            samples: samples.map(Int32.init),
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: 16
        )
    }

    /// Encodes raw interleaved PCM bytes (`u8`, `s16le`, or `s24le`) directly into TTA1 without float conversion.
    public static func encodeRawPCM(
        _ rawBytes: Data,
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int
    ) throws -> Data {
        let bytes = Array(rawBytes)
        let samples: [Int32]
        switch bitsPerSample {
        case 8:
            samples = bytes.map { Int32($0) - 128 }
        case 16:
            let count = bytes.count / 2
            var s = [Int32](repeating: 0, count: count)
            for i in 0..<count {
                let u = UInt16(bytes[i * 2]) | (UInt16(bytes[i * 2 + 1]) << 8)
                s[i] = Int32(Int16(bitPattern: u))
            }
            samples = s
        case 24:
            let count = bytes.count / 3
            var s = [Int32](repeating: 0, count: count)
            for i in 0..<count {
                let b0 = Int32(bytes[i * 3])
                let b1 = Int32(bytes[i * 3 + 1]) << 8
                let b2 = Int32(Int8(bitPattern: bytes[i * 3 + 2])) << 16
                s[i] = b0 | b1 | b2
            }
            samples = s
        default:
            throw FFmpegError.invalidArguments("TTA1 raw PCM supports 8, 16, or 24 bits per sample")
        }
        return try encode(
            samples: samples,
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bitsPerSample
        )
    }

    /// Parses a standard uncompressed PCM RIFF/WAVE file (8, 16, or 24-bit) into exact integer samples
    /// so `.wav -> .tta` transcoding stays 100% bit-exact without float quantization.
    public static func readLosslessPCMFromWAV(
        url: URL
    ) -> (samples: [Int32], sampleRate: Int, channels: Int, bitsPerSample: Int)? {
        guard let data = try? Data(contentsOf: url), data.count >= 44 else { return nil }
        let bytes = Array(data)
        guard bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,  // RIFF
            bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45  // WAVE
        else { return nil }

        var audioFmt: UInt16 = 0
        var channels = 0
        var sampleRate = 0
        var bitsPerSample = 0
        var pcmOffset = -1
        var pcmSize = 0

        var cursor = 12
        while cursor + 8 <= bytes.count {
            let chunkID = String(decoding: bytes[cursor..<(cursor + 4)], as: UTF8.self)
            let chunkSize = Int(readLE32(bytes, at: cursor + 4))
            let bodyStart = cursor + 8
            guard bodyStart + chunkSize <= bytes.count else { break }

            if chunkID == "fmt " && chunkSize >= 16 {
                audioFmt = readLE16(bytes, at: bodyStart)
                channels = Int(readLE16(bytes, at: bodyStart + 2))
                sampleRate = Int(readLE32(bytes, at: bodyStart + 4))
                bitsPerSample = Int(readLE16(bytes, at: bodyStart + 14))
            } else if chunkID == "data" {
                pcmOffset = bodyStart
                pcmSize = chunkSize
            }
            cursor = bodyStart + chunkSize + (chunkSize & 1)
        }

        guard audioFmt == 1, channels >= 1, sampleRate > 0,
            bitsPerSample == 8 || bitsPerSample == 16 || bitsPerSample == 24,
            pcmOffset >= 0, pcmOffset + pcmSize <= bytes.count
        else { return nil }

        let pcmSlice = Data(bytes[pcmOffset..<(pcmOffset + pcmSize)])
        let samples: [Int32]
        switch bitsPerSample {
        case 8:
            samples = pcmSlice.map { Int32($0) - 128 }
        case 16:
            let count = pcmSize / 2
            var out = [Int32](repeating: 0, count: count)
            for i in 0..<count {
                let u = readLE16(bytes, at: pcmOffset + i * 2)
                out[i] = Int32(Int16(bitPattern: u))
            }
            samples = out
        case 24:
            let count = pcmSize / 3
            var out = [Int32](repeating: 0, count: count)
            for i in 0..<count {
                let b0 = Int32(bytes[pcmOffset + i * 3])
                let b1 = Int32(bytes[pcmOffset + i * 3 + 1]) << 8
                let b2 = Int32(Int8(bitPattern: bytes[pcmOffset + i * 3 + 2])) << 16
                out[i] = b0 | b1 | b2
            }
            samples = out
        default:
            return nil
        }

        return (samples, sampleRate, channels, bitsPerSample)
    }

    // MARK: - MediaProbe Support

    public static func probe(url: URL, displayPath: String? = nil) throws -> MediaProbe {
        let data = try Data(contentsOf: url)
        let header = try parseHeader(data)
        let dur = header.durationSeconds
        let bitrate = dur > 0 ? Int(Double(data.count * 8) / dur) : nil
        let durStr = String(format: "%.6f", dur)

        let stream = MediaProbe.Stream(
            index: 0,
            id: "0x0",
            codec_name: "tta",
            codec_long_name: "TTA (True Audio)",
            codec_type: "audio",
            codec_tag_string: "TTA1",
            media_subtype: "tta ",
            width: nil,
            height: nil,
            pix_fmt: nil,
            r_frame_rate: nil,
            avg_frame_rate: nil,
            start_time: "0.000000",
            duration: durStr,
            bit_rate: bitrate.map(String.init),
            sample_fmt: header.sampleFormatName,
            sample_rate: "\(header.sampleRate)",
            channels: UInt32(header.channels),
            bits_per_sample: UInt32(header.bitsPerSample)
        )

        let format = MediaProbe.Format(
            filename: displayPath ?? url.path(percentEncoded: false),
            nb_streams: 1,
            format_name: "tta",
            format_long_name: "TTA (True Audio)",
            start_time: "0.000000",
            duration: durStr,
            size: "\(data.count)",
            bit_rate: bitrate.map(String.init),
            tags: nil
        )

        return MediaProbe(streams: [stream], format: format)
    }
}
