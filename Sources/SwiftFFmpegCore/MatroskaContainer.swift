import AVFoundation
import CoreMedia
import Foundation

public enum MatroskaContainer {
    public struct TrackInfo: Sendable {
        public let trackNumber: UInt64
        public let trackType: UInt8 // 1 = video, 2 = audio, 17 = subtitle
        public let codecID: String
        public let codecPrivate: Data
        public let width: Int?
        public let height: Int?
        public let sampleRate: Double?
        public let channels: Int?
    }

    public struct Packet: Sendable {
        public let trackNumber: UInt64
        public let ptsMillis: Int64
        public let isKeyframe: Bool
        public let payload: Data
    }

    public struct ParsedFile: Sendable {
        public let docType: String
        public let timescaleNs: UInt64
        public let durationSeconds: Double?
        public let tracks: [TrackInfo]
        public let packets: [Packet]
    }

    // MARK: - EBML Parsing

    public static func parse(url: URL, includePackets: Bool = true) throws -> ParsedFile {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try data.withUnsafeBytes { raw -> ParsedFile in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                throw FFmpegError.mediaFailure("Empty Matroska file.")
            }
            let total = raw.count
            var docType = "matroska"
            var timescaleNs: UInt64 = 1_000_000
            var rawDuration: Double?
            var tracks: [TrackInfo] = []
            var packets: [Packet] = []

            var pos = 0
            while pos < total {
                guard let (elemID, elemSize, headerLen) = readElementHeader(base: base, offset: pos, limit: total) else {
                    break
                }
                let bodyStart = pos + headerLen
                let bodyEnd = min(total, bodyStart + Int(elemSize))

                if elemID == 0x1A45DFA3 { // EBML Header
                    docType = parseEBMLHeader(base: base, start: bodyStart, end: bodyEnd) ?? docType
                } else if elemID == 0x18538067 { // Segment
                    parseSegment(
                        base: base,
                        start: bodyStart,
                        end: bodyEnd,
                        includePackets: includePackets,
                        timescaleNs: &timescaleNs,
                        rawDuration: &rawDuration,
                        tracks: &tracks,
                        packets: &packets
                    )
                    break
                }
                pos = bodyEnd
            }

            let durSeconds = rawDuration.map { ($0 * Double(timescaleNs)) / 1_000_000_000.0 }
            return ParsedFile(
                docType: docType,
                timescaleNs: timescaleNs,
                durationSeconds: durSeconds,
                tracks: tracks,
                packets: packets
            )
        }
    }

    public static func probe(url: URL, displayPath: String) throws -> MediaProbe {
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let parsed = try parse(url: url, includePackets: false)
        let durStr = parsed.durationSeconds.map { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), $0) }

        let streams = parsed.tracks.enumerated().map { idx, t in
            let typeStr: String = switch t.trackType {
            case 1: "video"
            case 2: "audio"
            case 17: "subtitle"
            default: "data"
            }
            let codecName = mapMatroskaCodecName(t.codecID)
            return MediaProbe.Stream(
                index: idx,
                id: "0x" + String(t.trackNumber, radix: 16),
                codec_name: codecName,
                codec_long_name: t.codecID,
                codec_type: typeStr,
                codec_tag_string: t.codecID,
                media_subtype: t.codecID,
                width: t.width.map(Int32.init),
                height: t.height.map(Int32.init),
                pix_fmt: typeStr == "video" ? "yuv420p" : nil,
                r_frame_rate: nil,
                avg_frame_rate: nil,
                start_time: "0.000000",
                duration: durStr,
                bit_rate: nil,
                sample_fmt: typeStr == "audio" ? "fltp" : nil,
                sample_rate: t.sampleRate.map { String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), $0) },
                channels: t.channels.map(UInt32.init),
                bits_per_sample: nil,
                tags: nil
            )
        }

        let bitRateStr: String? = if let size = fileSize, let dur = parsed.durationSeconds, dur > 0 {
            String(Int((Double(size) * 8.0 / dur).rounded()))
        } else {
            nil
        }

        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath,
                nb_streams: streams.count,
                format_name: parsed.docType == "webm" ? "matroska,webm" : "matroska,webm",
                format_long_name: "Matroska / WebM",
                start_time: "0.000000",
                duration: durStr,
                size: fileSize.map(String.init),
                bit_rate: bitRateStr,
                tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - Remux Container -> Matroska (.mkv)

    public static func muxFromAsset(job: TranscodeJob) async throws {
        let destination = URL(filePath: job.outputPath)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            switch job.overwriteExisting {
            case false: return
            case nil: throw FFmpegError.outputAlreadyExists(job.outputPath)
            case true: break
            }
        }

        let inURL = RemuxPipeline.makeAssetURL(from: job.inputPath)
        let asset = AVURLAsset(url: inURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (tracks, duration) = try await asset.load(.tracks, .duration)
        let selected = try RemuxPipeline.selectTracks(
            from: tracks,
            maps: job.maps,
            disableVideo: job.disableVideo,
            disableAudio: job.disableAudio,
            disableSubtitles: job.disableSubtitles
        )
        guard !selected.isEmpty else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0")
        }

        let reader = try AVAssetReader(asset: asset)
        var trackSpecs: [(track: AVAssetTrack, info: TrackInfo, provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>)] = []

        for (idx, track) in selected.enumerated() {
            let descriptions = try await track.load(.formatDescriptions)
            let desc = descriptions.first
            let subType = desc.map(CMFormatDescriptionGetMediaSubType)
            let trackNum = UInt64(idx + 1)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let provider = reader.outputProvider(for: output)

            if track.mediaType == .video {
                let dims = desc.map(CMVideoFormatDescriptionGetDimensions)
                let (codecID, codecPrivate) = extractVideoCodecPrivate(desc: desc, subType: subType)
                trackSpecs.append((track, TrackInfo(
                    trackNumber: trackNum, trackType: 1, codecID: codecID, codecPrivate: codecPrivate,
                    width: dims.map { Int($0.width) }, height: dims.map { Int($0.height) },
                    sampleRate: nil, channels: nil
                ), provider))
            } else if track.mediaType == .audio {
                let asbd = desc.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                let (codecID, codecPrivate) = extractAudioCodecPrivate(desc: desc, subType: subType, asbd: asbd)
                trackSpecs.append((track, TrackInfo(
                    trackNumber: trackNum, trackType: 2, codecID: codecID, codecPrivate: codecPrivate,
                    width: nil, height: nil,
                    sampleRate: asbd?.mSampleRate ?? 48_000, channels: asbd.map { Int($0.mChannelsPerFrame) } ?? 2
                ), provider))
            }
        }

        try reader.start()
        var trackQueues: [[Packet]] = Array(repeating: [], count: trackSpecs.count)
        var minPTS: Int64 = 0
        for (idx, spec) in trackSpecs.enumerated() {
            var lastPTSMs: Int64 = 0
            while let sample = try await spec.provider.next() {
                let rawPTS = sample.presentationTimeStamp.seconds
                let ptsMs: Int64
                if sample.presentationTimeStamp.isValid && rawPTS.isFinite {
                    let computed = Int64((rawPTS * 1000.0).rounded())
                    lastPTSMs = computed
                    ptsMs = computed
                } else {
                    ptsMs = lastPTSMs
                }
                minPTS = min(minPTS, ptsMs)
                let isSync = sample.withUnsafeSampleBuffer { cmBuf -> Bool in
                    guard let arr = CMSampleBufferGetSampleAttachmentsArray(cmBuf, createIfNecessary: false) as? [[CFString: Any]],
                          let first = arr.first else { return true }
                    return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
                }
                let payload = sample.withUnsafeSampleBuffer { cmBuf -> Data in
                    guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return Data() }
                    var len = 0
                    var ptr: UnsafeMutablePointer<CChar>?
                    guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr,
                          let ptr, len > 0 else { return Data() }
                    return Data(bytes: ptr, count: len)
                }
                if !payload.isEmpty {
                    trackQueues[idx].append(Packet(trackNumber: spec.info.trackNumber, ptsMillis: ptsMs, isKeyframe: isSync, payload: payload))
                }
            }
        }
        // Shift negative priming timestamps upward and merge queues preserving each track's decode order
        if minPTS < 0 {
            for qIdx in trackQueues.indices {
                trackQueues[qIdx] = trackQueues[qIdx].map {
                    Packet(trackNumber: $0.trackNumber, ptsMillis: $0.ptsMillis - minPTS, isKeyframe: $0.isKeyframe, payload: $0.payload)
                }
            }
        }
        var heads = Array(repeating: 0, count: trackQueues.count)
        var packets: [Packet] = []
        packets.reserveCapacity(trackQueues.reduce(0) { $0 + $1.count })
        while true {
            var bestQueue: Int?
            var bestPTS = Int64.max
            for qIdx in trackQueues.indices {
                let h = heads[qIdx]
                if h < trackQueues[qIdx].count && trackQueues[qIdx][h].ptsMillis < bestPTS {
                    bestPTS = trackQueues[qIdx][h].ptsMillis
                    bestQueue = qIdx
                }
            }
            guard let chosen = bestQueue else { break }
            packets.append(trackQueues[chosen][heads[chosen]])
            heads[chosen] += 1
        }

        let durSec = duration.isValid && duration.seconds.isFinite ? duration.seconds : (Double(packets.last?.ptsMillis ?? 0) / 1000.0)
        let durMs = max(0.0, durSec * 1000.0)
        let mkvData = encodeMatroska(
            docType: "matroska",
            durationMillis: durMs,
            tracks: trackSpecs.map(\.info),
            packets: packets
        )
        try mkvData.write(to: destination, options: .atomic)
    }

    // MARK: - Demux Matroska (.mkv) -> MP4/MOV

    public static func remuxToAVFoundation(job: TranscodeJob) async throws {
        let destination = URL(filePath: job.outputPath)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            switch job.overwriteExisting {
            case false: return
            case nil: throw FFmpegError.outputAlreadyExists(job.outputPath)
            case true: break
            }
        }

        let inURL = URL(filePath: job.inputPath)
        let parsed = try parse(url: inURL, includePackets: true)
        let outExt = (job.outputFormat ?? destination.pathExtension).lowercased()

        // Subtitle extraction directly from MKV
        if SubtitlePipeline.subtitleExtensions.contains(outExt) {
            let subTrack = parsed.tracks.first(where: { $0.trackType == 17 })
            guard let subTrack else { throw FFmpegError.noMatchingStream("0:s:0") }
            let cues = parsed.packets.filter { $0.trackNumber == subTrack.trackNumber }.map { pkt in
                let text = String(decoding: pkt.payload, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let t = Double(pkt.ptsMillis) / 1000.0
                return SubtitleCue(startSeconds: t, endSeconds: t + 2.0, text: text)
            }
            let rendered = SubtitleDocument.render(cues, format: outExt)
            try Data(rendered.utf8).write(to: destination, options: .atomic)
            return
        }

        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        try await RemuxPipeline.stageAndPublish(to: destination, overwrite: job.overwriteExisting ?? false) { staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            var trackReceivers: [UInt64: (receiver: AVAssetWriterInput.SampleBufferReceiver, desc: CMFormatDescription, isAudio: Bool)] = [:]

            for track in parsed.tracks {
                if track.trackType == 1 && !job.disableVideo,
                   let desc = makeVideoFormatDescription(track: track) {
                    let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
                    trackReceivers[track.trackNumber] = (writer.inputReceiver(for: input), desc, false)
                } else if track.trackType == 2 && !job.disableAudio,
                          let desc = makeAudioFormatDescription(track: track) {
                    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: desc)
                    trackReceivers[track.trackNumber] = (writer.inputReceiver(for: input), desc, true)
                }
            }

            guard !trackReceivers.isEmpty else {
                throw FFmpegError.mediaFailure("No compatible streams in Matroska file for \(fileType.rawValue).")
            }

            // Precompute per-track next PTS so each packet gets a valid non-zero duration
            var nextPTSByIndex = [Int64](repeating: 0, count: parsed.packets.count)
            var lastSeenPTS: [UInt64: Int64] = [:]
            for idx in stride(from: parsed.packets.count - 1, through: 0, by: -1) {
                let pkt = parsed.packets[idx]
                let defaultStep: Int64 = (trackReceivers[pkt.trackNumber]?.isAudio == true) ? 21 : 40
                if let next = lastSeenPTS[pkt.trackNumber], next > pkt.ptsMillis {
                    nextPTSByIndex[idx] = next - pkt.ptsMillis
                } else {
                    nextPTSByIndex[idx] = defaultStep
                }
                lastSeenPTS[pkt.trackNumber] = pkt.ptsMillis
            }

            try writer.start()
            writer.startSession(atSourceTime: .zero)

            var lastAppendedPTS: [UInt64: Int64] = [:]
            for (idx, pkt) in parsed.packets.enumerated() {
                guard let target = trackReceivers[pkt.trackNumber] else { continue }
                let safePTS = if let prev = lastAppendedPTS[pkt.trackNumber], pkt.ptsMillis <= prev {
                    prev + max(1, nextPTSByIndex[idx])
                } else {
                    max(0, pkt.ptsMillis)
                }
                lastAppendedPTS[pkt.trackNumber] = safePTS
                if let sample = makeReadySampleBuffer(
                    payload: pkt.payload,
                    ptsMillis: safePTS,
                    durationMillis: nextPTSByIndex[idx],
                    isAudio: target.isAudio,
                    formatDescription: target.desc
                ) {
                    try await target.receiver.append(sample)
                }
            }
            for target in trackReceivers.values {
                target.receiver.finish()
            }
            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed remuxing Matroska.")
            }
        }
    }

    // MARK: - EBML Reader Helpers

    private static func readVINT(base: UnsafePointer<UInt8>, offset: Int, limit: Int, maskMarker: Bool) -> (value: UInt64, length: Int)? {
        guard offset < limit else { return nil }
        let first = base[offset]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard offset + length <= limit, length <= 8 else { return nil }

        var val = UInt64(first)
        if maskMarker {
            val &= (UInt64(1) << (8 - length)) - 1
        }
        for i in 1..<length {
            val = (val << 8) | UInt64(base[offset + i])
        }
        return (val, length)
    }

    private static func readElementHeader(base: UnsafePointer<UInt8>, offset: Int, limit: Int) -> (id: UInt64, size: UInt64, headerLength: Int)? {
        guard let (id, idLen) = readVINT(base: base, offset: offset, limit: limit, maskMarker: false),
              let (size, sizeLen) = readVINT(base: base, offset: offset + idLen, limit: limit, maskMarker: true) else {
            return nil
        }
        let allOnes = (UInt64(1) << (7 * sizeLen)) - 1
        let resolvedSize = (size == allOnes) ? UInt64(max(0, limit - (offset + idLen + sizeLen))) : size
        return (id, resolvedSize, idLen + sizeLen)
    }

    private static func readUInt(base: UnsafePointer<UInt8>, start: Int, end: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in start..<min(end, start + 8) {
            v = (v << 8) | UInt64(base[i])
        }
        return v
    }

    private static func readFloat(base: UnsafePointer<UInt8>, start: Int, end: Int) -> Double {
        let len = end - start
        if len == 4 {
            let bits = UInt32(readUInt(base: base, start: start, end: end))
            return Double(Float(bitPattern: bits))
        }
        if len == 8 {
            let bits = readUInt(base: base, start: start, end: end)
            return Double(bitPattern: bits)
        }
        return 0
    }

    private static func parseEBMLHeader(base: UnsafePointer<UInt8>, start: Int, end: Int) -> String? {
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else { break }
            let bStart = pos + hLen
            let bEnd = min(end, bStart + Int(size))
            if id == 0x4282 {
                return String(decoding: UnsafeRawBufferPointer(start: base.advanced(by: bStart), count: bEnd - bStart), as: UTF8.self)
            }
            pos = bEnd
        }
        return nil
    }

    private static func parseSegment(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        includePackets: Bool,
        timescaleNs: inout UInt64,
        rawDuration: inout Double?,
        tracks: inout [TrackInfo],
        packets: inout [Packet]
    ) {
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else { break }
            let bStart = pos + hLen
            let bEnd = min(end, bStart + Int(size))

            switch id {
            case 0x1549A966: // Info
                parseInfo(base: base, start: bStart, end: bEnd, timescaleNs: &timescaleNs, rawDuration: &rawDuration)
            case 0x1654AE6B: // Tracks
                parseTracks(base: base, start: bStart, end: bEnd, into: &tracks)
            case 0x1F43B675: // Cluster
                if includePackets {
                    parseCluster(base: base, start: bStart, end: bEnd, timescaleNs: timescaleNs, into: &packets)
                } else if rawDuration != nil && !tracks.isEmpty {
                    return
                }
            default:
                break
            }
            pos = bEnd
        }
    }

    private static func parseInfo(base: UnsafePointer<UInt8>, start: Int, end: Int, timescaleNs: inout UInt64, rawDuration: inout Double?) {
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else { break }
            let bStart = pos + hLen
            let bEnd = min(end, bStart + Int(size))
            if id == 0x2AD7B1 {
                timescaleNs = readUInt(base: base, start: bStart, end: bEnd)
            } else if id == 0x4489 {
                rawDuration = readFloat(base: base, start: bStart, end: bEnd)
            }
            pos = bEnd
        }
    }

    private static func parseTracks(base: UnsafePointer<UInt8>, start: Int, end: Int, into tracks: inout [TrackInfo]) {
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else { break }
            let bStart = pos + hLen
            let bEnd = min(end, bStart + Int(size))
            if id == 0xAE { // TrackEntry
                if let entry = parseTrackEntry(base: base, start: bStart, end: bEnd) {
                    tracks.append(entry)
                }
            }
            pos = bEnd
        }
    }

    private static func parseTrackEntry(base: UnsafePointer<UInt8>, start: Int, end: Int) -> TrackInfo? {
        var trackNum: UInt64 = 1
        var trackType: UInt8 = 1
        var codecID = ""
        var codecPrivate = Data()
        var width: Int?
        var height: Int?
        var sampleRate: Double?
        var channels: Int?

        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else { break }
            let bStart = pos + hLen
            let bEnd = min(end, bStart + Int(size))

            switch id {
            case 0xD7: trackNum = readUInt(base: base, start: bStart, end: bEnd)
            case 0x83: trackType = UInt8(readUInt(base: base, start: bStart, end: bEnd) & 0xff)
            case 0x86:
                codecID = String(decoding: UnsafeRawBufferPointer(start: base.advanced(by: bStart), count: bEnd - bStart), as: UTF8.self)
            case 0x63A2:
                codecPrivate = Data(bytes: base.advanced(by: bStart), count: bEnd - bStart)
            case 0xE0: // Video
                var vPos = bStart
                while vPos < bEnd {
                    guard let (vid, vSize, vh) = readElementHeader(base: base, offset: vPos, limit: bEnd) else { break }
                    let vs = vPos + vh, ve = min(bEnd, vs + Int(vSize))
                    if vid == 0xB0 { width = Int(readUInt(base: base, start: vs, end: ve)) }
                    else if vid == 0xBA { height = Int(readUInt(base: base, start: vs, end: ve)) }
                    vPos = ve
                }
            case 0xE1: // Audio
                var aPos = bStart
                while aPos < bEnd {
                    guard let (aid, aSize, ah) = readElementHeader(base: base, offset: aPos, limit: bEnd) else { break }
                    let as_ = aPos + ah, ae = min(bEnd, as_ + Int(aSize))
                    if aid == 0xB5 { sampleRate = readFloat(base: base, start: as_, end: ae) }
                    else if aid == 0x9F { channels = Int(readUInt(base: base, start: as_, end: ae)) }
                    aPos = ae
                }
            default:
                break
            }
            pos = bEnd
        }
        return codecID.isEmpty ? nil : TrackInfo(
            trackNumber: trackNum, trackType: trackType, codecID: codecID, codecPrivate: codecPrivate,
            width: width, height: height, sampleRate: sampleRate, channels: channels
        )
    }

    private static func parseCluster(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        timescaleNs: UInt64,
        into packets: inout [Packet]
    ) {
        var clusterTime: UInt64 = 0
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else { break }
            let bStart = pos + hLen
            let bEnd = min(end, bStart + Int(size))

            if id == 0xE7 { // Timestamp
                clusterTime = readUInt(base: base, start: bStart, end: bEnd)
            } else if id == 0xA3 { // SimpleBlock
                if let pkt = parseSimpleBlock(base: base, start: bStart, end: bEnd, clusterTime: clusterTime, timescaleNs: timescaleNs) {
                    packets.append(pkt)
                }
            } else if id == 0xA0 { // BlockGroup
                var gPos = bStart
                while gPos < bEnd {
                    guard let (gid, gSize, gh) = readElementHeader(base: base, offset: gPos, limit: bEnd) else { break }
                    let gs = gPos + gh, ge = min(bEnd, gs + Int(gSize))
                    if gid == 0xA1, let pkt = parseSimpleBlock(base: base, start: gs, end: ge, clusterTime: clusterTime, timescaleNs: timescaleNs) {
                        packets.append(pkt)
                    }
                    gPos = ge
                }
            }
            pos = bEnd
        }
    }

    private static func parseSimpleBlock(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        clusterTime: UInt64,
        timescaleNs: UInt64
    ) -> Packet? {
        guard let (trackNum, tnLen) = readVINT(base: base, offset: start, limit: end, maskMarker: true) else { return nil }
        let hdr = start + tnLen
        guard hdr + 3 <= end else { return nil }
        let relTime = Int16(bitPattern: (UInt16(base[hdr]) << 8) | UInt16(base[hdr + 1]))
        let flags = base[hdr + 2]
        let isKeyframe = (flags & 0x80) != 0
        let payloadStart = hdr + 3
        let rawTicks = Int64(clusterTime) + Int64(relTime)
        let ptsMs = (rawTicks * Int64(timescaleNs)) / 1_000_000
        return Packet(
            trackNumber: trackNum,
            ptsMillis: max(0, ptsMs),
            isKeyframe: isKeyframe,
            payload: Data(bytes: base.advanced(by: payloadStart), count: end - payloadStart)
        )
    }

    // MARK: - EBML Writer Helpers

    public static func encodeMatroska(
        docType: String,
        durationMillis: Double,
        tracks: [TrackInfo],
        packets: [Packet]
    ) -> Data {
        var out = Data()
        // EBML Header
        var ebmlBody = Data()
        ebmlBody.append(ebmlElement(id: 0x4286, uint: 1))
        ebmlBody.append(ebmlElement(id: 0x42F7, uint: 1))
        ebmlBody.append(ebmlElement(id: 0x42F2, uint: 4))
        ebmlBody.append(ebmlElement(id: 0x42F3, uint: 8))
        ebmlBody.append(ebmlElement(id: 0x4282, data: Data(docType.utf8)))
        ebmlBody.append(ebmlElement(id: 0x4287, uint: 4))
        ebmlBody.append(ebmlElement(id: 0x4285, uint: 2))
        out.append(ebmlElement(id: 0x1A45DFA3, data: ebmlBody))

        // Segment body
        var segBody = Data()
        var infoBody = Data()
        infoBody.append(ebmlElement(id: 0x2AD7B1, uint: 1_000_000)) // 1 ms ticks
        infoBody.append(ebmlElement(id: 0x4489, float64: durationMillis))
        infoBody.append(ebmlElement(id: 0x4D80, data: Data("SwiftFFmpeg".utf8)))
        segBody.append(ebmlElement(id: 0x1549A966, data: infoBody))

        var tracksBody = Data()
        for t in tracks {
            var entry = Data()
            entry.append(ebmlElement(id: 0xD7, uint: t.trackNumber))
            entry.append(ebmlElement(id: 0x73C5, uint: t.trackNumber))
            entry.append(ebmlElement(id: 0x83, uint: UInt64(t.trackType)))
            entry.append(ebmlElement(id: 0x86, data: Data(t.codecID.utf8)))
            if !t.codecPrivate.isEmpty {
                entry.append(ebmlElement(id: 0x63A2, data: t.codecPrivate))
            }
            if t.trackType == 1, let w = t.width, let h = t.height {
                var video = Data()
                video.append(ebmlElement(id: 0xB0, uint: UInt64(w)))
                video.append(ebmlElement(id: 0xBA, uint: UInt64(h)))
                entry.append(ebmlElement(id: 0xE0, data: video))
            } else if t.trackType == 2 {
                var audio = Data()
                audio.append(ebmlElement(id: 0xB5, float64: t.sampleRate ?? 48_000))
                audio.append(ebmlElement(id: 0x9F, uint: UInt64(t.channels ?? 2)))
                entry.append(ebmlElement(id: 0xE1, data: audio))
            }
            tracksBody.append(ebmlElement(id: 0xAE, data: entry))
        }
        segBody.append(ebmlElement(id: 0x1654AE6B, data: tracksBody))

        // Group packets into ~2s clusters
        var clusterStart: Int64 = packets.first?.ptsMillis ?? 0
        var clusterBody = Data()
        clusterBody.append(ebmlElement(id: 0xE7, uint: UInt64(max(0, clusterStart))))

        for pkt in packets {
            let delta = pkt.ptsMillis - clusterStart
            if delta > 2000 || delta < -32768 {
                segBody.append(ebmlElement(id: 0x1F43B675, data: clusterBody))
                clusterStart = pkt.ptsMillis
                clusterBody = Data()
                clusterBody.append(ebmlElement(id: 0xE7, uint: UInt64(max(0, clusterStart))))
            }
            let rel = Int16(clamping: pkt.ptsMillis - clusterStart)
            var block = encodeVINTSize(pkt.trackNumber)
            let relBE = UInt16(bitPattern: rel).bigEndian
            withUnsafeBytes(of: relBE) { block.append(contentsOf: $0) }
            block.append(pkt.isKeyframe ? 0x80 : 0x00)
            block.append(pkt.payload)
            clusterBody.append(ebmlElement(id: 0xA3, data: block))
        }
        if !packets.isEmpty {
            segBody.append(ebmlElement(id: 0x1F43B675, data: clusterBody))
        }

        out.append(ebmlElement(id: 0x18538067, data: segBody))
        return out
    }

    private static func ebmlElement(id: UInt32, data: Data) -> Data {
        var out = encodeID(id)
        out.append(encodeVINTSize(UInt64(data.count)))
        out.append(data)
        return out
    }

    private static func ebmlElement(id: UInt32, uint: UInt64) -> Data {
        var bytes: [UInt8] = []
        var v = uint
        repeat {
            bytes.append(UInt8(v & 0xff))
            v >>= 8
        } while v > 0
        return ebmlElement(id: id, data: Data(bytes.reversed()))
    }

    private static func ebmlElement(id: UInt32, float64: Double) -> Data {
        var be = float64.bitPattern.bigEndian
        return ebmlElement(id: id, data: withUnsafeBytes(of: &be) { Data($0) })
    }

    private static func encodeID(_ id: UInt32) -> Data {
        var bytes: [UInt8] = []
        var v = id
        while v > 0 {
            bytes.append(UInt8(v & 0xff))
            v >>= 8
        }
        return Data(bytes.reversed())
    }

    private static func encodeVINTSize(_ value: UInt64) -> Data {
        for length in 1...8 {
            let maxVal = (UInt64(1) << (7 * length)) - 2
            if value <= maxVal {
                var out = [UInt8](repeating: 0, count: length)
                var v = value
                for i in stride(from: length - 1, through: 0, by: -1) {
                    out[i] = UInt8(v & 0xff)
                    v >>= 8
                }
                out[0] |= UInt8(1 << (8 - length))
                return Data(out)
            }
        }
        return Data([0xFF])
    }

    // MARK: - CoreMedia Format Bridges

    private static func mapMatroskaCodecName(_ codecID: String) -> String {
        switch codecID {
        case "V_MPEG4/ISO/AVC": "h264"
        case "V_MPEGH/ISO/HEVC": "hevc"
        case "V_VP9": "vp9"
        case "V_VP8": "vp8"
        case "V_AV1": "av1"
        case "A_AAC", "A_AAC/MPEG4/LC": "aac"
        case "A_OPUS": "opus"
        case "A_VORBIS": "vorbis"
        case "A_FLAC": "flac"
        case "A_ALAC": "alac"
        case "A_PCM/INT/LIT": "pcm_s16le"
        case "S_TEXT/UTF8": "srt"
        case "S_TEXT/ASS": "ass"
        default: codecID.lowercased()
        }
    }

    private static func extractVideoCodecPrivate(desc: CMFormatDescription?, subType: FourCharCode?) -> (String, Data) {
        let codecID: String = switch subType {
        case kCMVideoCodecType_HEVC: "V_MPEGH/ISO/HEVC"
        default: "V_MPEG4/ISO/AVC"
        }
        guard let desc,
              let atoms = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any] else {
            return (codecID, Data())
        }
        let priv = (atoms["avcC"] as? Data) ?? (atoms["hvcC"] as? Data) ?? Data()
        return (codecID, priv)
    }

    private static func extractAudioCodecPrivate(desc: CMFormatDescription?, subType: FourCharCode?, asbd: AudioStreamBasicDescription?) -> (String, Data) {
        let codecID: String = switch subType {
        case kAudioFormatAppleLossless: "A_ALAC"
        case kAudioFormatFLAC: "A_FLAC"
        case kAudioFormatOpus: "A_OPUS"
        case kAudioFormatLinearPCM: "A_PCM/INT/LIT"
        default: "A_AAC"
        }
        var magicCookie = Data()
        if let desc {
            var cookieSize = 0
            if let ptr = CMAudioFormatDescriptionGetMagicCookie(desc, sizeOut: &cookieSize), cookieSize > 0 {
                let rawCookie = Data(bytes: ptr, count: cookieSize)
                magicCookie = codecID == "A_AAC" ? extractAACAudioSpecificConfig(from: rawCookie) : rawCookie
            }
        }
        return (codecID, magicCookie)
    }

    private static func extractAACAudioSpecificConfig(from cookie: Data) -> Data {
        guard cookie.count > 4 else { return cookie }
        let bytes = Array(cookie)
        var i = 0
        if bytes.count >= 12, bytes[4] == 0x65, bytes[5] == 0x73, bytes[6] == 0x64, bytes[7] == 0x73 {
            i = 12
        }
        func readDescLen(_ pos: inout Int) -> Int? {
            var len = 0
            for _ in 0..<4 {
                guard pos < bytes.count else { return nil }
                let b = bytes[pos]
                pos += 1
                len = (len << 7) | Int(b & 0x7F)
                if (b & 0x80) == 0 { return len }
            }
            return len
        }
        if i < bytes.count, bytes[i] == 0x03 {
            i += 1
            guard readDescLen(&i) != nil, i + 3 <= bytes.count else { return cookie }
            let flags = bytes[i + 2]
            i += 3
            if (flags & 0x80) != 0 { i += 2 }
            if (flags & 0x40) != 0, i < bytes.count { i += 1 + Int(bytes[i]) }
            if (flags & 0x20) != 0 { i += 2 }
        }
        if i < bytes.count, bytes[i] == 0x04 {
            i += 1
            guard readDescLen(&i) != nil else { return cookie }
            i += 13
        }
        if i < bytes.count, bytes[i] == 0x05 {
            i += 1
            if let ascLen = readDescLen(&i), ascLen > 0, i + ascLen <= bytes.count {
                return Data(bytes[i..<(i + ascLen)])
            }
        }
        return cookie
    }

    private static func makeVideoFormatDescription(track: TrackInfo) -> CMVideoFormatDescription? {
        guard let w = track.width, let h = track.height else { return nil }
        let atomKey = track.codecID == "V_MPEGH/ISO/HEVC" ? "hvcC" : "avcC"
        let codecType: CMVideoCodecType = track.codecID == "V_MPEGH/ISO/HEVC" ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let extensions: [CFString: Any] = track.codecPrivate.isEmpty ? [:] : [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [atomKey: track.codecPrivate] as CFDictionary,
        ]
        var desc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: codecType,
            width: Int32(w),
            height: Int32(h),
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &desc
        )
        return status == noErr ? desc : nil
    }

    private static func makeAudioFormatDescription(track: TrackInfo) -> CMAudioFormatDescription? {
        let formatID: AudioFormatID = switch track.codecID {
        case "A_ALAC": kAudioFormatAppleLossless
        case "A_FLAC": kAudioFormatFLAC
        case "A_OPUS": kAudioFormatOpus
        case "A_PCM/INT/LIT": kAudioFormatLinearPCM
        default: kAudioFormatMPEG4AAC
        }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: track.sampleRate ?? 48_000,
            mFormatID: formatID,
            mFormatFlags: formatID == kAudioFormatLinearPCM ? (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked) : 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: formatID == kAudioFormatMPEG4AAC ? 1024 : 0,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(track.channels ?? 2),
            mBitsPerChannel: formatID == kAudioFormatLinearPCM ? 16 : 0,
            mReserved: 0
        )
        let magicCookie: Data
        if formatID == kAudioFormatMPEG4AAC, !track.codecPrivate.isEmpty, track.codecPrivate[track.codecPrivate.startIndex] != 0x03 {
            magicCookie = wrapAudioSpecificConfigInESDS(track.codecPrivate)
        } else {
            magicCookie = track.codecPrivate
        }
        var desc: CMAudioFormatDescription?
        let status = magicCookie.withUnsafeBytes { raw in
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: raw.count,
                magicCookie: raw.baseAddress,
                extensions: nil,
                formatDescriptionOut: &desc
            )
        }
        return status == noErr ? desc : nil
    }

    private static func wrapAudioSpecificConfigInESDS(_ asc: Data) -> Data {
        let ascLen = min(127, asc.count)
        let dsi = Data([0x05, UInt8(ascLen)]) + asc.prefix(ascLen)
        let dcdLen = 13 + dsi.count
        var dcd = Data([
            0x04, UInt8(dcdLen),
            0x40, // MPEG-4 Audio
            0x15, // AudioStream
            0x00, 0x18, 0x00, // bufferSizeDB
            0x00, 0x01, 0xF4, 0x00, // maxBitrate 128k
            0x00, 0x01, 0xF4, 0x00, // avgBitrate 128k
        ])
        dcd.append(dsi)
        var esds = Data([0x03, UInt8(3 + dcd.count), 0x00, 0x01, 0x00])
        esds.append(dcd)
        return esds
    }

    private static func makeReadySampleBuffer(
        payload: Data,
        ptsMillis: Int64,
        durationMillis: Int64,
        isAudio: Bool,
        formatDescription: CMFormatDescription
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        var block: CMBlockBuffer?
        let count = payload.count
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: count,
            flags: 0,
            blockBufferOut: &block
        ) == noErr, let block else { return nil }

        let replaced = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
        }
        guard replaced == noErr else { return nil }

        let pts = CMTime(value: ptsMillis, timescale: 1000)
        var sampleBuffer: CMSampleBuffer?
        if isAudio {
            var pktDesc = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: 0,
                mDataByteSize: UInt32(count)
            )
            guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDescription,
                sampleCount: 1,
                presentationTimeStamp: pts,
                packetDescriptions: &pktDesc,
                sampleBufferOut: &sampleBuffer
            ) == noErr, let sampleBuffer else { return nil }
            return CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: max(1, durationMillis), timescale: 1000),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleSize = count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }
        return CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
    }
}
