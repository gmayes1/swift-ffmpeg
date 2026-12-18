import AVFoundation
import CoreMedia
import Foundation
import Synchronization
import System
import UniformTypeIdentifiers

public enum MpegTSContainer {
    private static let packetSize = 188
    private static let m2tsPacketSize = 192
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
        var summaries: [StreamSummary] = []
        var videoDims: CMVideoDimensions?
        var audioSampleRate: Int?
        var audioChannels: Int?

        let parsed = try parseTransportStream(data: data, includePayloads: true, maxPESPerPID: 3)
        summaries = parsed.summaries
        for s in summaries where s.codecType == "video" {
            if let pes = parsed.pesByPID[s.pid]?.first {
                let nalus = splitAnnexBNALUs(pes.payload)
                if let desc = try? buildVideoFormatDescriptionFromAnnexB(
                    streamType: s.streamType, nalus: nalus)
                {
                    videoDims = CMVideoFormatDescriptionGetDimensions(desc)
                    break
                }
            }
        }
        for s in summaries where s.codecType == "audio" && s.codecName == "aac" {
            if let pes = parsed.pesByPID[s.pid]?.first,
                let parsedADTS = parseADTSHeader(pes.payload)
            {
                audioSampleRate = parsedADTS.sampleRate
                audioChannels = parsedADTS.channels
                break
            }
        }

        let streams = summaries.enumerated().map { idx, s in
            let isV = s.codecType == "video"
            let isA = s.codecType == "audio"
            return MediaProbe.Stream(
                index: idx,
                id: "0x" + String(s.pid, radix: 16),
                codec_name: s.codecName,
                codec_long_name: "MPEG-TS stream_type 0x" + String(s.streamType, radix: 16),
                codec_type: s.codecType,
                codec_tag_string: nil,
                media_subtype: nil,
                width: isV ? videoDims.map(\.width) : nil,
                height: isV ? videoDims.map(\.height) : nil,
                pix_fmt: isV ? "yuv420p" : nil,
                r_frame_rate: nil,
                avg_frame_rate: nil,
                start_time: "0.000000",
                duration: nil,
                bit_rate: nil,
                sample_fmt: isA ? "fltp" : nil,
                sample_rate: isA ? audioSampleRate.map(String.init) : nil,
                channels: isA ? audioChannels.map(UInt32.init) : nil,
                bits_per_sample: nil,
                tags: nil
            )
        }

        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath,
                nb_streams: streams.count,
                format_name: "mpegts",
                format_long_name: "MPEG-TS (MPEG-2 Transport Stream)",
                start_time: "0.000000",
                duration: nil,
                size: String(fileSize),
                bit_rate: nil,
                tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - Demux MPEG-TS / M2TS -> MP4 / MOV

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

        let data = try Data(
            contentsOf: RemuxPipeline.makeAssetURL(from: job.inputPath), options: .mappedIfSafe)
        let ts = try parseTransportStream(data: data, includePayloads: true, maxPESPerPID: Int.max)
        guard !ts.summaries.isEmpty else {
            throw FFmpegError.mediaFailure("No streams discovered in MPEG-TS input: \(job.inputPath)")
        }

        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        try await OutputStaging.stageAndPublish(to: destination, overwrite: job.overwriteExisting) {
            staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)

            var videoWriter:
                (
                    pid: UInt16, receiver: AVAssetWriterInput.SampleBufferReceiver,
                    desc: CMVideoFormatDescription, nalLenSize: Int
                )?
            var audioWriter:
                (
                    pid: UInt16, receiver: AVAssetWriterInput.SampleBufferReceiver,
                    desc: CMAudioFormatDescription, isADTS: Bool
                )?

