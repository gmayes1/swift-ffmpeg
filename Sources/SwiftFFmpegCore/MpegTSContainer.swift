import AVFoundation
import CoreMedia
import Foundation

public enum MpegTSContainer {
    private static let packetSize = 188
    private static let syncByte: UInt8 = 0x47
    private static let patPID: UInt16 = 0x0000
    private static let pmtPID: UInt16 = 0x1000
    private static let videoPID: UInt16 = 0x0100
    private static let audioPID: UInt16 = 0x0101

    public struct StreamSummary: Sendable {
        public let pid: UInt16
        public let streamType: UInt8
        public let codecName: String
        public let codecType: String
    }

    public static func probe(url: URL, displayPath: String) throws -> MediaProbe {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let fileSize = data.count
        var pmtPidFound: UInt16 = pmtPID
        var summaries: [StreamSummary] = []

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var offset = 0
            while offset + packetSize <= raw.count {
                guard base[offset] == syncByte else {
                    offset += 1
                    continue
                }
                let pid = (UInt16(base[offset + 1] & 0x1F) << 8) | UInt16(base[offset + 2])
                let pusi = (base[offset + 1] & 0x40) != 0
                let afc = (base[offset + 3] >> 4) & 0x03
                var payloadOffset = offset + 4
                if afc == 2 || afc == 3 {
                    let adaptLen = Int(base[payloadOffset])
                    payloadOffset += 1 + adaptLen
                }
                if (afc == 1 || afc == 3), pusi, payloadOffset < offset + packetSize {
                    let pointerField = Int(base[payloadOffset])
                    let secStart = payloadOffset + 1 + pointerField
                    if secStart + 8 <= offset + packetSize {
                        if pid == patPID && base[secStart] == 0x00 {
                            pmtPidFound = (UInt16(base[secStart + 10] & 0x1F) << 8) | UInt16(base[secStart + 11])
                        } else if pid == pmtPidFound && base[secStart] == 0x02 {
                            let secLen = (Int(base[secStart + 1] & 0x0F) << 8) | Int(base[secStart + 2])
                            let progInfoLen = (Int(base[secStart + 10] & 0x0F) << 8) | Int(base[secStart + 11])
                            var cursor = secStart + 12 + progInfoLen
                            let secEnd = min(offset + packetSize, secStart + 3 + secLen - 4)
                            while cursor + 5 <= secEnd {
                                let sType = base[cursor]
                                let ePID = (UInt16(base[cursor + 1] & 0x1F) << 8) | UInt16(base[cursor + 2])
                                let esInfoLen = (Int(base[cursor + 3] & 0x0F) << 8) | Int(base[cursor + 4])
                                let (cName, cType) = mapStreamType(sType)
                                if !summaries.contains(where: { $0.pid == ePID }) {
                                    summaries.append(StreamSummary(pid: ePID, streamType: sType, codecName: cName, codecType: cType))
                                }
                                cursor += 5 + esInfoLen
                            }
                            if !summaries.isEmpty { break }
                        }
                    }
                }
                offset += packetSize
            }
        }

