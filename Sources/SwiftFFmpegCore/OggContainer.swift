import AVFoundation
import CoreMedia
import Foundation
import System

/// Pure-Swift RFC 3533 Ogg bitstream & RFC 7845 Ogg/Opus container demuxer, prober, and muxer.
public enum OggContainer {
    public struct Page: Sendable {
        public let headerType: UInt8
        public let granulePosition: UInt64
        public let serialNumber: UInt32
        public let sequenceNumber: UInt32
        public let segments: [Data]
    }

    public struct OpusInfo: Sendable {
        public let channels: UInt8
        public let preSkip: UInt16
        public let inputSampleRate: UInt32
        public let outputGain: Int16
        public let packets: [Data]
        public let totalGranuleSamples: UInt64
    }

    // Standard Ogg CRC-32 (polynomial 0x04C11DB7, non-reflected, init 0, no final XOR)
    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var r = UInt32(i) << 24
            for _ in 0..<8 {
                if (r & 0x8000_0000) != 0 {
                    r = (r << 1) ^ 0x04C1_1DB7
                } else {
                    r <<= 1
                }
            }
            table[i] = r
        }
        return table
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for b in data {
            let idx = Int(((crc >> 24) ^ UInt32(b)) & 0xFF)
            crc = (crc << 8) ^ crcTable[idx]
        }
        return crc
    }

    public static func buildPage(
        headerType: UInt8,
        granulePosition: UInt64,
        serialNumber: UInt32,
        sequenceNumber: UInt32,
        packets: [Data]
    ) -> Data {
        var lacing: [UInt8] = []
        var payload = Data()
        for pkt in packets {
            payload.append(pkt)
            var rem = pkt.count
            while rem >= 255 {
                lacing.append(255)
                rem -= 255
            }
            lacing.append(UInt8(rem))
        }

        var page = Data(capacity: 27 + lacing.count + payload.count)
        page.append(contentsOf: [0x4F, 0x67, 0x67, 0x53])  // "OggS"
        page.append(0)  // version
        page.append(headerType)
        appendLE64(&page, granulePosition)
        appendLE32(&page, serialNumber)
        appendLE32(&page, sequenceNumber)
        let crcOffset = page.count
        appendLE32(&page, 0)
        page.append(UInt8(lacing.count))
        page.append(contentsOf: lacing)
        page.append(payload)

        let sum = crc32(page)
        page[crcOffset + 0] = UInt8(sum & 0xFF)
        page[crcOffset + 1] = UInt8((sum >> 8) & 0xFF)
        page[crcOffset + 2] = UInt8((sum >> 16) & 0xFF)
        page[crcOffset + 3] = UInt8((sum >> 24) & 0xFF)
        return page
    }

    public static func parsePages(from data: Data) throws -> [Page] {
        let bytes = Array(data)
        var pos = 0
        var pages: [Page] = []

        while pos + 27 <= bytes.count {
            guard bytes[pos] == 0x4F, bytes[pos + 1] == 0x67, bytes[pos + 2] == 0x67, bytes[pos + 3] == 0x53 else {
                pos += 1
                continue
            }
            let headerType = bytes[pos + 5]
            let granule = readLE64(bytes, pos + 6)
            let serial = readLE32(bytes, pos + 14)
            let seq = readLE32(bytes, pos + 18)
            let segCount = Int(bytes[pos + 26])
            let tableStart = pos + 27
            guard tableStart + segCount <= bytes.count else { break }

            var bodyPos = tableStart + segCount
            var packets: [Data] = []
            var current = Data()
            for i in 0..<segCount {
                let segLen = Int(bytes[tableStart + i])
                guard bodyPos + segLen <= bytes.count else { break }
                current.append(contentsOf: bytes[bodyPos..<(bodyPos + segLen)])
                bodyPos += segLen
                if segLen < 255 {
                    packets.append(current)
                    current = Data()
                }
            }
            if !current.isEmpty {
                packets.append(current)
            }
            pages.append(
                Page(
                    headerType: headerType,
                    granulePosition: granule,
                    serialNumber: serial,
                    sequenceNumber: seq,
                    segments: packets
                )
            )
            pos = bodyPos
        }

        guard !pages.isEmpty else {
            throw FFmpegError.mediaFailure("No valid OggS pages found.")
        }
        return pages
    }

    public static func parseOpus(url: URL) throws -> OpusInfo {
        let data = try Data(contentsOf: url)
        let pages = try parsePages(from: data)
        guard let headPkt = pages.first?.segments.first,
            headPkt.count >= 19,
            String(decoding: headPkt.prefix(8), as: UTF8.self) == "OpusHead"
        else {
            throw FFmpegError.unsupportedCodec("Ogg stream is not OpusHead")
        }
        let hb = Array(headPkt)
        let channels = hb[9]
        let preSkip = UInt16(hb[10]) | (UInt16(hb[11]) << 8)
        let inputRate = readLE32(hb, 12)
        let gain = Int16(bitPattern: UInt16(hb[16]) | (UInt16(hb[17]) << 8))

        var audioPackets: [Data] = []
        var maxGranule: UInt64 = 0
        for (pageIdx, page) in pages.enumerated() {
            if pageIdx == 0 { continue }
            if pageIdx == 1, let first = page.segments.first,
                first.count >= 8,
                String(decoding: first.prefix(8), as: UTF8.self) == "OpusTags"
            {
                if page.segments.count > 1 {
                    audioPackets.append(contentsOf: page.segments.dropFirst())
                }
                continue
            }
            if page.granulePosition != UInt64.max {
                maxGranule = max(maxGranule, page.granulePosition)
            }
            audioPackets.append(contentsOf: page.segments)
        }

        return OpusInfo(
            channels: channels,
            preSkip: preSkip,
            inputSampleRate: inputRate > 0 ? inputRate : 48_000,
            outputGain: gain,
            packets: audioPackets,
            totalGranuleSamples: maxGranule
        )
    }

    public static func probe(url: URL, displayPath: String) throws -> MediaProbe {
        let info = try parseOpus(url: url)
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let effectiveSamples =
            info.totalGranuleSamples > UInt64(info.preSkip)
            ? Double(info.totalGranuleSamples - UInt64(info.preSkip))
            : Double(info.packets.count * 960)
        let durationSec = effectiveSamples / 48_000.0
        let durStr = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), durationSec)
        let bitRateStr: String? =
            if let sz = fileSize, durationSec > 0 {
                String(Int((Double(sz) * 8.0 / durationSec).rounded()))
            } else {
                nil
            }

        let stream = MediaProbe.Stream(
            index: 0,
            id: "0x1",
            codec_name: "opus",
            codec_long_name: "Opus",
            codec_type: "audio",
            codec_tag_string: "Opus",
            media_subtype: "opus",
            width: nil,
            height: nil,
            pix_fmt: nil,
            r_frame_rate: nil,
            avg_frame_rate: nil,
            start_time: "0.000000",
            duration: durStr,
            bit_rate: bitRateStr,
            sample_fmt: "fltp",
            sample_rate: "48000",
            channels: UInt32(info.channels),
            bits_per_sample: nil,
            tags: nil
        )
        return MediaProbe(
            streams: [stream],
            format: MediaProbe.Format(
                filename: displayPath,
                nb_streams: 1,
                format_name: "ogg",
                format_long_name: "Ogg",
                start_time: "0.000000",
                duration: durStr,
                size: fileSize.map(String.init),
                bit_rate: bitRateStr,
                tags: nil
            ),
            chapters: nil
        )
    }

    public static func encodeOggOpus(
        channels: UInt8,
        inputSampleRate: UInt32,
        preSkip: UInt16 = 312,
        packets: [Data],
        samplesPerPacket: UInt64 = 960
    ) -> Data {
        var out = Data()
        let serial: UInt32 = 0x5357_4646  // "SWFF"
        let opusHead = MatroskaContainer.buildOpusHead(
            channels: channels,
            inputSampleRate: inputSampleRate,
            preSkip: preSkip
        )
        out.append(
            buildPage(
                headerType: 0x02, granulePosition: 0, serialNumber: serial, sequenceNumber: 0, packets: [opusHead]))

        var tags = Data("OpusTags".utf8)
        let vendor = Data("SwiftFFmpeg 0.5.0".utf8)
        appendLE32(&tags, UInt32(vendor.count))
        tags.append(vendor)
        appendLE32(&tags, 0)
        out.append(
            buildPage(headerType: 0x00, granulePosition: 0, serialNumber: serial, sequenceNumber: 1, packets: [tags]))

        var seq: UInt32 = 2
        var granule: UInt64 = UInt64(preSkip)
        let chunkSize = 25
        var idx = 0
        while idx < packets.count {
            let end = min(packets.count, idx + chunkSize)
            let batch = Array(packets[idx..<end])
            granule += UInt64(batch.count) * samplesPerPacket
            let isLast = (end == packets.count)
            let flags: UInt8 = isLast ? 0x04 : 0x00
            out.append(
                buildPage(
                    headerType: flags,
                    granulePosition: granule,
                    serialNumber: serial,
                    sequenceNumber: seq,
                    packets: batch
                )
            )
            seq += 1
            idx = end
        }
        return out
    }

    public static func muxFromAsset(job: TranscodeJob) async throws {
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        guard let audioTrack = tracks.first(where: { $0.mediaType == .audio }) else {
            throw FFmpegError.noMatchingStream("0:a:0")
        }
        let descs = try await audioTrack.load(.formatDescriptions)
        let asbd = descs.first.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
        let channels = UInt8(max(1, min(8, Int(asbd?.mChannelsPerFrame ?? 2))))
        let sampleRate = UInt32(asbd?.mSampleRate ?? 48_000)

        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
        let provider = reader.outputProvider(for: out)
        try reader.start()

        var packets: [Data] = []
        while let sample = try await provider.next() {
            sample.withUnsafeSampleBuffer { cmBuf in
                guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return }
                var total = 0
                var ptr: UnsafeMutablePointer<CChar>?
                guard
                    CMBlockBufferGetDataPointer(
                        block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &total, dataPointerOut: &ptr
                    ) == noErr, let ptr, total > 0
                else { return }
                packets.append(Data(bytes: ptr, count: total))
            }
        }
        try AssetReaderGuard.verifyCompleted(reader, context: "Ogg/Opus mux reader")

        let oggData = encodeOggOpus(channels: channels, inputSampleRate: sampleRate, packets: packets)
        let (fd, shouldClose) = try OutputStaging.openWritableDescriptor(
            path: job.outputPath,
            overwrite: job.overwriteExisting
        )
        defer { if shouldClose { try? fd.close() } }
        try oggData.withUnsafeBytes { raw in
            try RawPixelPipeline.writeAll(raw, to: fd)
        }
    }

    private static func appendLE32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private static func appendLE64(_ data: inout Data, _ v: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) {
            data.append(UInt8((v >> shift) & 0xFF))
        }
    }

    private static func readLE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    private static func readLE64(_ b: [UInt8], _ o: Int) -> UInt64 {
        var res: UInt64 = 0
        for i in 0..<8 {
            res |= UInt64(b[o + i]) << (i * 8)
        }
        return res
    }
}