            for summary in ts.summaries {
                if summary.codecType == "video" && !job.disableVideo && videoWriter == nil,
                    let units = ts.pesByPID[summary.pid]
                {
                    var combinedNALUs: [Data] = []
                    for pes in units.prefix(8) {
                        combinedNALUs.append(contentsOf: splitAnnexBNALUs(pes.payload))
                    }
                    if let desc = try buildVideoFormatDescriptionFromAnnexB(
                        streamType: summary.streamType, nalus: combinedNALUs)
                    {
                        let input = AVAssetWriterInput(
                            mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
                        videoWriter = (summary.pid, writer.inputReceiver(for: input), desc, 4)
                    }
                } else if summary.codecType == "audio" && !job.disableAudio && audioWriter == nil,
                    let units = ts.pesByPID[summary.pid],
                    let firstPES = units.first
                {
                    if summary.codecName == "aac", let adts = parseADTSHeader(firstPES.payload) {
                        var asbd = AudioStreamBasicDescription(
                            mSampleRate: Double(adts.sampleRate),
                            mFormatID: kAudioFormatMPEG4AAC,
                            mFormatFlags: 0,
                            mBytesPerPacket: 0,
                            mFramesPerPacket: 1024,
                            mBytesPerFrame: 0,
                            mChannelsPerFrame: UInt32(adts.channels),
                            mBitsPerChannel: 0,
                            mReserved: 0
                        )
                        var desc: CMAudioFormatDescription?
                        if CMAudioFormatDescriptionCreate(
                            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
                            == noErr,
                            let desc
                        {
                            let input = AVAssetWriterInput(
                                mediaType: .audio, outputSettings: nil, sourceFormatHint: desc)
                            audioWriter = (summary.pid, writer.inputReceiver(for: input), desc, true)
                        }
                    }
                }
            }

            guard videoWriter != nil || audioWriter != nil else {
                throw FFmpegError.mediaFailure("No compatible H.264/HEVC/AAC streams in MPEG-TS input.")
            }

            try writer.start()
            writer.startSession(atSourceTime: .zero)

            // Normalize base PTS to zero
            let allPTS = ts.pesByPID.values.flatMap { $0.compactMap(\.pts90k) }
            let basePTS90k = allPTS.min() ?? 0

            if let vw = videoWriter, let units = ts.pesByPID[vw.pid] {
                var lastDTS: UInt64 = 0
                for (i, pes) in units.enumerated() {
                    let nalus = splitAnnexBNALUs(pes.payload)
                    let vclNALUs = nalus.filter {
                        !isParameterSetNALU(
                            $0, isHEVC: ts.summaries.first(where: { $0.pid == vw.pid })?.codecName == "hevc")
                    }
                    guard !vclNALUs.isEmpty else { continue }
                    var avcc = Data()
                    for nalu in vclNALUs {
                        var lenBE = UInt32(nalu.count).bigEndian
                        withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
                        avcc.append(nalu)
                    }
                    let rawPTS = pes.pts90k ?? (lastDTS + 3600)
                    let relPTS = rawPTS >= basePTS90k ? (rawPTS - basePTS90k) : 0
                    let nextPTS =
                        (i + 1 < units.count ? units[i + 1].pts90k : nil).map {
                            $0 >= basePTS90k ? ($0 - basePTS90k) : relPTS + 3000
                        } ?? (relPTS + 3000)
                    let dur90k = max(Int64(1500), Int64(nextPTS) - Int64(relPTS))
                    let dts = max(lastDTS + (i == 0 ? 0 : 1), min(relPTS, lastDTS + 3000))
                    lastDTS = dts

                    if let sb = makeSampleBuffer(
                        payload: avcc,
                        pts: CMTime(value: Int64(max(dts, relPTS)), timescale: 90_000),
                        dts: CMTime(value: Int64(dts), timescale: 90_000),
                        duration: CMTime(value: dur90k, timescale: 90_000),
                        isAudio: false,
                        desc: vw.desc
                    ) {
                        try await vw.receiver.append(sb)
                    }
                }
                vw.receiver.finish()
            }

            if let aw = audioWriter, let units = ts.pesByPID[aw.pid] {
                var runningSamples: Int64 = 0
                for pes in units {
                    let frames = aw.isADTS ? splitADTSFrames(pes.payload) : [pes.payload]
                    for frame in frames where !frame.isEmpty {
                        let pts = CMTime(value: runningSamples, timescale: 48_000)
                        runningSamples += 1024
                        if let sb = makeSampleBuffer(
                            payload: frame,
                            pts: pts,
                            dts: nil,
                            duration: CMTime(value: 1024, timescale: 48_000),
                            isAudio: true,
                            desc: aw.desc
                        ) {
                            try await aw.receiver.append(sb)
                        }
                    }
                }
                aw.receiver.finish()
            }

            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed remuxing MPEG-TS.")
            }
        }
    }

    // MARK: - Streaming Container -> MPEG-TS

    public static func muxFromAsset(job: TranscodeJob) async throws {
        let (outFD, shouldClose) = try OutputStaging.openWritableDescriptor(
            path: job.outputPath,
            overwrite: job.overwriteExisting
        )
        defer {
            if shouldClose { try? outFD.close() }
        }

        try await streamAssetAsTS(inputPath: job.inputPath, job: job) { chunk in
            try writeAllData(chunk, to: outFD)
        }
    }

    // MARK: - Single-Pass HLS (.ts & .fmp4)

    public static func muxHLS(job: TranscodeJob) async throws {
        let playlistURL =
            try OutputStaging.prepareDestination(
                path: job.outputPath,
                overwrite: job.overwriteExisting,
                allowPipe: false
            ) ?? URL(filePath: job.outputPath)
        let dir = playlistURL.deletingLastPathComponent()
        let stem = playlistURL.deletingPathExtension().lastPathComponent
        let segDuration = max(0.5, job.hlsSegmentSeconds)

        if job.hlsSegmentType.lowercased() == "fmp4" {
            try await muxHLSFMP4(
                inputPath: job.inputPath,
                playlistURL: playlistURL,
                dir: dir,
                stem: stem,
                segmentSeconds: segDuration,
                job: job
            )
            return
        }

        let patPktInit = Data()
        _ = patPktInit

        var segmentFD: FileDescriptor?
        var currentSegIndex = 0
        var segmentStartSec: Double?
        var segmentEndSec: Double = 0
        var entries: [(name: String, duration: Double)] = []
        var psiHeaderBytes = Data()

        defer {
            if let fd = segmentFD { try? fd.close() }
        }

        try await streamAssetAsTSWithBoundaries(inputPath: job.inputPath, job: job) { item in
            switch item {
            case .psiHeader(let headerData):
                psiHeaderBytes = headerData
            case .packet(let tsData, let ptsSeconds, let isVideoSync):
                let startSec = segmentStartSec ?? ptsSeconds
                if segmentStartSec == nil {
                    segmentStartSec = ptsSeconds
                }
                let elapsed = ptsSeconds - startSec
                if segmentFD == nil {
                    let segName = "\(stem)\(currentSegIndex).ts"
                    let segURL = dir.appending(component: segName)
                    let (fd, _) = try OutputStaging.openWritableDescriptor(
                        path: segURL.path(percentEncoded: false),
                        overwrite: true
                    )
                    segmentFD = fd
                    try writeAllData(psiHeaderBytes, to: fd)
                } else if isVideoSync && elapsed >= segDuration {
                    if let fd = segmentFD {
                        try? fd.close()
                        segmentFD = nil
                    }
                    let finishedName = "\(stem)\(currentSegIndex).ts"
                    entries.append((finishedName, max(0.1, segmentEndSec - startSec)))
                    currentSegIndex += 1
                    segmentStartSec = ptsSeconds

                    let nextName = "\(stem)\(currentSegIndex).ts"
                    let nextURL = dir.appending(component: nextName)
                    let (fd, _) = try OutputStaging.openWritableDescriptor(
                        path: nextURL.path(percentEncoded: false),
                        overwrite: true
                    )
                    segmentFD = fd
                    try writeAllData(psiHeaderBytes, to: fd)
                }
                if let fd = segmentFD {
                    try writeAllData(tsData, to: fd)
                }
                segmentEndSec = max(segmentEndSec, ptsSeconds)
            }
        }

        if let fd = segmentFD {
            try? fd.close()
            segmentFD = nil
            let lastName = "\(stem)\(currentSegIndex).ts"
            let dur = max(0.1, segmentEndSec - (segmentStartSec ?? 0))
            entries.append((lastName, dur))
        }

        if let maxList = job.hlsListSize, maxList > 0, entries.count > maxList {
            entries = Array(entries.suffix(maxList))
        }
        let targetDur = max(1, Int(ceil(entries.map(\.duration).max() ?? segDuration)))
        var m3u8 = [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:\(targetDur)",
            "#EXT-X-MEDIA-SEQUENCE:0",
        ]
        for entry in entries {
            m3u8.append(
                String(format: "#EXTINF:%.3f,", locale: Locale(identifier: "en_US_POSIX"), entry.duration))
            m3u8.append(entry.name)
        }
        m3u8.append("#EXT-X-ENDLIST")
        try Data((m3u8.joined(separator: "\n") + "\n").utf8).write(to: playlistURL, options: .atomic)
    }

    private final class HLSSegmentDelegate: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        struct State {
            var initWritten = false
            var segments: [(name: String, duration: Double)] = []
            var nextIndex = 0
            var error: Error?
        }

        let dir: URL
        let stem: String
        let defaultDuration: Double
        let state = Mutex<State>(State())

        init(dir: URL, stem: String, defaultDuration: Double) {
            self.dir = dir
            self.stem = stem
            self.defaultDuration = defaultDuration
        }

        func assetWriter(
            _ writer: AVAssetWriter,
            didOutputSegmentData segmentData: Data,
            segmentType: AVAssetSegmentType,
            segmentReport: AVAssetSegmentReport?
        ) {
            state.withLock { st in
                do {
                    switch segmentType {
                    case .initialization:
                        try segmentData.write(to: dir.appending(component: "init.mp4"), options: .atomic)
                        st.initWritten = true
                    case .separable:
                        let name = "\(stem)\(st.nextIndex).m4s"
                        try segmentData.write(to: dir.appending(component: name), options: .atomic)
                        let repDur = segmentReport?.trackReports.first?.duration.seconds
                        let dur =
                            (repDur?.isFinite == true && (repDur ?? 0) > 0)
                            ? (repDur ?? defaultDuration) : defaultDuration
                        st.segments.append((name, dur))
                        st.nextIndex += 1
                    @unknown default:
                        break
                    }
                } catch {
                    st.error = error
                }
            }
        }
    }

    private static func muxHLSFMP4(
        inputPath: String,
        playlistURL: URL,
        dir: URL,
        stem: String,
        segmentSeconds: Double,
        job: TranscodeJob
    ) async throws {
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.load(.tracks)
        let selected = try RemuxPipeline.selectTracks(
            from: tracks, maps: job.maps,
            disableVideo: job.disableVideo, disableAudio: job.disableAudio, disableSubtitles: true
        )
        guard !selected.isEmpty else { throw FFmpegError.noMatchingStream(job.maps.first ?? "0") }

        let reader = try AVAssetReader(asset: asset)
        if let range = try await RemuxPipeline.resolveTimeRange(
            asset: asset, start: job.startTimeSeconds, duration: job.durationSeconds,
            to: job.toTimeSeconds)
        {
            reader.timeRange = range
        }

        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: segmentSeconds, preferredTimescale: 600)
        writer.initialSegmentStartTime = .zero
        writer.shouldOptimizeForNetworkUse = false

        let delegate = HLSSegmentDelegate(dir: dir, stem: stem, defaultDuration: segmentSeconds)
        writer.delegate = delegate

        let hasVideo = selected.contains(where: { $0.mediaType == .video })
        let hasAudio = selected.contains(where: { $0.mediaType == .audio })
        let requiresTranscodeForMultiTrack = hasVideo && hasAudio

        struct PumpBox: @unchecked Sendable {
            let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            let receiver: AVAssetWriterInput.SampleBufferReceiver
        }

        var pumps: [PumpBox] = []
        for track in selected {
            let desc = try await track.load(.formatDescriptions).first
            if !requiresTranscodeForMultiTrack {
                let readerOut = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let provider = reader.outputProvider(for: readerOut)
                let writerIn = AVAssetWriterInput(
                    mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: desc)
                pumps.append(PumpBox(provider: provider, receiver: writer.inputReceiver(for: writerIn)))
            } else if track.mediaType == .video {
                let natSize = try await track.load(.naturalSize)
                let w = max(2, Int(natSize.width.rounded()))
                let h = max(2, Int(natSize.height.rounded()))
                let readerOut = AVAssetReaderTrackOutput(
                    track: track,
                    outputSettings: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    ]
                )
                let codecType = try MediaWriterConfig.resolveAVVideoCodecType(job.videoCodec ?? "h264")
                let videoSettings = MediaWriterConfig.buildVideoOutputSettings(
                    codecType: codecType,
                    width: w,
                    height: h,
                    bitrate: job.videoBitrate,
                    quality: job.videoQuality,
                    profile: job.videoProfile,
                    level: job.videoLevel,
                    preset: job.preset
                )
                let writerIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                pumps.append(
                    PumpBox(
                        provider: reader.outputProvider(for: readerOut), receiver: writer.inputReceiver(for: writerIn)))
            } else if track.mediaType == .audio {
                let asbd = desc.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                let sr = job.sampleRate ?? Int(asbd?.mSampleRate ?? 48_000)
                let ch = job.channels ?? Int(asbd?.mChannelsPerFrame ?? 2)
                let readerOut = AVAssetReaderTrackOutput(
                    track: track,
                    outputSettings: [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVSampleRateKey: Double(sr),
                        AVNumberOfChannelsKey: ch,
                        AVLinearPCMBitDepthKey: 32,
                        AVLinearPCMIsFloatKey: true,
                        AVLinearPCMIsBigEndianKey: false,
                        AVLinearPCMIsNonInterleaved: false,
                    ]
                )
                let audioSettings = try AudioPipeline.audioOutputSettings(
                    codecName: job.audioCodec ?? "aac",
                    sampleRate: sr,
                    channels: ch,
                    bitrate: job.audioBitrate
                )
                let writerIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                pumps.append(
                    PumpBox(
                        provider: reader.outputProvider(for: readerOut), receiver: writer.inputReceiver(for: writerIn)))
            }
        }

        try reader.start()
        try writer.start()
        writer.startSession(atSourceTime: .zero)

        try await withThrowingDiscardingTaskGroup { group in
            for pump in pumps {
                group.addTask {
                    while let sample = try await pump.provider.next() {
                        try await pump.receiver.append(sample)
                    }
                    pump.receiver.finish()
                }
            }
        }
        try AssetReaderGuard.verifyCompleted(reader, context: "fMP4 HLS reader")
        await writer.finishWriting()
        if writer.status == .failed {
            throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter fMP4 HLS export failed.")
        }
        if let err = delegate.state.withLock({ $0.error }) {
            throw err
        }

        var segments = delegate.state.withLock { $0.segments }
        if let maxList = job.hlsListSize, maxList > 0, segments.count > maxList {
            segments = Array(segments.suffix(maxList))
        }
        let targetDur = max(1, Int(ceil(segments.map(\.duration).max() ?? segmentSeconds)))
        var m3u8 = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(targetDur)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-MAP:URI=\"init.mp4\"",
        ]
        for seg in segments {
            m3u8.append(
                String(format: "#EXTINF:%.3f,", locale: Locale(identifier: "en_US_POSIX"), seg.duration))
            m3u8.append(seg.name)
        }
        m3u8.append("#EXT-X-ENDLIST")
        try Data((m3u8.joined(separator: "\n") + "\n").utf8).write(to: playlistURL, options: .atomic)
    }

    // MARK: - Core TS Streaming Encoder

    private enum TSStreamEvent {
        case psiHeader(Data)
        case packet(data: Data, ptsSeconds: Double, isVideoSync: Bool)
    }

    private enum TSAudioMode {
        case aacADTS(srIndex: Int, channels: Int)
        case passthrough(streamType: UInt8, streamID: UInt8)
    }

    private static func streamAssetAsTS(
        inputPath: String,
        job: TranscodeJob,
        emit: (Data) throws -> Void
    ) async throws {
        var sentPSI = false
        try await streamAssetAsTSWithBoundaries(inputPath: inputPath, job: job) { event in
            switch event {
            case .psiHeader(let header):
                if !sentPSI {
                    try emit(header)
                    sentPSI = true
                }
            case .packet(let data, _, _):
                try emit(data)
            }
        }
    }

    private static func streamAssetAsTSWithBoundaries(
        inputPath: String,
        job: TranscodeJob,
        emit: (TSStreamEvent) throws -> Void
    ) async throws {
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.load(.tracks)
        let selected = try RemuxPipeline.selectTracks(
            from: tracks, maps: job.maps,
            disableVideo: job.disableVideo, disableAudio: job.disableAudio, disableSubtitles: true
        )
        guard !selected.isEmpty else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0")
        }

        let reader = try AVAssetReader(asset: asset)
        if let range = try await RemuxPipeline.resolveTimeRange(
            asset: asset, start: job.startTimeSeconds, duration: job.durationSeconds,
            to: job.toTimeSeconds)
        {
            reader.timeRange = range
        }

        var vProvider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?
        var aProvider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>?
        var vStreamType: UInt8 = 0x1B
        var aStreamType: UInt8 = 0x0F
        var videoParams: [Data] = []
        var nalHeaderLen = 4
        var audioMode: TSAudioMode = .aacADTS(srIndex: 3, channels: 2)

        for track in selected {
            let desc = try await track.load(.formatDescriptions).first
            let subType = desc.map(CMFormatDescriptionGetMediaSubType)
            if track.mediaType == .video && vProvider == nil {
                if subType == kCMVideoCodecType_HEVC {
                    vStreamType = 0x24
                    if let desc {
                        var count = 0
                        var hdrLen: Int32 = 4
                        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                            desc, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &hdrLen)
                        nalHeaderLen = max(1, Int(hdrLen))
                        for i in 0..<count {
                            var ptr: UnsafePointer<UInt8>?
                            var size = 0
                            if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                                desc, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                                == noErr,
                                let ptr
                            {
                                videoParams.append(Data(bytes: ptr, count: size))
                            }
                        }
                    }
                } else if subType == kCMVideoCodecType_H264 {
                    vStreamType = 0x1B
                    if let desc {
                        var count = 0
                        var hdrLen: Int32 = 4
                        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                            desc, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &hdrLen)
                        nalHeaderLen = max(1, Int(hdrLen))
                        for i in 0..<count {
                            var ptr: UnsafePointer<UInt8>?
                            var size = 0
                            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                                desc, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                                == noErr,
                                let ptr
                            {
                                videoParams.append(Data(bytes: ptr, count: size))
                            }
                        }
                    }
                } else {
                    throw FFmpegError.unsupportedCodec("MPEG-TS muxer only supports H.264 and HEVC video.")
                }
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                vProvider = reader.outputProvider(for: out)
            } else if track.mediaType == .audio && aProvider == nil {
                switch subType {
                case kAudioFormatMPEG4AAC, nil:
                    aStreamType = 0x0F
                    let asbd = desc.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                    let ch = Int(asbd?.mChannelsPerFrame ?? 2)
                    let srIdx = adtsSampleRateIndex(Int(asbd?.mSampleRate ?? 48_000))
                    audioMode = .aacADTS(srIndex: srIdx, channels: ch)
                case kAudioFormatMPEGLayer3, kAudioFormatMPEGLayer2, kAudioFormatMPEGLayer1:
                    aStreamType = 0x03
                    audioMode = .passthrough(streamType: 0x03, streamID: 0xC0)
                case kAudioFormatAC3:
                    aStreamType = 0x81
                    audioMode = .passthrough(streamType: 0x81, streamID: 0xBD)
                case kAudioFormatEnhancedAC3:
                    aStreamType = 0x87
                    audioMode = .passthrough(streamType: 0x87, streamID: 0xBD)
                default:
                    throw FFmpegError.unsupportedCodec(
                        "MPEG-TS muxer does not support audio FourCC '\(fourCCString(subType ?? 0))' directly; transcode audio to aac/mp3/ac3."
                    )
                }
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                aProvider = reader.outputProvider(for: out)
            }
        }

        try reader.start()
        var patCC: UInt8 = 0
        var pmtCC: UInt8 = 0
        var vCC: UInt8 = 0
        var aCC: UInt8 = 0

        let hasVideo = vProvider != nil
        let hasAudio = aProvider != nil
        var psiHeader = buildPAT(cc: &patCC)
        psiHeader.append(
            buildPMT(
                hasVideo: hasVideo, videoType: vStreamType, hasAudio: hasAudio, audioType: aStreamType,
                cc: &pmtCC))
        try emit(.psiHeader(psiHeader))

        struct QueuedTSPacket {
            let ptsSeconds: Double
            let pts90k: UInt64
            let isVideo: Bool
            let isSync: Bool
            let payload: Data
        }

        var nextVideo: QueuedTSPacket?
        var nextAudio: QueuedTSPacket?
        var vDone = !hasVideo
        var aDone = !hasAudio
        var lastVPTS = 0.0
        var lastAPTS = 0.0

        func pullVideo() async throws {
            while nextVideo == nil && !vDone, let vp = vProvider {
                guard let sample = try await vp.next() else {
                    vDone = true
                    return
                }
                let rawS = sample.presentationTimeStamp.seconds
                let sec =
                    (sample.presentationTimeStamp.isValid && rawS.isFinite && rawS >= 0) ? rawS : lastVPTS
                lastVPTS = sec
                let pts90k = UInt64(sec * 90_000.0)
                let isSync = sample.withUnsafeSampleBuffer { cmBuf -> Bool in
                    guard
                        let arr = CMSampleBufferGetSampleAttachmentsArray(cmBuf, createIfNecessary: false)
                            as? [[CFString: Any]],
                        let first = arr.first
                    else { return true }
                    return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
                }
                let annexB = sample.withUnsafeSampleBuffer { cmBuf -> Data in
                    extractAnnexB(
                        from: cmBuf, nalHeaderLength: nalHeaderLen, parameterSets: isSync ? videoParams : [])
                }
                if !annexB.isEmpty {
                    nextVideo = QueuedTSPacket(
                        ptsSeconds: sec, pts90k: pts90k, isVideo: true, isSync: isSync, payload: annexB)
                }
            }
        }

        func pullAudio() async throws {
            while nextAudio == nil && !aDone, let ap = aProvider {
                guard let sample = try await ap.next() else {
                    aDone = true
                    return
                }
                let rawS = sample.presentationTimeStamp.seconds
                let sec =
                    (sample.presentationTimeStamp.isValid && rawS.isFinite && rawS >= 0) ? rawS : lastAPTS
                lastAPTS = sec
                let pts90k = UInt64(sec * 90_000.0)
                let payload = sample.withUnsafeSampleBuffer { cmBuf -> Data in
                    switch audioMode {
                    case .aacADTS(let srIndex, let channels):
                        return extractADTS(from: cmBuf, srIndex: srIndex, channels: channels)
                    case .passthrough:
                        return extractRawBlockData(from: cmBuf)
                    }
                }
                if !payload.isEmpty {
                    nextAudio = QueuedTSPacket(
                        ptsSeconds: sec, pts90k: pts90k, isVideo: false, isSync: true, payload: payload)
                }
            }
        }

        try await pullVideo()
        try await pullAudio()
        var vCount = 0

        // PTS-ordered interleaving
        while nextVideo != nil || nextAudio != nil {
            let takeVideo: Bool
            if let v = nextVideo, let a = nextAudio {
                takeVideo = v.ptsSeconds <= a.ptsSeconds
            } else {
                takeVideo = nextVideo != nil
            }

            if takeVideo, let v = nextVideo {
                nextVideo = nil
                let pes = buildPES(streamID: 0xE0, pts90k: v.pts90k, payload: v.payload)
                let tsBytes = packetizePES(
                    pid: videoPID, pes: pes, pcr90k: (v.isSync || vCount % 10 == 0) ? v.pts90k : nil, cc: &vCC
                )
                try emit(.packet(data: tsBytes, ptsSeconds: v.ptsSeconds, isVideoSync: v.isSync))
                vCount += 1
                try await pullVideo()
            } else if let a = nextAudio {
                nextAudio = nil
                let streamID: UInt8 =
                    switch audioMode {
                    case .aacADTS: 0xC0
                    case .passthrough(_, let sID): sID
                    }
                let pes = buildPES(streamID: streamID, pts90k: a.pts90k, payload: a.payload)
                let tsBytes = packetizePES(pid: audioPID, pes: pes, pcr90k: nil, cc: &aCC)
                try emit(.packet(data: tsBytes, ptsSeconds: a.ptsSeconds, isVideoSync: false))
                try await pullAudio()
            }
        }

        try AssetReaderGuard.verifyCompleted(reader, context: "MPEG-TS reader")
    }

    // MARK: - TS Reader & Elementary Helpers

    private struct PESUnit {
        var pts90k: UInt64?
        var payload: Data
    }

    private struct ParsedTSResult {
        var summaries: [StreamSummary]
        var pesByPID: [UInt16: [PESUnit]]
    }

    private static func detectPacketStride(_ bytes: UnsafePointer<UInt8>, count: Int) -> (
        stride: Int, headerOffset: Int
    ) {
        if count >= m2tsPacketSize * 2 && bytes[4] == syncByte && bytes[4 + m2tsPacketSize] == syncByte {
            return (m2tsPacketSize, 4)
        }
        return (packetSize, 0)
    }

    private static func parseTransportStream(data: Data, includePayloads: Bool, maxPESPerPID: Int)
        throws -> ParsedTSResult
    {
        var pmtPidFound: UInt16 = pmtPID
        var summaries: [StreamSummary] = []
        var pesBuffers: [UInt16: Data] = [:]
        var completedPES: [UInt16: [PESUnit]] = [:]

        func flushPES(for pid: UInt16) {
            guard let buf = pesBuffers[pid], !buf.isEmpty else { return }
            pesBuffers[pid] = nil
            if let unit = parsePESUnit(buf) {
                completedPES[pid, default: []].append(unit)
            }
        }

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count >= packetSize
            else { return }
            let (stride, hdrOff) = detectPacketStride(base, count: raw.count)
            var offset = 0

            while offset + stride <= raw.count {
                let pktStart = offset + hdrOff
                guard base[pktStart] == syncByte else {
                    offset += 1
                    continue
                }
                let pktLimit = offset + stride
                let pid = (UInt16(base[pktStart + 1] & 0x1F) << 8) | UInt16(base[pktStart + 2])
                let pusi = (base[pktStart + 1] & 0x40) != 0
                let afc = (base[pktStart + 3] >> 4) & 0x03
                var payloadOffset = pktStart + 4
                if afc == 2 || afc == 3 {
                    guard payloadOffset < pktLimit else {
                        offset += stride
                        continue
                    }
                    let adaptLen = Int(base[payloadOffset])
                    payloadOffset += 1 + adaptLen
                }

                if afc == 1 || afc == 3, payloadOffset < pktLimit {
                    if pid == patPID && pusi {
                        let pointerField = Int(base[payloadOffset])
                        let secStart = payloadOffset + 1 + pointerField
                        if secStart + 12 <= pktLimit && base[secStart] == 0x00 {
                            pmtPidFound = (UInt16(base[secStart + 10] & 0x1F) << 8) | UInt16(base[secStart + 11])
                        }
                    } else if pid == pmtPidFound && pusi && summaries.isEmpty {
                        let pointerField = Int(base[payloadOffset])
                        let secStart = payloadOffset + 1 + pointerField
                        if secStart + 12 <= pktLimit && base[secStart] == 0x02 {
                            let secLen = (Int(base[secStart + 1] & 0x0F) << 8) | Int(base[secStart + 2])
                            let progInfoLen = (Int(base[secStart + 10] & 0x0F) << 8) | Int(base[secStart + 11])
                            var cursor = secStart + 12 + progInfoLen
                            let secEnd = min(pktLimit, secStart + 3 + secLen - 4)
                            while cursor + 5 <= secEnd {
                                let sType = base[cursor]
                                let ePID = (UInt16(base[cursor + 1] & 0x1F) << 8) | UInt16(base[cursor + 2])
                                let esInfoLen = (Int(base[cursor + 3] & 0x0F) << 8) | Int(base[cursor + 4])
                                let (cName, cType) = mapStreamType(sType)
                                if !summaries.contains(where: { $0.pid == ePID }) {
                                    summaries.append(
                                        StreamSummary(pid: ePID, streamType: sType, codecName: cName, codecType: cType))
                                }
                                cursor += 5 + esInfoLen
                            }
                        }
                    } else if includePayloads, summaries.contains(where: { $0.pid == pid }) {
                        if completedPES[pid, default: []].count < maxPESPerPID {
                            if pusi {
                                flushPES(for: pid)
                            }
                            if pusi || pesBuffers[pid] != nil {
                                let count = pktLimit - payloadOffset
                                if count > 0 {
                                    pesBuffers[pid, default: Data()].append(
                                        base.advanced(by: payloadOffset), count: count)
                                }
                            }
                        }
                    }
                }
                offset += stride
            }
        }

        if includePayloads {
            for pid in pesBuffers.keys where completedPES[pid, default: []].count < maxPESPerPID {
                flushPES(for: pid)
            }
        }
        return ParsedTSResult(summaries: summaries, pesByPID: completedPES)
    }

    private static func parsePESUnit(_ data: Data) -> PESUnit? {
        guard data.count >= 9,
            data[0] == 0x00, data[1] == 0x00, data[2] == 0x01
        else {
            return nil
        }
        let ptsDtsFlags = (data[7] >> 6) & 0x03
        let hdrDataLen = Int(data[8])
        let payloadStart = 9 + hdrDataLen
        guard payloadStart <= data.count else { return nil }

        var pts90k: UInt64?
        if ptsDtsFlags == 2 || ptsDtsFlags == 3, data.count >= 14 {
            let p0 = UInt64((data[9] >> 1) & 0x07) << 30
            let p1 = UInt64(data[10]) << 22
            let p2 = UInt64((data[11] >> 1) & 0x7F) << 15
            let p3 = UInt64(data[12]) << 7
            let p4 = UInt64((data[13] >> 1) & 0x7F)
            pts90k = p0 | p1 | p2 | p3 | p4
        }
        return PESUnit(pts90k: pts90k, payload: Data(data[payloadStart...]))
    }

    private static func splitAnnexBNALUs(_ payload: Data) -> [Data] {
        let bytes = Array(payload)
        var offsets: [(start: Int, naluStart: Int)] = []
        var i = 0
        while i + 3 <= bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                if i + 3 < bytes.count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    offsets.append((i, i + 4))
                    i += 4
                    continue
                } else if bytes[i + 2] == 1 {
                    offsets.append((i, i + 3))
                    i += 3
                    continue
                }
            }
            i += 1
        }
        var nalus: [Data] = []
        for idx in offsets.indices {
            let start = offsets[idx].naluStart
            let end = (idx + 1 < offsets.count) ? offsets[idx + 1].start : bytes.count
            if end > start {
                nalus.append(Data(bytes[start..<end]))
            }
        }
        return nalus
    }

    private static func isParameterSetNALU(_ nalu: Data, isHEVC: Bool) -> Bool {
        guard let first = nalu.first else { return false }
        if isHEVC {
            let type = (first >> 1) & 0x3F
            return type == 32 || type == 33 || type == 34 || type == 35
        }
        let type = first & 0x1F
        return type == 7 || type == 8 || type == 9
    }

    private static func buildVideoFormatDescriptionFromAnnexB(streamType: UInt8, nalus: [Data]) throws
        -> CMVideoFormatDescription?
    {
        if streamType == 0x24 {
            let vps = nalus.first(where: { (($0.first ?? 0) >> 1) & 0x3F == 32 })
            let sps = nalus.first(where: { (($0.first ?? 0) >> 1) & 0x3F == 33 })
            let pps = nalus.first(where: { (($0.first ?? 0) >> 1) & 0x3F == 34 })
            let sets = [vps, sps, pps].compactMap { $0 }
            guard sets.count >= 2 else { return nil }
            var desc: CMVideoFormatDescription?
            let status: OSStatus = sets[0].withUnsafeBytes { p0 in
                sets[1].withUnsafeBytes { p1 in
                    guard let b0 = p0.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        let b1 = p1.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    else {
                        return kCMFormatDescriptionError_InvalidParameter
                    }
                    if sets.count >= 3 {
                        return sets[2].withUnsafeBytes { p2 in
                            guard let b2 = p2.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                                return kCMFormatDescriptionError_InvalidParameter
                            }
                            let ptrs = [b0, b1, b2]
                            let sizes = [p0.count, p1.count, p2.count]
                            return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                                allocator: kCFAllocatorDefault, parameterSetCount: 3,
                                parameterSetPointers: ptrs, parameterSetSizes: sizes,
                                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &desc
                            )
                        }
                    }
                    let ptrs = [b0, b1]
                    let sizes = [p0.count, p1.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: 2,
                        parameterSetPointers: ptrs, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &desc
                    )
                }
            }
            return status == noErr ? desc : nil
        }

        guard let sps = nalus.first(where: { ($0.first ?? 0) & 0x1F == 7 }),
            let pps = nalus.first(where: { ($0.first ?? 0) & 0x1F == 8 })
        else {
            return nil
        }
        var desc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { sRaw in
            pps.withUnsafeBytes { pRaw in
                guard let sBase = sRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    let pBase = pRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else {
                    return kCMFormatDescriptionError_InvalidParameter
                }
                let ptrs = [sBase, pBase]
                let sizes = [sRaw.count, pRaw.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: ptrs,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
            }
        }
        return status == noErr ? desc : nil
    }

    private static func parseADTSHeader(_ payload: Data) -> (
        sampleRate: Int, channels: Int, frameLength: Int
    )? {
        guard payload.count >= 7, payload[0] == 0xFF, (payload[1] & 0xF0) == 0xF0 else { return nil }
        let srIdx = Int((payload[2] >> 2) & 0x0F)
        let rates = [
            96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350,
        ]
        let sampleRate = srIdx < rates.count ? rates[srIdx] : 48_000
        let channels = (Int(payload[2] & 0x01) << 2) | Int((payload[3] >> 6) & 0x03)
        let frameLen =
            (Int(payload[3] & 0x03) << 11) | (Int(payload[4]) << 3) | Int((payload[5] >> 5) & 0x07)
        return (sampleRate, max(1, channels), frameLen)
    }

    private static func splitADTSFrames(_ payload: Data) -> [Data] {
        var frames: [Data] = []
        var pos = 0
        while pos + 7 <= payload.count {
            guard payload[pos] == 0xFF, (payload[pos + 1] & 0xF0) == 0xF0 else {
                pos += 1
                continue
            }
            let frameLen =
                (Int(payload[pos + 3] & 0x03) << 11) | (Int(payload[pos + 4]) << 3)
                | Int((payload[pos + 5] >> 5) & 0x07)
            guard frameLen > 7, pos + frameLen <= payload.count else { break }
            // Strip 7-byte ADTS header so raw AAC frame enters AVAssetWriter
            frames.append(Data(payload[(pos + 7)..<(pos + frameLen)]))
            pos += frameLen
        }
        return frames
    }

    private static func makeSampleBuffer(
        payload: Data,
        pts: CMTime,
        dts: CMTime?,
        duration: CMTime,
        isAudio: Bool,
        desc: CMFormatDescription
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let count = payload.count
        var block: CMBlockBuffer?
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: count,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &block
            ) == noErr, let block
        else { return nil }
        let replaced = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
        }
        guard replaced == noErr else { return nil }

        var sb: CMSampleBuffer?
        if isAudio {
            var pktDesc = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(count))
            guard
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                    allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc,
                    sampleCount: 1, presentationTimeStamp: pts, packetDescriptions: &pktDesc,
                    sampleBufferOut: &sb
                ) == noErr, let sb
            else { return nil }
            return CMReadySampleBuffer(unsafeBuffer: sb)
        }

        var timing = CMSampleTimingInfo(
            duration: duration, presentationTimeStamp: pts, decodeTimeStamp: dts ?? .invalid)
        var size = count
        guard
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb
            ) == noErr, let sb
        else { return nil }
        return CMReadySampleBuffer(unsafeBuffer: sb)
    }

    // MARK: - TS Packet Builders

    private static func buildPAT(cc: inout UInt8) -> Data {
        var sec = Data([
            0x00, 0xB0, 0x0D,
            0x00, 0x01,
            0xC1, 0x00, 0x00,
            0x00, 0x01,
            UInt8(0xE0 | ((pmtPID >> 8) & 0x1F)), UInt8(pmtPID & 0xFF),
        ])
        appendCRC32(&sec)
        return wrapPSI(pid: patPID, section: sec, cc: &cc)
    }

    private static func buildPMT(
        hasVideo: Bool, videoType: UInt8, hasAudio: Bool, audioType: UInt8, cc: inout UInt8
    ) -> Data {
        var esEntries = Data()
        if hasVideo {
            esEntries.append(contentsOf: [
                videoType, UInt8(0xE0 | ((videoPID >> 8) & 0x1F)), UInt8(videoPID & 0xFF), 0xF0, 0x00,
            ])
        }
        if hasAudio {
            esEntries.append(contentsOf: [
                audioType, UInt8(0xE0 | ((audioPID >> 8) & 0x1F)), UInt8(audioPID & 0xFF), 0xF0, 0x00,
            ])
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
            0x00,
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
            0x00, 0x00,
            0x80, 0x80,
            0x05,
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
                    pkt.append(0x10)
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

    private static func extractAnnexB(
        from sampleBuffer: CMSampleBuffer, nalHeaderLength: Int, parameterSets: [Data]
    ) -> Data {
        var out = Data()
        for ps in parameterSets {
            out.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
            out.append(ps)
        }
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return out }
        var len = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard
            CMBlockBufferGetDataPointer(
                block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
                == noErr,
            let ptr
        else { return out }
        let raw = UnsafeRawBufferPointer(start: ptr, count: len)
        var offset = 0
        let hdr = max(1, min(4, nalHeaderLength))
        while offset + hdr <= len {
            var nalLen = 0
            for i in 0..<hdr {
                nalLen = (nalLen << 8) | Int(raw[offset + i])
            }
            offset += hdr
            guard nalLen > 0, offset + nalLen <= len else { break }
            out.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
            out.append(contentsOf: raw[offset..<(offset + nalLen)])
            offset += nalLen
        }
        return out
    }

    private static func extractRawBlockData(from sampleBuffer: CMSampleBuffer) -> Data {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return Data() }
        var len = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard
            CMBlockBufferGetDataPointer(
                block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
                == noErr,
            let ptr, len > 0
        else { return Data() }
        return Data(bytes: ptr, count: len)
    }

    private static func extractADTS(from sampleBuffer: CMSampleBuffer, srIndex: Int, channels: Int)
        -> Data
    {
        let raw = extractRawBlockData(from: sampleBuffer)
        guard !raw.isEmpty else { return Data() }
        let frameLen = raw.count + 7
        var out = Data([
            0xFF, 0xF1,
            UInt8((1 << 6) | ((srIndex & 0x0F) << 2) | ((channels >> 2) & 0x01)),
            UInt8(((channels & 0x03) << 6) | ((frameLen >> 11) & 0x03)),
            UInt8((frameLen >> 3) & 0xFF),
            UInt8(((frameLen & 0x07) << 5) | 0x1F),
            0xFC,
        ])
        out.append(raw)
        return out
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

    private static func adtsSampleRateIndex(_ rate: Int) -> Int {
        let rates = [
            96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350,
        ]
        return rates.firstIndex(of: rate) ?? 3
    }

    private static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xff),
            UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff),
            UInt8(code & 0xff),
        ]
        return String(decoding: bytes, as: UTF8.self)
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
        case 0x0F, 0x11: ("aac", "audio")
        case 0x03, 0x04: ("mp3", "audio")
        case 0x81: ("ac3", "audio")
        case 0x87: ("eac3", "audio")
        default: ("data", "data")
        }
    }
}
