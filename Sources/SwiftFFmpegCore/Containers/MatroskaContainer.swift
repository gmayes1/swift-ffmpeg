import AVFoundation
import CoreMedia
import Darwin
import Foundation
import System

public enum MatroskaContainer {
    public struct TrackInfo: Sendable {
        public let trackNumber: UInt64
        public let trackType: UInt8  // 1 = video, 2 = audio, 17 = subtitle
        public let codecID: String
        public let codecPrivate: Data
        public let width: Int?
        public let height: Int?
        public let sampleRate: Double?
        public let channels: Int?

        public init(
            trackNumber: UInt64,
            trackType: UInt8,
            codecID: String,
            codecPrivate: Data,
            width: Int?,
            height: Int?,
            sampleRate: Double?,
            channels: Int?
        ) {
            self.trackNumber = trackNumber
            self.trackType = trackType
            self.codecID = codecID
            self.codecPrivate = codecPrivate
            self.width = width
            self.height = height
            self.sampleRate = sampleRate
            self.channels = channels
        }
    }

    public struct Packet: Sendable {
        public let trackNumber: UInt64
        public let ptsMillis: Int64
        public let durationMillis: Int64?
        public let isKeyframe: Bool
        public let payload: Data

        public init(
            trackNumber: UInt64,
            ptsMillis: Int64,
            durationMillis: Int64? = nil,
            isKeyframe: Bool,
            payload: Data
        ) {
            self.trackNumber = trackNumber
            self.ptsMillis = ptsMillis
            self.durationMillis = durationMillis
            self.isKeyframe = isKeyframe
            self.payload = payload
        }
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
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count > 0 else {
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
                guard
                    let (elemID, elemSize, headerLen) = readElementHeader(
                        base: base, offset: pos, limit: total)
                else {
                    break
                }
                let bodyStart = pos + headerLen
                let bodyEnd = boundedEnd(start: bodyStart, size: elemSize, limit: total)

                if elemID == 0x1A45_DFA3 {  // EBML Header
                    docType = parseEBMLHeader(base: base, start: bodyStart, end: bodyEnd) ?? docType
                } else if elemID == 0x1853_8067 {  // Segment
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
                pos = max(bodyEnd, bodyStart)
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
        let durStr = parsed.durationSeconds.map {
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), $0)
        }