        let streams = summaries.enumerated().map { idx, s in
            MediaProbe.Stream(
                index: idx, id: "0x" + String(s.pid, radix: 16),
                codec_name: s.codecName, codec_long_name: "MPEG-TS stream_type \(s.streamType)",
                codec_type: s.codecType, codec_tag_string: nil, media_subtype: nil,
                width: nil, height: nil, pix_fmt: s.codecType == "video" ? "yuv420p" : nil,
                r_frame_rate: nil, avg_frame_rate: nil, start_time: "0.000000",
                duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
                channels: nil, bits_per_sample: nil, tags: nil
            )
        }

        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath, nb_streams: streams.count,
                format_name: "mpegts", format_long_name: "MPEG-TS (MPEG-2 Transport Stream)",
                start_time: "0.000000", duration: nil,
                size: String(fileSize), bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }

    public static func muxFromAsset(job: TranscodeJob) async throws {
        let destination = URL(filePath: job.outputPath)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            switch job.overwriteExisting {
            case false: return
            case nil: throw FFmpegError.outputAlreadyExists(job.outputPath)
            case true: break
            }
        }

        let tsData = try await encodeAssetToTSBytes(inputPath: job.inputPath, job: job)
        try tsData.write(to: destination, options: .atomic)
    }

    public static func muxHLS(job: TranscodeJob) async throws {
        let playlistURL = URL(filePath: job.outputPath)
        let dir = playlistURL.deletingLastPathComponent()
        let stem = playlistURL.deletingPathExtension().lastPathComponent
        let segDuration = max(0.5, job.hlsSegmentSeconds)

        let asset = AVURLAsset(url: RemuxPipeline.makeAssetURL(from: job.inputPath), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let loadedDur = try await asset.load(.duration).seconds
        let totalDur = loadedDur.isFinite ? max(0.1, loadedDur) : 1.0
        let numSegs = max(1, Int(ceil(totalDur / segDuration)))

        var m3u8 = [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:\(Int(ceil(segDuration)))",
            "#EXT-X-MEDIA-SEQUENCE:0",
        ]

        for i in 0..<numSegs {
            let start = Double(i) * segDuration
            let dur = min(segDuration, totalDur - start)
            if dur <= 0.01 { break }
            var segJob = job
            segJob.startTimeSeconds = start
            segJob.durationSeconds = dur
            let segName = "\(stem)\(i).ts"
            let segURL = dir.appending(component: segName)
            let tsData = try await encodeAssetToTSBytes(inputPath: job.inputPath, job: segJob)
            try tsData.write(to: segURL, options: .atomic)
            m3u8.append(String(format: "#EXTINF:%.3f,", locale: Locale(identifier: "en_US_POSIX"), dur))
            m3u8.append(segName)
        }
        m3u8.append("#EXT-X-ENDLIST")
        try Data((m3u8.joined(separator: "\n") + "\n").utf8).write(to: playlistURL, options: .atomic)
    }

    private static func encodeAssetToTSBytes(inputPath: String, job: TranscodeJob) async throws -> Data {
        let asset = AVURLAsset(url: RemuxPipeline.makeAssetURL(from: inputPath), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.load(.tracks)
        let selected = try RemuxPipeline.selectTracks(
            from: tracks, maps: job.maps,
            disableVideo: job.disableVideo, disableAudio: job.disableAudio, disableSubtitles: true
        )
        let reader = try AVAssetReader(asset: asset)
        if let range = try await RemuxPipeline.resolveTimeRange(asset: asset, start: job.startTimeSeconds, duration: job.durationSeconds, to: job.toTimeSeconds) {
            reader.timeRange = range
        }

        var vProvider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?
        var aProvider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?
        var vStreamType: UInt8 = 0x1B // H.264
        var aStreamType: UInt8 = 0x0F // AAC ADTS
        var h264Params: [Data] = []
        var aacSampleRateIndex = 3 // 48000 Hz
        var aacChannels = 2

        for track in selected {
            let desc = try await track.load(.formatDescriptions).first
            let subType = desc.map(CMFormatDescriptionGetMediaSubType)
            if track.mediaType == .video && vProvider == nil {
                if subType == kCMVideoCodecType_HEVC { vStreamType = 0x24 }
                if let desc, subType == kCMVideoCodecType_H264 {
                    var count = 0
                    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                    for i in 0..<count {
                        var ptr: UnsafePointer<UInt8>?
                        var size = 0
                        if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                           let ptr {
                            h264Params.append(Data(bytes: ptr, count: size))
                        }
                    }
                }
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                vProvider = reader.outputProvider(for: out)
            } else if track.mediaType == .audio && aProvider == nil {
                aStreamType = 0x0F
                if let asbd = desc.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee {
                    aacChannels = Int(asbd.mChannelsPerFrame)
                    aacSampleRateIndex = adtsSampleRateIndex(Int(asbd.mSampleRate))
                }
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                aProvider = reader.outputProvider(for: out)
            }
        }

        try reader.start()
        var out = Data()
        var patCC: UInt8 = 0
        var pmtCC: UInt8 = 0
        var vCC: UInt8 = 0
        var aCC: UInt8 = 0

        let hasVideo = vProvider != nil
        let hasAudio = aProvider != nil
        out.append(buildPAT(cc: &patCC))
        out.append(buildPMT(hasVideo: hasVideo, videoType: vStreamType, hasAudio: hasAudio, audioType: aStreamType, cc: &pmtCC))

        var vDone = !hasVideo
        var aDone = !hasAudio
        var vCount = 0
        var lastVideoPTS90k: UInt64 = 0
        var lastAudioPTS90k: UInt64 = 0

        while !vDone || !aDone {
            if let vp = vProvider, !vDone {
                if let sample = try await vp.next() {
                    let s = sample.presentationTimeStamp.seconds
                    if sample.presentationTimeStamp.isValid && s.isFinite && s >= 0 {
                        lastVideoPTS90k = UInt64(s * 90_000.0)
                    }
                    let pts90k = lastVideoPTS90k
                    let annexB = sample.withUnsafeSampleBuffer { cmBuf -> Data in
                        extractAnnexB(from: cmBuf, parameterSets: vCount == 0 ? h264Params : [])
                    }
                    if !annexB.isEmpty {
                        let pes = buildPES(streamID: 0xE0, pts90k: pts90k, payload: annexB)
                        out.append(packetizePES(pid: videoPID, pes: pes, pcr90k: vCount % 10 == 0 ? pts90k : nil, cc: &vCC))
                        vCount += 1
                    }
                } else {
                    vDone = true
                }
            }
            if let ap = aProvider, !aDone {
                if let sample = try await ap.next() {
                    let s = sample.presentationTimeStamp.seconds
                    if sample.presentationTimeStamp.isValid && s.isFinite && s >= 0 {
                        lastAudioPTS90k = UInt64(s * 90_000.0)
                    }
                    let pts90k = lastAudioPTS90k
                    let adts = sample.withUnsafeSampleBuffer { cmBuf -> Data in
                        extractADTS(from: cmBuf, srIndex: aacSampleRateIndex, channels: aacChannels)
                    }
                    if !adts.isEmpty {
                        let pes = buildPES(streamID: 0xC0, pts90k: pts90k, payload: adts)
                        out.append(packetizePES(pid: audioPID, pes: pes, pcr90k: nil, cc: &aCC))
                    }
                } else {
                    aDone = true
                }
            }
        }
        return out
    }

    // MARK: - TS Packet Builders

    private static func buildPAT(cc: inout UInt8) -> Data {
        var sec = Data([
            0x00, 0xB0, 0x0D, // table_id=0, section_length=13
            0x00, 0x01,       // transport_stream_id=1
            0xC1, 0x00, 0x00,
            0x00, 0x01,       // program_number=1
            UInt8(0xE0 | ((pmtPID >> 8) & 0x1F)), UInt8(pmtPID & 0xFF),
        ])
        appendCRC32(&sec)
        return wrapPSI(pid: patPID, section: sec, cc: &cc)
    }

    private static func buildPMT(hasVideo: Bool, videoType: UInt8, hasAudio: Bool, audioType: UInt8, cc: inout UInt8) -> Data {
        var esEntries = Data()
        if hasVideo {
            esEntries.append(contentsOf: [videoType, UInt8(0xE0 | ((videoPID >> 8) & 0x1F)), UInt8(videoPID & 0xFF), 0xF0, 0x00])
        }
        if hasAudio {
            esEntries.append(contentsOf: [audioType, UInt8(0xE0 | ((audioPID >> 8) & 0x1F)), UInt8(audioPID & 0xFF), 0xF0, 0x00])
        }
        let secLen = 9 + esEntries.count + 4
        let pcrPID = hasVideo ? videoPID : audioPID
        var sec = Data([
            0x02,
            UInt8(0xB0 | ((secLen >> 8) & 0x0F)), UInt8(secLen & 0xFF),
            0x00, 0x01,
            0xC1, 0x00, 0x00,
            UInt8(0xE0 | ((pcrPID >> 8) & 0x1F)), UInt8(pcrPID & 0xFF),
            0xF0, 0x00,
        ])
        sec.append(esEntries)
        appendCRC32(&sec)
        return wrapPSI(pid: pmtPID, section: sec, cc: &cc)
    }

    private static func wrapPSI(pid: UInt16, section: Data, cc: inout UInt8) -> Data {
        var pkt = Data([
            syncByte,
            UInt8(0x40 | ((pid >> 8) & 0x1F)), UInt8(pid & 0xFF),
            UInt8(0x10 | (cc & 0x0F)),
            0x00, // pointer_field
        ])
        cc = (cc + 1) & 0x0F
        pkt.append(section)
        if pkt.count < packetSize {
            pkt.append(contentsOf: repeatElement(0xFF, count: packetSize - pkt.count))
        }
        return pkt
    }

    private static func buildPES(streamID: UInt8, pts90k: UInt64, payload: Data) -> Data {
        var pes = Data([
            0x00, 0x00, 0x01, streamID,
            0x00, 0x00, // unbounded length for video / updated below if <64KB
            0x80, 0x80, // PTS present
            0x05,       // PES header data len
        ])
        let ptsBytes: [UInt8] = [
            UInt8(0x21 | (((pts90k >> 30) & 0x07) << 1)),
            UInt8((pts90k >> 22) & 0xFF),
            UInt8(0x01 | (((pts90k >> 15) & 0x7F) << 1)),
            UInt8((pts90k >> 7) & 0xFF),
            UInt8(0x01 | ((pts90k & 0x7F) << 1)),
        ]
        pes.append(contentsOf: ptsBytes)
        pes.append(payload)
        let totalAfterLen = pes.count - 6
        if totalAfterLen <= 65_535 {
            pes[4] = UInt8((totalAfterLen >> 8) & 0xFF)
            pes[5] = UInt8(totalAfterLen & 0xFF)
        }
        return pes
    }

    private static func packetizePES(pid: UInt16, pes: Data, pcr90k: UInt64?, cc: inout UInt8) -> Data {
        var out = Data()
        var offset = 0
        var first = true
        while offset < pes.count {
            let needPCR = first && pcr90k != nil
            let maxPayload = needPCR ? 176 : 184
            let remaining = pes.count - offset
            let chunk = min(maxPayload, remaining)
            let padding = maxPayload - chunk

            var pkt = Data()
            pkt.append(syncByte)
            pkt.append(UInt8((first ? 0x40 : 0x00) | ((pid >> 8) & 0x1F)))
            pkt.append(UInt8(pid & 0xFF))

            if needPCR || padding > 0 {
                pkt.append(UInt8(0x30 | (cc & 0x0F)))
                let adaptLen = (needPCR ? 7 : 0) + padding
                if needPCR, let pcr = pcr90k {
                    pkt.append(UInt8(adaptLen))
                    pkt.append(0x10) // PCR_flag
                    pkt.append(UInt8((pcr >> 25) & 0xFF))
                    pkt.append(UInt8((pcr >> 17) & 0xFF))
                    pkt.append(UInt8((pcr >> 9) & 0xFF))
                    pkt.append(UInt8((pcr >> 1) & 0xFF))
                    pkt.append(UInt8(((pcr & 0x01) << 7) | 0x7E))
                    pkt.append(0x00)
                    if padding > 0 {
                        pkt.append(contentsOf: repeatElement(0xFF, count: padding))
                    }
                } else {
                    pkt.append(UInt8(padding - 1))
                    if padding > 1 {
                        pkt.append(0x00)
                        if padding > 2 {
                            pkt.append(contentsOf: repeatElement(0xFF, count: padding - 2))
                        }
                    }
                }
            } else {
                pkt.append(UInt8(0x10 | (cc & 0x0F)))
            }
            cc = (cc + 1) & 0x0F
            pkt.append(pes[offset..<(offset + chunk)])
            out.append(pkt)
            offset += chunk
            first = false
        }
        return out
    }

    private static func extractAnnexB(from sampleBuffer: CMSampleBuffer, parameterSets: [Data]) -> Data {
        var out = Data()
        for ps in parameterSets {
            out.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
            out.append(ps)
        }
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return out }
        var len = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr,
              let ptr else { return out }
        let raw = UnsafeRawBufferPointer(start: ptr, count: len)
        var offset = 0
        while offset + 4 <= len {
            let nalLen = Int(raw[offset]) << 24 | Int(raw[offset + 1]) << 16 | Int(raw[offset + 2]) << 8 | Int(raw[offset + 3])
            offset += 4
            guard nalLen > 0, offset + nalLen <= len else { break }
            out.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
            out.append(contentsOf: raw[offset..<(offset + nalLen)])
            offset += nalLen
        }
        return out
    }

    private static func extractADTS(from sampleBuffer: CMSampleBuffer, srIndex: Int, channels: Int) -> Data {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return Data() }
        var len = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr,
              let ptr, len > 0 else { return Data() }
        let frameLen = len + 7
        var out = Data([
            0xFF, 0xF1,
            UInt8((1 << 6) | ((srIndex & 0x0F) << 2) | ((channels >> 2) & 0x01)),
            UInt8(((channels & 0x03) << 6) | ((frameLen >> 11) & 0x03)),
            UInt8((frameLen >> 3) & 0xFF),
            UInt8(((frameLen & 0x07) << 5) | 0x1F),
            0xFC,
        ])
        out.append(UnsafeRawBufferPointer(start: ptr, count: len).bindMemory(to: UInt8.self))
        return out
    }

    private static func adtsSampleRateIndex(_ rate: Int) -> Int {
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        return rates.firstIndex(of: rate) ?? 3
    }

    private static func appendCRC32(_ data: inout Data) {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data {
            crc ^= UInt32(b) << 24
            for _ in 0..<8 {
                crc = (crc & 0x8000_0000) != 0 ? ((crc << 1) ^ 0x04C1_1DB7) : (crc << 1)
            }
        }
        var be = crc.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func mapStreamType(_ type: UInt8) -> (String, String) {
        switch type {
        case 0x1B: ("h264", "video")
        case 0x24: ("hevc", "video")
        case 0x02: ("mpeg2video", "video")
        case 0x0F: ("aac", "audio")
        case 0x03, 0x04: ("mp3", "audio")
        case 0x81: ("ac3", "audio")
        default: ("unknown", "data")
        }
    }
}