        let streams = parsed.tracks.enumerated().map { idx, t in
            let typeStr: String =
                switch t.trackType {
                case 1: "video"
                case 2: "audio"
                case 17: "subtitle"
                default: "data"
                }
            let codecName = mapMatroskaCodecName(t.codecID)
            let sampleFmt: String? =
                if typeStr == "audio" {
                    t.codecID == "A_PCM/INT/LIT" ? "s16" : "fltp"
                } else {
                    nil
                }
            let pixFmt: String? =
                if typeStr == "video" {
                    "yuv420p"
                } else {
                    nil
                }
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
                pix_fmt: pixFmt,
                r_frame_rate: nil,
                avg_frame_rate: nil,
                start_time: "0.000000",
                duration: durStr,
                bit_rate: nil,
                sample_fmt: sampleFmt,
                sample_rate: t.sampleRate.map {
                    String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), $0)
                },
                channels: t.channels.map(UInt32.init),
                bits_per_sample: t.codecID == "A_PCM/INT/LIT" ? 16 : nil,
                tags: nil
            )
        }

        let bitRateStr: String? =
            if let size = fileSize, let dur = parsed.durationSeconds, dur > 0 {
                String(Int((Double(size) * 8.0 / dur).rounded()))
            } else {
                nil
            }

        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath,
                nb_streams: streams.count,
                format_name: "matroska,webm",
                format_long_name: parsed.docType == "webm" ? "WebM" : "Matroska / WebM",
                start_time: "0.000000",
                duration: durStr,
                size: fileSize.map(String.init),
                bit_rate: bitRateStr,
                tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - Streaming Container -> Matroska / WebM

    public static func muxFromAsset(job: TranscodeJob) async throws {
        let outExt = Capabilities.normalizeFormatAlias(
            job.outputFormat ?? URL(filePath: job.outputPath).pathExtension
        )
        let isWebM = outExt == "webm"
        let docType = isWebM ? "webm" : "matroska"

        let (outFD, shouldClose) = try OutputStaging.openWritableDescriptor(
            path: job.outputPath,
            overwrite: job.overwriteExisting
        )
        defer {
            if shouldClose { try? outFD.close() }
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
        if let timeRange = try await RemuxPipeline.resolveTimeRange(
            asset: asset,
            start: job.startTimeSeconds,
            duration: job.durationSeconds,
            to: job.toTimeSeconds
        ) {
            reader.timeRange = timeRange
        }

        struct TrackFeed {
            let info: TrackInfo
            let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            var pendingSample: Packet?
            var exhausted: Bool = false
            var lastPTSMs: Int64 = 0
        }

        var feeds: [TrackFeed] = []
        for (idx, track) in selected.enumerated() {
            let descriptions = try await track.load(.formatDescriptions)
            let desc = descriptions.first
            let subType = desc.map(CMFormatDescriptionGetMediaSubType)
            let trackNum = UInt64(idx + 1)

            if track.mediaType == .video {
                let dims = desc.map(CMVideoFormatDescriptionGetDimensions)
                let (codecID, codecPrivate) = extractVideoCodecPrivate(desc: desc, subType: subType)
                if isWebM && !["V_VP8", "V_VP9", "V_AV1"].contains(codecID) {
                    throw FFmpegError.unsupportedCodec(
                        "Video codec '\(codecID)' is not valid for WebM (requires VP8/VP9/AV1).")
                }
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let provider = reader.outputProvider(for: output)
                feeds.append(
                    TrackFeed(
                        info: TrackInfo(
                            trackNumber: trackNum, trackType: 1, codecID: codecID, codecPrivate: codecPrivate,
                            width: dims.map { Int($0.width) }, height: dims.map { Int($0.height) },
                            sampleRate: nil, channels: nil
                        ),
                        provider: provider
                    ))
            } else if track.mediaType == .audio {
                let asbd = desc.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                let (codecID, codecPrivate) = extractAudioCodecPrivate(
                    desc: desc, subType: subType, asbd: asbd)
                if isWebM && !["A_OPUS", "A_VORBIS"].contains(codecID) {
                    throw FFmpegError.unsupportedCodec(
                        "Audio codec '\(codecID)' is not valid for WebM (requires Opus or Vorbis; pass -c:a opus)."
                    )
                }
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let provider = reader.outputProvider(for: output)
                feeds.append(
                    TrackFeed(
                        info: TrackInfo(
                            trackNumber: trackNum, trackType: 2, codecID: codecID, codecPrivate: codecPrivate,
                            width: nil, height: nil,
                            sampleRate: asbd?.mSampleRate ?? 48_000,
                            channels: asbd.map { Int($0.mChannelsPerFrame) } ?? 2
                        ),
                        provider: provider
                    ))
            }
        }
        guard !feeds.isEmpty else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0")
        }

        try reader.start()

        // Helper to pull next non-empty packet from feed `i`
        func refillFeed(_ idx: Int) async throws {
            while feeds[idx].pendingSample == nil && !feeds[idx].exhausted {
                guard let sample = try await feeds[idx].provider.next() else {
                    feeds[idx].exhausted = true
                    break
                }
                let rawPTS = sample.presentationTimeStamp.seconds
                let ptsMs: Int64
                if sample.presentationTimeStamp.isValid && rawPTS.isFinite {
                    let computed = Int64((rawPTS * 1000.0).rounded())
                    feeds[idx].lastPTSMs = computed
                    ptsMs = computed
                } else {
                    ptsMs = feeds[idx].lastPTSMs
                }
                let isSync = sample.withUnsafeSampleBuffer { cmBuf -> Bool in
                    guard
                        let arr = CMSampleBufferGetSampleAttachmentsArray(cmBuf, createIfNecessary: false)
                            as? [[CFString: Any]],
                        let first = arr.first
                    else { return true }
                    return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
                }
                let payload = sample.withUnsafeSampleBuffer { cmBuf -> Data in
                    guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return Data() }
                    var len = 0
                    var ptr: UnsafeMutablePointer<CChar>?
                    guard
                        CMBlockBufferGetDataPointer(
                            block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr
                        ) == noErr,
                        let ptr, len > 0
                    else { return Data() }
                    return Data(bytes: ptr, count: len)
                }
                if !payload.isEmpty {
                    feeds[idx].pendingSample = Packet(
                        trackNumber: feeds[idx].info.trackNumber,
                        ptsMillis: max(0, ptsMs),
                        isKeyframe: isSync,
                        payload: payload
                    )
                }
            }
        }

        // Prime 1 lookahead packet per track sequentially
        for i in feeds.indices {
            try await refillFeed(i)
        }

        let initialDurMs =
            (duration.isValid && duration.seconds.isFinite)
            ? max(0.0, (job.durationSeconds ?? duration.seconds) * 1000.0) : 0.0
        let headerPreamble = encodeHeaderAndPrologue(
            docType: docType,
            durationMillis: initialDurMs,
            tracks: feeds.map(\.info),
            metadata: job.metadata
        )

        let isSeekable = lseek(outFD.rawValue, 0, SEEK_CUR) >= 0
        try writeAllData(encodeEBMLHeader(docType: docType), to: outFD)
        // Segment ID + 8-byte VINT size placeholder (unknown size 0x01FFFFFFFFFFFFFF on non-seekable pipes)
        let segmentID = encodeID(0x1853_8067)
        try writeAllData(segmentID, to: outFD)
        let segSizeOffset = isSeekable ? lseek(outFD.rawValue, 0, SEEK_CUR) : -1
        try writeAllData(Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), to: outFD)
        let segBodyStartOffset = isSeekable ? lseek(outFD.rawValue, 0, SEEK_CUR) : 0
        try writeAllData(headerPreamble, to: outFD)

        // Stream 2-second Clusters incrementally to disk/pipe
        var clusterStart: Int64?
        var clusterBody = Data()
        var maxPTSMs: Int64 = 0

        func flushCluster() throws {
            guard clusterStart != nil, !clusterBody.isEmpty else { return }
            try writeAllData(ebmlElement(id: 0x1F43_B675, data: clusterBody), to: outFD)
            clusterBody.removeAll(keepingCapacity: true)
        }

        while true {
            var chosenIdx: Int?
            var chosenPTS = Int64.max
            for i in feeds.indices {
                if let pkt = feeds[i].pendingSample, pkt.ptsMillis < chosenPTS {
                    chosenPTS = pkt.ptsMillis
                    chosenIdx = i
                }
            }
            guard let idx = chosenIdx, let pkt = feeds[idx].pendingSample else { break }
            feeds[idx].pendingSample = nil
            maxPTSMs = max(maxPTSMs, pkt.ptsMillis)

            if let curStart = clusterStart {
                let delta = pkt.ptsMillis - curStart
                if delta > 2000 || delta < -32768 {
                    try flushCluster()
                    clusterStart = pkt.ptsMillis
                    clusterBody.append(ebmlElement(id: 0xE7, uint: UInt64(max(0, pkt.ptsMillis))))
                }
            } else {
                clusterStart = pkt.ptsMillis
                clusterBody.append(ebmlElement(id: 0xE7, uint: UInt64(max(0, pkt.ptsMillis))))
            }

            let curStart = clusterStart ?? 0
            let rel = Int16(clamping: pkt.ptsMillis - curStart)
            var block = encodeVINTSize(pkt.trackNumber)
            let relBE = UInt16(bitPattern: rel).bigEndian
            withUnsafeBytes(of: relBE) { block.append(contentsOf: $0) }
            block.append(pkt.isKeyframe ? 0x80 : 0x00)
            block.append(pkt.payload)
            clusterBody.append(ebmlElement(id: 0xA3, data: block))

            try await refillFeed(idx)
        }

        try flushCluster()
        try AssetReaderGuard.verifyCompleted(reader, context: "Matroska mux reader")

        // Backpatch exact 8-byte VINT Segment size when seekable
        if isSeekable, segSizeOffset >= 0 {
            let endOffset = lseek(outFD.rawValue, 0, SEEK_CUR)
            if endOffset > segBodyStartOffset {
                let segBytes = UInt64(endOffset - segBodyStartOffset)
                var fixedVINT = Data(count: 8)
                var v = segBytes
                for i in stride(from: 7, through: 0, by: -1) {
                    fixedVINT[i] = UInt8(v & 0xff)
                    v >>= 8
                }
                fixedVINT[0] |= 0x01
                if lseek(outFD.rawValue, segSizeOffset, SEEK_SET) >= 0 {
                    try writeAllData(fixedVINT, to: outFD)
                    _ = lseek(outFD.rawValue, endOffset, SEEK_SET)
                }
            }
        }
    }

    // MARK: - Demux Matroska (.mkv/.webm) -> MP4/MOV/Subtitles

    public static func remuxToAVFoundation(job: TranscodeJob) async throws {
        let outExt = Capabilities.normalizeFormatAlias(
            job.outputFormat ?? URL(filePath: job.outputPath).pathExtension
        )
        let destination =
            try OutputStaging.prepareDestination(
                path: job.outputPath,
                overwrite: job.overwriteExisting,
                allowPipe: false
            ) ?? URL(filePath: job.outputPath)

        let inURL = RemuxPipeline.makeAssetURL(from: job.inputPath)
        let parsed = try parse(url: inURL, includePackets: true)

        // Subtitle extraction directly from MKV
        if SubtitlePipeline.subtitleExtensions.contains(outExt) {
            let subTrack = parsed.tracks.first(where: { $0.trackType == 17 })
            guard let subTrack else { throw FFmpegError.noMatchingStream("0:s:0") }
            let cues = parsed.packets.filter { $0.trackNumber == subTrack.trackNumber }.map { pkt in
                let text = String(decoding: pkt.payload, as: UTF8.self).trimmingCharacters(
                    in: .whitespacesAndNewlines)
                let t = Double(pkt.ptsMillis) / 1000.0
                let dur = pkt.durationMillis.map { max(0.05, Double($0) / 1000.0) } ?? 2.0
                return SubtitleCue(startSeconds: t, endSeconds: t + dur, text: text)
            }
            let rendered = SubtitleDocument.render(cues, format: outExt)
            try Data(rendered.utf8).write(to: destination, options: .atomic)
            return
        }

        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        try await OutputStaging.stageAndPublish(to: destination, overwrite: job.overwriteExisting) {
            staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)
            var trackReceivers:
                [UInt64: (
                    receiver: AVAssetWriterInput.SampleBufferReceiver, desc: CMFormatDescription,
                    isAudio: Bool
                )] = [:]

            for track in parsed.tracks {
                if track.trackType == 1 && !job.disableVideo {
                    let desc = try makeVideoFormatDescription(track: track)
                    let input = AVAssetWriterInput(
                        mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
                    trackReceivers[track.trackNumber] = (writer.inputReceiver(for: input), desc, false)
                } else if track.trackType == 2 && !job.disableAudio,
                    let desc = makeAudioFormatDescription(track: track)
                {
                    let input = AVAssetWriterInput(
                        mediaType: .audio, outputSettings: nil, sourceFormatHint: desc)
                    trackReceivers[track.trackNumber] = (writer.inputReceiver(for: input), desc, true)
                }
            }

            guard !trackReceivers.isEmpty else {
                throw FFmpegError.mediaFailure(
                    "No compatible streams in Matroska file for \(fileType.rawValue).")
            }

            // Reconstruct monotonic DTS & valid durations per track (handles H.264/HEVC B-frame decode order)
            var perTrackPackets: [UInt64: [Int]] = [:]
            for (idx, pkt) in parsed.packets.enumerated() where trackReceivers[pkt.trackNumber] != nil {
                perTrackPackets[pkt.trackNumber, default: []].append(idx)
            }

            struct PacketTiming {
                var pts: Int64
                var dts: Int64?
                var duration: Int64
            }
            var timings = [PacketTiming](
                repeating: PacketTiming(pts: 0, dts: nil, duration: 21), count: parsed.packets.count)

            for (trackNum, indices) in perTrackPackets {
                let isAudio = trackReceivers[trackNum]?.isAudio == true
                let defaultStep: Int64 = isAudio ? 21 : 40
                let rawPTS = indices.map { max(0, parsed.packets[$0].ptsMillis) }
                let ptsSorted = rawPTS.sorted()

                if isAudio {
                    var lastAudioPTS: Int64 = -1
                    for (localIdx, globalIdx) in indices.enumerated() {
                        let candidate = rawPTS[localIdx]
                        let safePTS = candidate <= lastAudioPTS ? (lastAudioPTS + 1) : candidate
                        lastAudioPTS = safePTS
                        let dur =
                            (localIdx + 1 < ptsSorted.count)
                            ? max(1, ptsSorted[localIdx + 1] - ptsSorted[localIdx])
                            : defaultStep
                        timings[globalIdx] = PacketTiming(
                            pts: safePTS, dts: nil, duration: parsed.packets[globalIdx].durationMillis ?? dur)
                    }
                } else {
                    var reorderShift: Int64 = 0
                    for localIdx in indices.indices {
                        reorderShift = max(reorderShift, ptsSorted[localIdx] - rawPTS[localIdx])
                    }
                    var lastDTS: Int64 = -1
                    for (localIdx, globalIdx) in indices.enumerated() {
                        var dts = ptsSorted[localIdx]
                        if dts <= lastDTS { dts = lastDTS + 1 }
                        lastDTS = dts
                        let pts = max(dts, rawPTS[localIdx] + reorderShift)
                        let dur =
                            (localIdx + 1 < ptsSorted.count)
                            ? max(1, ptsSorted[localIdx + 1] - ptsSorted[localIdx])
                            : defaultStep
                        timings[globalIdx] = PacketTiming(
                            pts: pts, dts: dts, duration: parsed.packets[globalIdx].durationMillis ?? dur)
                    }
                }
            }

            try writer.start()
            writer.startSession(atSourceTime: .zero)

            for (idx, pkt) in parsed.packets.enumerated() {
                guard let target = trackReceivers[pkt.trackNumber] else { continue }
                let timing = timings[idx]
                if let sample = makeReadySampleBuffer(
                    payload: pkt.payload,
                    ptsMillis: timing.pts,
                    dtsMillis: timing.dts,
                    durationMillis: timing.duration,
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

    private static func boundedEnd(start: Int, size: UInt64, limit: Int) -> Int {
        guard let intSize = Int(exactly: size), intSize >= 0 else { return limit }
        let remaining = max(0, limit - start)
        return start + min(intSize, remaining)
    }

    private static func readVINT(
        base: UnsafePointer<UInt8>, offset: Int, limit: Int, maskMarker: Bool
    ) -> (value: UInt64, length: Int)? {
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

    private static func readElementHeader(base: UnsafePointer<UInt8>, offset: Int, limit: Int) -> (
        id: UInt64, size: UInt64, headerLength: Int
    )? {
        guard let (id, idLen) = readVINT(base: base, offset: offset, limit: limit, maskMarker: false),
            let (size, sizeLen) = readVINT(
                base: base, offset: offset + idLen, limit: limit, maskMarker: true)
        else {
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
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else {
                break
            }
            let bStart = pos + hLen
            let bEnd = boundedEnd(start: bStart, size: size, limit: end)
            if id == 0x4282 {
                return String(
                    decoding: UnsafeRawBufferPointer(start: base.advanced(by: bStart), count: bEnd - bStart),
                    as: UTF8.self)
            }
            pos = max(bEnd, bStart)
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
        var lastClusterTimestamp: UInt64?
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else {
                break
            }
            let bStart = pos + hLen
            let bEnd = boundedEnd(start: bStart, size: size, limit: end)

            switch id {
            case 0x1549_A966:  // Info
                parseInfo(
                    base: base, start: bStart, end: bEnd, timescaleNs: &timescaleNs, rawDuration: &rawDuration
                )
            case 0x1654_AE6B:  // Tracks
                parseTracks(base: base, start: bStart, end: bEnd, into: &tracks)
            case 0x1F43_B675:  // Cluster
                if includePackets {
                    parseCluster(
                        base: base, start: bStart, end: bEnd, timescaleNs: timescaleNs, into: &packets)
                } else {
                    if rawDuration != nil && !tracks.isEmpty {
                        return
                    }
                    // When Duration element is absent, scan lightweight Cluster timestamps only
                    if let ts = peekClusterTimestamp(base: base, start: bStart, end: bEnd) {
                        lastClusterTimestamp = ts
                    }
                }
            default:
                break
            }
            pos = max(bEnd, bStart)
        }
        if rawDuration == nil, let lastTS = lastClusterTimestamp {
            rawDuration = Double(lastTS)
        }
    }

    private static func peekClusterTimestamp(base: UnsafePointer<UInt8>, start: Int, end: Int)
        -> UInt64?
    {
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else {
                break
            }
            let bStart = pos + hLen
            let bEnd = boundedEnd(start: bStart, size: size, limit: end)
            if id == 0xE7 {
                return readUInt(base: base, start: bStart, end: bEnd)
            }
            pos = max(bEnd, bStart)
        }
        return nil
    }

    private static func parseInfo(
        base: UnsafePointer<UInt8>, start: Int, end: Int, timescaleNs: inout UInt64,
        rawDuration: inout Double?
    ) {
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else {
                break
            }
            let bStart = pos + hLen
            let bEnd = boundedEnd(start: bStart, size: size, limit: end)
            if id == 0x2AD7B1 {
                let val = readUInt(base: base, start: bStart, end: bEnd)
                if val > 0 { timescaleNs = val }
            } else if id == 0x4489 {
                rawDuration = readFloat(base: base, start: bStart, end: bEnd)
            }
            pos = max(bEnd, bStart)
        }
    }

    private static func parseTracks(
        base: UnsafePointer<UInt8>, start: Int, end: Int, into tracks: inout [TrackInfo]
    ) {
        var pos = start
        while pos < end {
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else {
                break
            }
            let bStart = pos + hLen
            let bEnd = boundedEnd(start: bStart, size: size, limit: end)
            if id == 0xAE {  // TrackEntry
                if let entry = parseTrackEntry(base: base, start: bStart, end: bEnd) {
                    tracks.append(entry)
                }
            }
            pos = max(bEnd, bStart)
        }
    }

    private static func parseTrackEntry(base: UnsafePointer<UInt8>, start: Int, end: Int)
        -> TrackInfo?
    {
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
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else {
                break
            }
            let bStart = pos + hLen
            let bEnd = boundedEnd(start: bStart, size: size, limit: end)

            switch id {
            case 0xD7: trackNum = readUInt(base: base, start: bStart, end: bEnd)
            case 0x83: trackType = UInt8(readUInt(base: base, start: bStart, end: bEnd) & 0xff)
            case 0x86:
                codecID = String(
                    decoding: UnsafeRawBufferPointer(start: base.advanced(by: bStart), count: bEnd - bStart),
                    as: UTF8.self)
            case 0x63A2:
                codecPrivate = Data(bytes: base.advanced(by: bStart), count: bEnd - bStart)
            case 0xE0:  // Video
                var vPos = bStart
                while vPos < bEnd {
                    guard let (vid, vSize, vh) = readElementHeader(base: base, offset: vPos, limit: bEnd)
                    else { break }
                    let vs = vPos + vh
                    let ve = boundedEnd(start: vs, size: vSize, limit: bEnd)
                    if vid == 0xB0 {
                        width = Int(readUInt(base: base, start: vs, end: ve))
                    } else if vid == 0xBA {
                        height = Int(readUInt(base: base, start: vs, end: ve))
                    }
                    vPos = max(ve, vs)
                }
            case 0xE1:  // Audio
                var aPos = bStart
                while aPos < bEnd {
                    guard let (aid, aSize, ah) = readElementHeader(base: base, offset: aPos, limit: bEnd)
                    else { break }
                    let audioStart = aPos + ah
                    let ae = boundedEnd(start: audioStart, size: aSize, limit: bEnd)
                    if aid == 0xB5 {
                        sampleRate = readFloat(base: base, start: audioStart, end: ae)
                    } else if aid == 0x9F {
                        channels = Int(readUInt(base: base, start: audioStart, end: ae))
                    }
                    aPos = max(ae, audioStart)
                }
            default:
                break
            }
            pos = max(bEnd, bStart)
        }
        return codecID.isEmpty
            ? nil
            : TrackInfo(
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
            guard let (id, size, hLen) = readElementHeader(base: base, offset: pos, limit: end) else {
                break
            }
            let bStart = pos + hLen
            let bEnd = boundedEnd(start: bStart, size: size, limit: end)

            if id == 0xE7 {  // Timestamp
                clusterTime = readUInt(base: base, start: bStart, end: bEnd)
            } else if id == 0xA3 {  // SimpleBlock
                packets.append(
                    contentsOf: parseBlockFrames(
                        base: base, start: bStart, end: bEnd,
                        clusterTime: clusterTime, timescaleNs: timescaleNs,
                        blockDurationMs: nil
                    ))
            } else if id == 0xA0 {  // BlockGroup
                var groupBlockStart: Int?
                var groupBlockEnd = 0
                var groupDurationTicks: UInt64?
                var gPos = bStart
                while gPos < bEnd {
                    guard let (gid, gSize, gh) = readElementHeader(base: base, offset: gPos, limit: bEnd)
                    else { break }
                    let gs = gPos + gh
                    let ge = boundedEnd(start: gs, size: gSize, limit: bEnd)
                    if gid == 0xA1 {
                        groupBlockStart = gs
                        groupBlockEnd = ge
                    } else if gid == 0x9B {  // BlockDuration
                        groupDurationTicks = readUInt(base: base, start: gs, end: ge)
                    }
                    gPos = max(ge, gs)
                }
                if let gs = groupBlockStart {
                    let durMs = groupDurationTicks.map { Int64(($0 * timescaleNs) / 1_000_000) }
                    packets.append(
                        contentsOf: parseBlockFrames(
                            base: base, start: gs, end: groupBlockEnd,
                            clusterTime: clusterTime, timescaleNs: timescaleNs,
                            blockDurationMs: durMs
                        ))
                }
            }
            pos = max(bEnd, bStart)
        }
    }

    private static func parseBlockFrames(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        clusterTime: UInt64,
        timescaleNs: UInt64,
        blockDurationMs: Int64?
    ) -> [Packet] {
        guard let (trackNum, tnLen) = readVINT(base: base, offset: start, limit: end, maskMarker: true)
        else { return [] }
        let hdr = start + tnLen
        guard hdr + 3 <= end else { return [] }
        let relTime = Int16(bitPattern: (UInt16(base[hdr]) << 8) | UInt16(base[hdr + 1]))
        let flags = base[hdr + 2]
        let isKeyframe = (flags & 0x80) != 0
        let lacing = (flags >> 1) & 0x03
        var cursor = hdr + 3
        let rawTicks = Int64(clusterTime) + Int64(relTime)
        let basePTS = max(0, (rawTicks * Int64(timescaleNs)) / 1_000_000)

        if lacing == 0 {
            let count = end - cursor
            guard count >= 0 else { return [] }
            return [
                Packet(
                    trackNumber: trackNum,
                    ptsMillis: basePTS,
                    durationMillis: blockDurationMs,
                    isKeyframe: isKeyframe,
                    payload: Data(bytes: base.advanced(by: cursor), count: count)
                )
            ]
        }

        // Lacing: first byte is (frameCount - 1)
        guard cursor < end else { return [] }
        let frameCount = Int(base[cursor]) + 1
        cursor += 1
        guard frameCount > 0 else { return [] }

        var frameSizes: [Int] = []
        frameSizes.reserveCapacity(frameCount)

        switch lacing {
        case 1:  // Xiph lacing
            var sum = 0
            for _ in 0..<(frameCount - 1) {
                var size = 0
                while cursor < end {
                    let b = Int(base[cursor])
                    cursor += 1
                    size += b
                    if b < 255 { break }
                }
                guard cursor + sum + size <= end else { return [] }
                frameSizes.append(size)
                sum += size
            }
            guard cursor + sum <= end else { return [] }
            frameSizes.append(end - cursor - sum)

        case 2:  // Fixed-size lacing
            let remaining = end - cursor
            guard remaining % frameCount == 0 else { return [] }
            let each = remaining / frameCount
            frameSizes = Array(repeating: each, count: frameCount)

        default:  // 3: EBML lacing
            guard
                let (firstRaw, len0) = readVINT(base: base, offset: cursor, limit: end, maskMarker: true),
                let firstSize = Int(exactly: firstRaw)
            else { return [] }
            cursor += len0
            frameSizes.append(firstSize)
            var currentSize = firstSize
            var sum = firstSize
            for _ in 1..<(frameCount - 1) {
                guard
                    let (deltaUnsigned, dLen) = readVINT(
                        base: base, offset: cursor, limit: end, maskMarker: true),
                    dLen <= 8
                else { return [] }
                cursor += dLen
                let bias = (UInt64(1) << (7 * dLen - 1)) - 1
                let signedDelta = Int64(deltaUnsigned) - Int64(bias)
                currentSize = currentSize + Int(signedDelta)
                guard currentSize >= 0 else { return [] }
                frameSizes.append(currentSize)
                sum += currentSize
            }
            guard cursor + sum <= end else { return [] }
            frameSizes.append(end - cursor - sum)
        }

        var result: [Packet] = []
        result.reserveCapacity(frameSizes.count)
        let perFrameDur = blockDurationMs.map { max(1, $0 / Int64(frameSizes.count)) }
        for (i, sz) in frameSizes.enumerated() {
            guard sz >= 0, cursor + sz <= end else { break }
            let pts = basePTS + Int64(i) * (perFrameDur ?? 1)
            result.append(
                Packet(
                    trackNumber: trackNum,
                    ptsMillis: pts,
                    durationMillis: perFrameDur,
                    isKeyframe: isKeyframe && i == 0,
                    payload: Data(bytes: base.advanced(by: cursor), count: sz)
                ))
            cursor += sz
        }
        return result
    }

    // MARK: - EBML Writer Helpers

    public static func encodeMatroska(
        docType: String,
        durationMillis: Double,
        tracks: [TrackInfo],
        packets: [Packet]
    ) -> Data {
        var out = encodeEBMLHeader(docType: docType)
        var segBody = encodeHeaderAndPrologue(
            docType: docType, durationMillis: durationMillis, tracks: tracks, metadata: [:])

        var clusterStart: Int64 = packets.first?.ptsMillis ?? 0
        var clusterBody = Data()
        clusterBody.append(ebmlElement(id: 0xE7, uint: UInt64(max(0, clusterStart))))

        for pkt in packets {
            let delta = pkt.ptsMillis - clusterStart
            if delta > 2000 || delta < -32768 {
                segBody.append(ebmlElement(id: 0x1F43_B675, data: clusterBody))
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
            segBody.append(ebmlElement(id: 0x1F43_B675, data: clusterBody))
        }

        out.append(ebmlElement(id: 0x1853_8067, data: segBody))
        return out
    }

    private static func encodeEBMLHeader(docType: String) -> Data {
        var ebmlBody = Data()
        ebmlBody.append(ebmlElement(id: 0x4286, uint: 1))
        ebmlBody.append(ebmlElement(id: 0x42F7, uint: 1))
        ebmlBody.append(ebmlElement(id: 0x42F2, uint: 4))
        ebmlBody.append(ebmlElement(id: 0x42F3, uint: 8))
        ebmlBody.append(ebmlElement(id: 0x4282, data: Data(docType.utf8)))
        ebmlBody.append(ebmlElement(id: 0x4287, uint: 4))
        ebmlBody.append(ebmlElement(id: 0x4285, uint: 2))
        return ebmlElement(id: 0x1A45_DFA3, data: ebmlBody)
    }

    private static func encodeHeaderAndPrologue(
        docType: String,
        durationMillis: Double,
        tracks: [TrackInfo],
        metadata: [String: String]
    ) -> Data {
        var segBody = Data()
        var infoBody = Data()
        infoBody.append(ebmlElement(id: 0x2AD7B1, uint: 1_000_000))  // 1 ms ticks
        infoBody.append(ebmlElement(id: 0x4489, float64: durationMillis))
        infoBody.append(ebmlElement(id: 0x4D80, data: Data("SwiftFFmpeg".utf8)))
        segBody.append(ebmlElement(id: 0x1549_A966, data: infoBody))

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
        segBody.append(ebmlElement(id: 0x1654_AE6B, data: tracksBody))

        if !metadata.isEmpty {
            var tagBody = Data()
            // Targets: Movie
            tagBody.append(ebmlElement(id: 0x63C0, data: ebmlElement(id: 0x68CA, uint: 50)))
            for (k, v) in metadata.sorted(by: { $0.key < $1.key }) {
                var simpleTag = Data()
                simpleTag.append(ebmlElement(id: 0x45A3, data: Data(k.uppercased().utf8)))
                simpleTag.append(ebmlElement(id: 0x4487, data: Data(v.utf8)))
                tagBody.append(ebmlElement(id: 0x67C8, data: simpleTag))
            }
            segBody.append(ebmlElement(id: 0x1254_C367, data: ebmlElement(id: 0x7373, data: tagBody)))
        }
        return segBody
    }

    private static func writeAllData(_ data: Data, to fd: FileDescriptor) throws {
        try data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let slice = UnsafeRawBufferPointer(rebasing: raw[sent...])
                sent += try fd.write(slice, retryOnInterrupt: true)
            }
        }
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

    private static func extractVideoCodecPrivate(desc: CMFormatDescription?, subType: FourCharCode?)
        -> (String, Data)
    {
        let codecID: String =
            switch subType {
            case kCMVideoCodecType_HEVC: "V_MPEGH/ISO/HEVC"
            case kCMVideoCodecType_AV1: "V_AV1"
            case kCMVideoCodecType_VP9: "V_VP9"
            default: "V_MPEG4/ISO/AVC"
            }
        guard let desc,
            let atoms = CMFormatDescriptionGetExtension(
                desc, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                as? [String: Any]
        else {
            return (codecID, Data())
        }
        let priv =
            (atoms["avcC"] as? Data) ?? (atoms["hvcC"] as? Data) ?? (atoms["av1C"] as? Data)
            ?? (atoms["vpcC"] as? Data) ?? Data()
        return (codecID, priv)
    }

    private static func extractAudioCodecPrivate(
        desc: CMFormatDescription?, subType: FourCharCode?, asbd: AudioStreamBasicDescription?
    ) -> (String, Data) {
        let codecID: String =
            switch subType {
            case kAudioFormatAppleLossless: "A_ALAC"
            case kAudioFormatFLAC: "A_FLAC"
            case kAudioFormatOpus: "A_OPUS"
            case kAudioFormatLinearPCM: "A_PCM/INT/LIT"
            default: "A_AAC"
            }
        var magicCookie = Data()
        if let desc {
            var cookieSize = 0
            if let ptr = CMAudioFormatDescriptionGetMagicCookie(desc, sizeOut: &cookieSize),
                cookieSize > 0
            {
                let rawCookie = Data(bytes: ptr, count: cookieSize)
                magicCookie =
                    codecID == "A_AAC" ? extractAACAudioSpecificConfig(from: rawCookie) : rawCookie
            }
        }
        if codecID == "A_OPUS" && !magicCookie.starts(with: Data("OpusHead".utf8)) {
            let channels = UInt8(clamping: Int(asbd?.mChannelsPerFrame ?? 2))
            let rate = UInt32(clamping: Int(asbd?.mSampleRate ?? 48_000))
            magicCookie = buildOpusHead(channels: channels, inputSampleRate: rate)
        }
        return (codecID, magicCookie)
    }

    public static func buildOpusHead(channels: UInt8, inputSampleRate: UInt32, preSkip: UInt16 = 312)
        -> Data
    {
        var data = Data("OpusHead".utf8)
        data.append(1)  // Version 1
        data.append(channels)
        var skipLE = preSkip.littleEndian
        withUnsafeBytes(of: &skipLE) { data.append(contentsOf: $0) }
        var rateLE = inputSampleRate.littleEndian
        withUnsafeBytes(of: &rateLE) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0x00, 0x00])  // output gain = 0
        data.append(channels <= 2 ? 0x00 : 0x01)  // channel mapping family
        return data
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

    private static func makeVideoFormatDescription(track: TrackInfo) throws
        -> CMVideoFormatDescription
    {
        guard let w = track.width, let h = track.height else {
            throw FFmpegError.mediaFailure("Matroska video track lacks width/height metadata.")
        }
        let atomKey: String
        let codecType: CMVideoCodecType
        switch track.codecID {
        case "V_MPEG4/ISO/AVC":
            atomKey = "avcC"
            codecType = kCMVideoCodecType_H264
        case "V_MPEGH/ISO/HEVC":
            atomKey = "hvcC"
            codecType = kCMVideoCodecType_HEVC
        default:
            throw FFmpegError.unsupportedCodec(
                "Matroska demuxer does not decode '\(track.codecID)' via AVFoundation.")
        }
        let extensions: [CFString: Any] =
            track.codecPrivate.isEmpty
            ? [:]
            : [
                kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [atomKey: track.codecPrivate]
                    as CFDictionary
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
        guard status == noErr, let desc else {
            throw FFmpegError.mediaFailure(
                "Failed to construct CMVideoFormatDescription for '\(track.codecID)' (\(status)).")
        }
        return desc
    }

    private static func makeAudioFormatDescription(track: TrackInfo) -> CMAudioFormatDescription? {
        let formatID: AudioFormatID =
            switch track.codecID {
            case "A_ALAC": kAudioFormatAppleLossless
            case "A_FLAC": kAudioFormatFLAC
            case "A_OPUS": kAudioFormatOpus
            case "A_PCM/INT/LIT": kAudioFormatLinearPCM
            default: kAudioFormatMPEG4AAC
            }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: track.sampleRate ?? 48_000,
            mFormatID: formatID,
            mFormatFlags: formatID == kAudioFormatLinearPCM
                ? (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked) : 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: formatID == kAudioFormatMPEG4AAC
                ? 1024 : (formatID == kAudioFormatOpus ? 960 : 0),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(track.channels ?? 2),
            mBitsPerChannel: formatID == kAudioFormatLinearPCM ? 16 : 0,
            mReserved: 0
        )
        let magicCookie: Data
        if formatID == kAudioFormatMPEG4AAC, !track.codecPrivate.isEmpty,
            track.codecPrivate[track.codecPrivate.startIndex] != 0x03
        {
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
            0x40,  // MPEG-4 Audio
            0x15,  // AudioStream
            0x00, 0x18, 0x00,  // bufferSizeDB
            0x00, 0x01, 0xF4, 0x00,  // maxBitrate 128k
            0x00, 0x01, 0xF4, 0x00,  // avgBitrate 128k
        ])
        dcd.append(dsi)
        var esds = Data([0x03, UInt8(3 + dcd.count), 0x00, 0x01, 0x00])
        esds.append(dcd)
        return esds
    }

    private static func makeReadySampleBuffer(
        payload: Data,
        ptsMillis: Int64,
        dtsMillis: Int64?,
        durationMillis: Int64,
        isAudio: Bool,
        formatDescription: CMFormatDescription
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        var block: CMBlockBuffer?
        let count = payload.count
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: count,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: count,
                flags: 0,
                blockBufferOut: &block
            ) == noErr, let block
        else { return nil }

        let replaced = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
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
            guard
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                    allocator: kCFAllocatorDefault,
                    dataBuffer: block,
                    formatDescription: formatDescription,
                    sampleCount: 1,
                    presentationTimeStamp: pts,
                    packetDescriptions: &pktDesc,
                    sampleBufferOut: &sampleBuffer
                ) == noErr, let sampleBuffer
            else { return nil }
            return CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
        }

        let dts = dtsMillis.map { CMTime(value: $0, timescale: 1000) } ?? .invalid
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: max(1, durationMillis), timescale: 1000),
            presentationTimeStamp: pts,
            decodeTimeStamp: dts
        )
        var sampleSize = count
        guard
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDescription,
                sampleCount: 1,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 1,
                sampleSizeArray: &sampleSize,
                sampleBufferOut: &sampleBuffer
            ) == noErr, let sampleBuffer
        else { return nil }
        return CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
    }
}
