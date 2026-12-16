import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import System
import VideoToolbox

public enum TranscodePipeline {
    public static func run(job: TranscodeJob) async throws {
        // 0. Complex multi-input filtergraph (-filter_complex)
        if job.filterComplex != nil {
            try await FilterComplexPipeline.run(job: job)
            return
        }

        // 0b. avfoundation device capture
        if job.inputFormat == "avfoundation" {
            try await CaptureAndPlayback.captureFromAVFoundation(job: job)
            return
        }

        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()

        // 1. Rawvideo -> Rawvideo fast path
        if job.inputFormat == "rawvideo" && (outExt == "rawvideo" || job.outputFormat == "rawvideo") {
            try RawPixelPipeline.runRawVideo(job: job)
            return
        }

        // 2. Null sink
        if outExt == "null" || job.outputPath == "/dev/null" {
            try await runNullSink(job: job)
            return
        }

        // 3. Raw PCM audio output (s16le, f32le, etc.)
        if AudioSampleFormat(ffmpegFormat: outExt) != nil {
            try await AudioPipeline.decodeToRawPCM(job: job)
            return
        }

        // 4. lavfi synthetic source -> Container / Image / GIF / Rawvideo
        if job.inputFormat == "lavfi" {
            try await runLavfiPipeline(job: job, outExt: outExt)
            return
        }

        // 5. Subtitle conversion or extraction (.srt, .vtt, .ass)
        let inExt = (job.inputFormat ?? URL(filePath: job.inputPath).pathExtension).lowercased()
        if SubtitlePipeline.subtitleExtensions.contains(inExt) || SubtitlePipeline.subtitleExtensions.contains(outExt) {
            try await SubtitlePipeline.run(job: job)
            return
        }

        // 6. Image / sequence input -> Container / GIF / Image / Rawvideo
        if job.inputFormat == "image2" || ImageFormatPipeline.imageExtensions.contains(inExt) {
            try await ImageFormatPipeline.runImageInputPipeline(job: job)
            return
        }

        // 7. Spool pipe:0 non-rawvideo inputs cleanly
        if job.inputPath == "-" || job.inputPath == "pipe:0" {
            let spooled = try PipeInputSpooler.spoolStandardInput(formatHint: job.inputFormat)
            defer { spooled.cleanup() }
            var spooledJob = job
            spooledJob.inputPath = spooled.url.path(percentEncoded: false)
            try await run(job: spooledJob)
            return
        }

        // 8. Matroska / WebM demux or mux
        if ["mkv", "webm"].contains(inExt) && !["mkv", "webm", "rawvideo", "null"].contains(outExt) && !ImageFormatPipeline.imageExtensions.contains(outExt) {
            try await MatroskaContainer.remuxToAVFoundation(job: job)
            return
        }
        if outExt == "mkv" || outExt == "webm" {
            try await MatroskaContainer.muxFromAsset(job: job)
            return
        }

        // 9. MPEG-TS and HLS output
        if outExt == "hls" || outExt == "m3u8" {
            try await MpegTSContainer.muxHLS(job: job)
            return
        }
        if outExt == "ts" || outExt == "m2ts" || outExt == "mpegts" {
            try await MpegTSContainer.muxFromAsset(job: job)
            return
        }

        // 10. Container -> Rawvideo
        if outExt == "rawvideo" {
            try await decodeContainerToRawVideo(job: job)
            return
        }

        // 11. Container -> Image(s) or Animated GIF
        if ImageFormatPipeline.imageExtensions.contains(outExt) {
            try await exportImages(job: job, formatExtension: outExt)
            return
        }

        // 12. Rawvideo -> Container
        if job.inputFormat == "rawvideo" {
            try await encodeRawVideoToContainer(job: job)
            return
        }

        // 13. Pure passthrough remux check
        let isVideoCopy = (job.videoCodec == nil || job.videoCodec == "copy")
            && job.videoFilterGraph == nil
            && job.outputDimensions == nil
            && job.outputFrameRate == nil
            && job.videoBitrate == nil
            && job.maxVideoFrames == nil
        let isAudioCopy = (job.audioCodec == nil || job.audioCodec == "copy")
            && job.audioFilterGraph == nil
            && job.sampleRate == nil
            && job.channels == nil
            && job.audioBitrate == nil
            && job.maxAudioFrames == nil

        if isVideoCopy && isAudioCopy && job.videoCodec == "copy" && (job.audioCodec == "copy" || job.disableAudio) {
            try await RemuxPipeline.remux(
                input: job.inputPath,
                output: job.outputPath,
                overwrite: job.overwriteExisting,
                maps: job.maps,
                disableVideo: job.disableVideo,
                disableAudio: job.disableAudio,
                disableSubtitles: job.disableSubtitles,
                startTimeSeconds: job.startTimeSeconds,
                durationSeconds: job.durationSeconds,
                toTimeSeconds: job.toTimeSeconds,
                outputFormat: job.outputFormat
            )
            return
        }

        // 14. Full Container-to-Container Transcode
        try await transcodeContainer(job: job)
    }

    // MARK: - Lavfi Generator Pipeline

    private static func runLavfiPipeline(job: TranscodeJob, outExt: String) async throws {
        let src = try LavfiSourceKind.parse(job.inputPath)
        if !src.isVideo {
            let (srcRate, srcCh, dur): (Int, Int, Double) = switch src {
            case let .sine(_, r, c, d), let .anullsrc(r, c, d), let .anoisesrc(_, r, c, d): (r, c, d)
            default: (44_100, 1, 5.0)
            }
            let outRate = job.sampleRate ?? srcRate
            let outCh = job.channels ?? srcCh
            let totalFrames = Int(((job.durationSeconds ?? dur) * Double(srcRate)).rounded())
            let filters = try AudioFilter.parseChain(job.audioFilterGraph)
            let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(outRate), channels: outCh)

            let destination = URL(filePath: job.outputPath)
            var cursor = 0
            try await writeFloatAudioContainer(
                totalFrames: totalFrames,
                sampleRate: outRate,
                channels: outCh,
                destination: destination,
                formatExtension: outExt,
                job: job
            ) { frameCount in
                var samples = LavfiGenerator.generateAudioFloatSamples(source: src, startSampleFrame: cursor, frameCount: frameCount)
                if !dsp.isIdentity { dsp.process(&samples) }
                cursor += frameCount
                return samples
            }
            return
        }

        // Video lavfi -> RGBA buffer -> reuse rawvideo/image/container pipelines
        let (dims, fps, dur): (VideoDimensions, Double, Double) = switch src {
        case let .testsrc(d, f, l), let .rgbtestsrc(d, f, l), let .color(_, d, f, l): (d, f, l)
        default: (try VideoDimensions(width: 320, height: 240), 25.0, 5.0)
        }
        let targetFPS = job.outputFrameRate ?? fps
        let totalFrames = min(job.maxVideoFrames ?? Int.max, max(1, Int(((job.durationSeconds ?? dur) * targetFPS).rounded())))
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)

        if ImageFormatPipeline.imageExtensions.contains(outExt) {
            var rgba = [UInt8]()
            var framesBGRA: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
            let captureCount = (outExt == "gif" && !job.outputPath.contains("%")) ? totalFrames : 1
            for i in 0..<captureCount {
                LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: i, into: &rgba)
                let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
                framesBGRA.append(processor.processBuffer(bgra, timeSeconds: Double(i) / targetFPS))
            }
            let data = (outExt == "gif" && framesBGRA.count > 1)
                ? try ImageFormatPipeline.encodeAnimatedGIF(framesBGRA: framesBGRA, fps: targetFPS)
                : try processor.encodeImage(from: framesBGRA[0], formatExtension: outExt)
            try data.write(to: URL(filePath: job.outputPath), options: .atomic)
            return
        }

        if outExt == "rawvideo" {
            let outFormat = job.outputPixelFormat ?? .rgba
            let outDims = processor.outputDimensions(for: dims)
            let fd: FileDescriptor = (job.outputPath == "-" || job.outputPath == "pipe:1")
                ? .standardOutput
                : try FileDescriptor.open(FilePath(job.outputPath), .writeOnly, options: [.create, .truncate], permissions: [.ownerReadWrite, .groupRead, .otherRead])
            defer { if job.outputPath != "-" && job.outputPath != "pipe:1" { try? fd.close() } }

            var rgba = [UInt8]()
            var bgraBytes = [UInt8](repeating: 0, count: outDims.width * outDims.height * 4)
            var outBytes = [UInt8](repeating: 0, count: outFormat.frameByteCount(width: outDims.width, height: outDims.height))
            for i in 0..<totalFrames {
                LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: i, into: &rgba)
                let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
                let proc = processor.processBuffer(bgra, timeSeconds: Double(i) / targetFPS)
                let rowBytes = outDims.width * 4
                proc.withUnsafeVImageBuffer { srcBuf in
                    bgraBytes.withUnsafeMutableBytes { dstRaw in
                        guard let sBase = srcBuf.data, let dBase = dstRaw.baseAddress else { return }
                        for y in 0..<outDims.height {
                            memcpy(dBase.advanced(by: y * rowBytes), sBase.advanced(by: y * srcBuf.rowBytes), rowBytes)
                        }
                    }
                }
                try RawPixelPipeline.convertFrame(src: bgraBytes.span, srcFormat: .bgra, srcDims: outDims, dst: &outBytes, dstFormat: outFormat, dstDims: outDims)
                try RawPixelPipeline.writeAll(outBytes.span.bytes, to: fd)
            }
            return
        }

        // Video lavfi -> Container (MP4/MOV)
        let destination = URL(filePath: job.outputPath)
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        let outDims = processor.outputDimensions(for: dims)
        let avCodec = try resolveAVVideoCodecType(job.videoCodec ?? "h264")
        try await RemuxPipeline.stageAndPublish(to: destination, overwrite: job.overwriteExisting ?? false) { staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: avCodec,
                AVVideoWidthKey: outDims.width,
                AVVideoHeightKey: outDims.height,
            ])
            let attrs = makePixelBufferAttributes(width: outDims.width, height: outDims.height)
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attrs)
            try writer.start()
            writer.startSession(atSourceTime: .zero)

            var rgba = [UInt8]()
            let timescale: Int32 = 60_000
            let step = Int64((Double(timescale) / targetFPS).rounded())
            for i in 0..<totalFrames {
                LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: i, into: &rgba)
                let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
                let proc = processor.processBuffer(bgra, timeSeconds: Double(i) / targetFPS)
                let mutablePB = try makeMutablePixelBuffer(width: outDims.width, height: outDims.height)
                mutablePB.withUnsafeBuffer { dstBuf in
                    processor.render(proc, into: dstBuf)
                }
                let ro = CVReadOnlyPixelBuffer(mutablePB)
                try await receiver.append(ro, with: CMTime(value: Int64(i) * step, timescale: timescale))
            }
            receiver.finish()
            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed on lavfi video.")
            }
        }
    }

    // MARK: - Container-to-Container Transcode

    private static func transcodeContainer(job: TranscodeJob) async throws {
        let destination = URL(filePath: job.outputPath)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            switch job.overwriteExisting {
            case false: return
            case nil: throw FFmpegError.outputAlreadyExists(job.outputPath)
            case true: break
            }
        }

        let outExt = (job.outputFormat ?? destination.pathExtension).lowercased()
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        let selectedTracks = try RemuxPipeline.selectTracks(
            from: tracks,
            maps: job.maps,
            disableVideo: job.disableVideo,
            disableAudio: job.disableAudio,
            disableSubtitles: job.disableSubtitles
        )
        guard !selectedTracks.isEmpty else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0")
        }

        let videoFilters = try VideoFilter.parseChain(job.videoFilterGraph)
        let filterProcessor = VideoFilterProcessor(
            filters: videoFilters,
            explicitOutputSize: job.outputDimensions
        )
        let audioFilters = try AudioFilter.parseChain(job.audioFilterGraph)

        try await RemuxPipeline.stageAndPublish(to: destination, overwrite: job.overwriteExisting ?? false) { staged in
            let reader = try AVAssetReader(asset: asset)
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            if job.optimizeForNetworkUse {
                writer.shouldOptimizeForNetworkUse = true
            }

            if let range = try await RemuxPipeline.resolveTimeRange(
                asset: asset,
                start: job.startTimeSeconds,
                duration: job.durationSeconds,
                to: job.toTimeSeconds
            ) {
                reader.timeRange = range
            }

            if !job.metadata.isEmpty {
                writer.metadata = job.metadata.map { key, value in
                    let item = AVMutableMetadataItem()
                    item.keySpace = .common
                    item.key = key as NSString
                    item.value = value as NSString
                    return item
                }
            }

            struct UncheckedBox<T>: @unchecked Sendable {
                let value: T
            }

            enum TrackTaskConfig: Sendable {
                case samplePassthrough(
                    provider: UncheckedBox<AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>>,
                    receiver: UncheckedBox<AVAssetWriterInput.SampleBufferReceiver>
                )
                case videoTranscode(
                    provider: UncheckedBox<AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>>,
                    receiver: UncheckedBox<AVAssetWriterInput.PixelBufferReceiver>,
                    processor: VideoFilterProcessor,
                    outputDims: VideoDimensions,
                    targetFPS: Double?,
                    maxFrames: Int?
                )
                case audioTranscode(
                    provider: UncheckedBox<AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>>,
                    receiver: UncheckedBox<AVAssetWriterInput.SampleBufferReceiver>,
                    dsp: UncheckedBox<AudioDSPProcessor>,
                    maxFrames: Int?
                )
            }

            var configs: [TrackTaskConfig] = []

            for track in selectedTracks {
                let (descriptions, naturalSize, _, preferredTransform) = try await track.load(
                    .formatDescriptions,
                    .naturalSize,
                    .nominalFrameRate,
                    .preferredTransform
                )

                if track.mediaType == .video {
                    let codecPref = job.videoCodec ?? "h264"
                    let isPassthrough = codecPref == "copy"
                        && filterProcessor.isIdentity
                        && job.outputFrameRate == nil
                        && job.videoBitrate == nil
                        && job.maxVideoFrames == nil

                    if isPassthrough {
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: descriptions.first)
                        input.transform = preferredTransform
                        configs.append(.samplePassthrough(
                            provider: UncheckedBox(value: reader.outputProvider(for: output)),
                            receiver: UncheckedBox(value: writer.inputReceiver(for: input))
                        ))
                    } else {
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                        ])

                        let inDims = try VideoDimensions(
                            width: max(1, Int(naturalSize.width.rounded())),
                            height: max(1, Int(naturalSize.height.rounded()))
                        )
                        let outDims = filterProcessor.outputDimensions(for: inDims)
                        let avCodec = try resolveAVVideoCodecType(codecPref)

                        var compressionProps: [String: any Sendable] = [:]
                        if let bps = job.videoBitrate {
                            compressionProps[AVVideoAverageBitRateKey] = bps
                        }
                        var videoSettings: [String: any Sendable] = [
                            AVVideoCodecKey: avCodec,
                            AVVideoWidthKey: outDims.width,
                            AVVideoHeightKey: outDims.height,
                        ]
                        if !compressionProps.isEmpty {
                            videoSettings[AVVideoCompressionPropertiesKey] = compressionProps
                        }

                        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                        input.transform = preferredTransform

                        let pbAttrs = makePixelBufferAttributes(width: outDims.width, height: outDims.height)
                        let pbReceiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: pbAttrs)
                        let targetFPS = job.outputFrameRate ?? filterProcessor.targetFPS(defaultFPS: nil)

                        configs.append(.videoTranscode(
                            provider: UncheckedBox(value: reader.outputProvider(for: output)),
                            receiver: UncheckedBox(value: pbReceiver),
                            processor: filterProcessor,
                            outputDims: outDims,
                            targetFPS: targetFPS,
                            maxFrames: job.maxVideoFrames
                        ))
                    }
                } else if track.mediaType == .audio {
                    let codecPref = job.audioCodec ?? defaultAudioCodec(for: fileType)
                    var filterSampleRate = job.sampleRate
                    var filterChannels = job.channels

                    for f in audioFilters {
                        switch f {
                        case let .aresample(sr): filterSampleRate = filterSampleRate ?? sr
                        case let .aformat(_, sr, ch):
                            if let sr { filterSampleRate = filterSampleRate ?? sr }
                            if let ch { filterChannels = filterChannels ?? ch }
                        default: break
                        }
                    }

                    let asbd = descriptions.first
                        .flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?
                        .pointee
                    let outRate = filterSampleRate ?? Int(asbd?.mSampleRate ?? 48_000)
                    let outChannels = filterChannels ?? Int(asbd?.mChannelsPerFrame ?? 2)
                    let dsp = AudioDSPProcessor(filters: audioFilters, sampleRate: Double(outRate), channels: outChannels)

                    let isPassthrough = codecPref == "copy"
                        && dsp.isIdentity
                        && filterSampleRate == nil
                        && filterChannels == nil
                        && job.audioBitrate == nil
                        && job.maxAudioFrames == nil

                    if isPassthrough {
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: descriptions.first)
                        configs.append(.samplePassthrough(
                            provider: UncheckedBox(value: reader.outputProvider(for: output)),
                            receiver: UncheckedBox(value: writer.inputReceiver(for: input))
                        ))
                    } else {
                        let decodeSettings: [String: any Sendable] = [
                            AVFormatIDKey: kAudioFormatLinearPCM,
                            AVSampleRateKey: Double(outRate),
                            AVNumberOfChannelsKey: outChannels,
                            AVLinearPCMBitDepthKey: 32,
                            AVLinearPCMIsFloatKey: true,
                            AVLinearPCMIsBigEndianKey: false,
                            AVLinearPCMIsNonInterleaved: false,
                        ]
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)

                        let encodeSettings = try AudioPipeline.audioOutputSettings(
                            codecName: codecPref,
                            sampleRate: outRate,
                            channels: outChannels,
                            bitrate: job.audioBitrate
                        )
                        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: encodeSettings)

                        configs.append(.audioTranscode(
                            provider: UncheckedBox(value: reader.outputProvider(for: output)),
                            receiver: UncheckedBox(value: writer.inputReceiver(for: input)),
                            dsp: UncheckedBox(value: dsp),
                            maxFrames: job.maxAudioFrames
                        ))
                    }
                }
            }

            try reader.start()
            try writer.start()
            let startTime = job.startTimeSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .zero
            writer.startSession(atSourceTime: startTime)

            try await withThrowingDiscardingTaskGroup { group in
                for config in configs {
                    group.addTask {
                        switch config {
                        case let .samplePassthrough(providerBox, receiverBox):
                            let provider = providerBox.value
                            let receiver = receiverBox.value
                            while let sample = try await provider.next() {
                                try await receiver.append(sample)
                            }
                            receiver.finish()

                        case let .videoTranscode(providerBox, receiverBox, processor, outDims, targetFPS, maxFrames):
                            let provider = providerBox.value
                            let receiver = receiverBox.value
                            var frameCount = 0
                            var nextAllowedTime: CMTime?
                            let frameDuration = targetFPS.map { CMTime(seconds: 1.0 / $0, preferredTimescale: 60_000) }
                            let ptsScale = processor.ptsFactor

                            while let sample = try await provider.next() {
                                if let maxFrames, frameCount >= maxFrames { break }
                                let rawPTS = sample.presentationTimeStamp
                                let pts = abs(ptsScale - 1.0) > 1e-4
                                    ? CMTime(seconds: rawPTS.seconds * ptsScale, preferredTimescale: 60_000)
                                    : rawPTS
                                if let dt = frameDuration {
                                    if let allowed = nextAllowedTime, pts < allowed {
                                        continue
                                    }
                                    nextAllowedTime = pts + dt
                                }

                                guard let videoSample = CMReadySampleBuffer<CVReadOnlyPixelBuffer>(sample) else {
                                    continue
                                }
                                let readOnlyBuffer: CVReadOnlyPixelBuffer
                                if processor.isIdentity {
                                    readOnlyBuffer = videoSample.content
                                } else {
                                    let mutablePB = try allocateOutputPixelBuffer(
                                        pool: receiver.pixelBufferPool,
                                        width: outDims.width,
                                        height: outDims.height
                                    )
                                    processor.apply(from: videoSample.content, to: mutablePB, timeSeconds: pts.seconds)
                                    readOnlyBuffer = CVReadOnlyPixelBuffer(mutablePB)
                                }

                                try await receiver.append(readOnlyBuffer, with: pts)
                                frameCount += 1
                            }
                            receiver.finish()

                        case let .audioTranscode(providerBox, receiverBox, dspBox, maxFrames):
                            let provider = providerBox.value
                            let receiver = receiverBox.value
                            let dsp = dspBox.value
                            var count = 0
                            while let sample = try await provider.next() {
                                if let maxFrames, count >= maxFrames { break }
                                if !dsp.isIdentity {
                                    try sample.withUnsafeSampleBuffer { cmBuf in
                                        try applyAudioDSPInPlace(cmBuf, dsp: dsp)
                                    }
                                }
                                try await receiver.append(sample)
                                count += 1
                            }
                            dsp.flushSilenceDetectIfNeeded()
                            receiver.finish()
                        }
                    }
                }
            }

            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed to finalize output.")
            }
            if reader.status == .failed {
                throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed during transcode.")
            }
        }
    }

    // MARK: - Container -> Raw Video

    private static func decodeContainerToRawVideo(job: TranscodeJob) async throws {
        let outFormat = job.outputPixelFormat ?? .rgba
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)

        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        let selected = try RemuxPipeline.selectTracks(
            from: tracks,
            maps: job.maps,
            disableVideo: false,
            disableAudio: true,
            disableSubtitles: true
        )
        guard let track = selected.first(where: { $0.mediaType == .video }) else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0:v:0")
        }

        let naturalSize = try await track.load(.naturalSize)
        let inDims = try VideoDimensions(
            width: max(1, Int(naturalSize.width.rounded())),
            height: max(1, Int(naturalSize.height.rounded()))
        )
        let outDims = processor.outputDimensions(for: inDims)

        let reader = try AVAssetReader(asset: asset)
        if let range = try await RemuxPipeline.resolveTimeRange(
            asset: asset,
            start: job.startTimeSeconds,
            duration: job.durationSeconds,
            to: job.toTimeSeconds
        ) {
            reader.timeRange = range
        }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()

        let outputFD: FileDescriptor
        if job.outputPath == "-" || job.outputPath == "pipe:1" {
            outputFD = .standardOutput
        } else {
            let options: FileDescriptor.OpenOptions = (job.overwriteExisting == true)
                ? [.create, .truncate]
                : [.create, .exclusiveCreate]
            outputFD = try FileDescriptor.open(
                FilePath(job.outputPath),
                .writeOnly,
                options: options,
                permissions: [.ownerReadWrite, .groupRead, .otherRead]
            )
        }
        defer {
            if job.outputPath != "-" && job.outputPath != "pipe:1" {
                try? outputFD.close()
            }
        }

        var bgraBytes = [UInt8](repeating: 0, count: outDims.width * outDims.height * 4)
        var outBytes = [UInt8](repeating: 0, count: outFormat.frameByteCount(width: outDims.width, height: outDims.height))
        var count = 0

        while let sample = try await provider.next() {
            if let limit = job.maxVideoFrames, count >= limit { break }
            let t = sample.presentationTimeStamp.seconds
            try sample.withUnsafeSampleBuffer { cmBuf in
                guard let imageBuffer = CMSampleBufferGetImageBuffer(cmBuf) else { return }
                if processor.isIdentity {
                    CVPixelBufferLockBaseAddress(imageBuffer, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(imageBuffer, .readOnly) }
                    guard let base = CVPixelBufferGetBaseAddress(imageBuffer) else { return }
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer)
                    let rowBytes = outDims.width * 4
                    bgraBytes.withUnsafeMutableBytes { dstRaw in
                        guard let dstBase = dstRaw.baseAddress else { return }
                        for y in 0..<outDims.height {
                            memcpy(dstBase.advanced(by: y * rowBytes), base.advanced(by: y * bytesPerRow), rowBytes)
                        }
                    }
                } else {
                    let processed = processor.processBGRA(imageBuffer, timeSeconds: t.isFinite ? t : 0.0)
                    let rowBytes = outDims.width * 4
                    processed.withUnsafeVImageBuffer { srcBuf in
                        bgraBytes.withUnsafeMutableBytes { dstRaw in
                            guard let srcBase = srcBuf.data, let dstBase = dstRaw.baseAddress else { return }
                            for y in 0..<outDims.height {
                                memcpy(dstBase.advanced(by: y * rowBytes), srcBase.advanced(by: y * srcBuf.rowBytes), rowBytes)
                            }
                        }
                    }
                }

                try RawPixelPipeline.convertFrame(
                    src: bgraBytes.span,
                    srcFormat: .bgra,
                    srcDims: outDims,
                    dst: &outBytes,
                    dstFormat: outFormat,
                    dstDims: outDims
                )
                try RawPixelPipeline.writeAll(outBytes.span.bytes, to: outputFD)
                count += 1
            }
        }
    }

    // MARK: - Rawvideo -> Container

    private static func encodeRawVideoToContainer(job: TranscodeJob) async throws {
        guard let inDims = job.inputDimensions else {
            throw FFmpegError.missingDimensions
        }
        let inFormat = job.inputPixelFormat ?? .rgba
        let destination = URL(filePath: job.outputPath)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            switch job.overwriteExisting {
            case false: return
            case nil: throw FFmpegError.outputAlreadyExists(job.outputPath)
            case true: break
            }
        }

        let outExt = (job.outputFormat ?? destination.pathExtension).lowercased()
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)
        let outDims = processor.outputDimensions(for: inDims)
        let fps = job.outputFrameRate ?? job.inputFrameRate ?? 30.0
        let avCodec = try resolveAVVideoCodecType(job.videoCodec ?? "h264")

        let inputFD: FileDescriptor = (job.inputPath == "-" || job.inputPath == "pipe:0")
            ? .standardInput
            : try FileDescriptor.open(FilePath(job.inputPath), .readOnly)
        defer {
            if job.inputPath != "-" && job.inputPath != "pipe:0" {
                try? inputFD.close()
            }
        }

        try await RemuxPipeline.stageAndPublish(to: destination, overwrite: job.overwriteExisting ?? false) { staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            if job.optimizeForNetworkUse {
                writer.shouldOptimizeForNetworkUse = true
            }
            var compressionProps: [String: any Sendable] = [:]
            if let bps = job.videoBitrate {
                compressionProps[AVVideoAverageBitRateKey] = bps
            }
            var videoSettings: [String: any Sendable] = [
                AVVideoCodecKey: avCodec,
                AVVideoWidthKey: outDims.width,
                AVVideoHeightKey: outDims.height,
            ]
            if !compressionProps.isEmpty {
                videoSettings[AVVideoCompressionPropertiesKey] = compressionProps
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)

            let pbAttrs = makePixelBufferAttributes(width: outDims.width, height: outDims.height)
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: pbAttrs)
            try writer.start()
            writer.startSession(atSourceTime: .zero)

            let frameBytes = inFormat.frameByteCount(width: inDims.width, height: inDims.height)
            var srcFrame = [UInt8](repeating: 0, count: frameBytes)
            var bgraFrame = [UInt8](repeating: 0, count: inDims.width * inDims.height * 4)
            var frameIndex = 0
            let timescale: Int32 = 60_000
            let stepValue = Int64((Double(timescale) / fps).rounded())

            while true {
                if let maxFrames = job.maxVideoFrames, frameIndex >= maxFrames { break }
                let n = try readExactly(from: inputFD, into: &srcFrame)
                if n == 0 { break }
                if n < frameBytes { throw FFmpegError.incompletePixelData }

                try RawPixelPipeline.convertFrame(
                    src: srcFrame.span,
                    srcFormat: inFormat,
                    srcDims: inDims,
                    dst: &bgraFrame,
                    dstFormat: .bgra,
                    dstDims: inDims
                )

                var mutableInput = try makeMutablePixelBuffer(width: inDims.width, height: inDims.height)
                mutableInput.accessUnsafeMutableRawPlaneBytes { planes in
                    guard let plane = planes.first, let dstBase = plane.bytes.baseAddress else { return }
                    let bpr = plane.properties.bytesPerRow
                    let row = inDims.width * 4
                    bgraFrame.withUnsafeBytes { raw in
                        guard let srcBase = raw.baseAddress else { return }
                        for y in 0..<inDims.height {
                            memcpy(dstBase.advanced(by: y * bpr), srcBase.advanced(by: y * row), row)
                        }
                    }
                }

                let pts = CMTime(value: Int64(frameIndex) * stepValue, timescale: timescale)
                let readOnlyPB: CVReadOnlyPixelBuffer
                if processor.isIdentity {
                    readOnlyPB = CVReadOnlyPixelBuffer(mutableInput)
                } else {
                    let inputReadOnly = CVReadOnlyPixelBuffer(mutableInput)
                    let mutablePB = try allocateOutputPixelBuffer(
                        pool: receiver.pixelBufferPool,
                        width: outDims.width,
                        height: outDims.height
                    )
                    processor.apply(from: inputReadOnly, to: mutablePB, timeSeconds: pts.seconds)
                    readOnlyPB = CVReadOnlyPixelBuffer(mutablePB)
                }

                try await receiver.append(readOnlyPB, with: pts)
                frameIndex += 1
            }

            receiver.finish()
            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed.")
            }
        }
    }

    // MARK: - Image & Animated GIF Export

    private static func exportImages(job: TranscodeJob, formatExtension: String) async throws {
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        let selected = try RemuxPipeline.selectTracks(
            from: tracks,
            maps: job.maps,
            disableVideo: false,
            disableAudio: true,
            disableSubtitles: true
        )
        guard let track = selected.first(where: { $0.mediaType == .video }) else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0:v:0")
        }

        let nominalFPS = try await track.load(.nominalFrameRate)
        let reader = try AVAssetReader(asset: asset)
        if let range = try await RemuxPipeline.resolveTimeRange(
            asset: asset,
            start: job.startTimeSeconds,
            duration: job.durationSeconds,
            to: job.toTimeSeconds
        ) {
            reader.timeRange = range
        }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()

        let isSequence = job.outputPath.contains("%")
        let isAnimatedGIF = formatExtension == "gif" && !isSequence
        let maxFrames = job.maxVideoFrames ?? ((isSequence || isAnimatedGIF) ? Int.max : 1)

        if isAnimatedGIF {
            var gifFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
            while let sample = try await provider.next() {
                if gifFrames.count >= maxFrames { break }
                let t = sample.presentationTimeStamp.seconds
                sample.withUnsafeSampleBuffer { cmBuf in
                    guard let pb = CMSampleBufferGetImageBuffer(cmBuf) else { return }
                    gifFrames.append(processor.processBGRA(pb, timeSeconds: t.isFinite ? t : 0.0))
                }
            }
            let fps = job.outputFrameRate ?? (nominalFPS > 0 ? Double(nominalFPS) : 15.0)
            let data = try ImageFormatPipeline.encodeAnimatedGIF(framesBGRA: gifFrames, fps: fps)
            try data.write(to: URL(filePath: job.outputPath), options: .atomic)
            return
        }

        var frameIndex = 1
        while let sample = try await provider.next() {
            if frameIndex > maxFrames { break }
            let t = sample.presentationTimeStamp.seconds
            let renderedData: Data? = try sample.withUnsafeSampleBuffer { cmBuf in
                guard let pb = CMSampleBufferGetImageBuffer(cmBuf) else { return nil }
                let bgra = processor.processBGRA(pb, timeSeconds: t.isFinite ? t : 0.0)
                let ext = isSequence
                    ? URL(filePath: job.outputPath).pathExtension.lowercased()
                    : formatExtension
                return try processor.encodeImage(from: bgra, formatExtension: ext)
            }

            guard let data = renderedData else { continue }
            let targetPath = isSequence ? formatPatternPath(job.outputPath, index: frameIndex) : job.outputPath
            let targetURL = URL(filePath: targetPath)
            if FileManager.default.fileExists(atPath: targetPath) && job.overwriteExisting == nil {
                throw FFmpegError.outputAlreadyExists(targetPath)
            }
            if job.overwriteExisting != false || !FileManager.default.fileExists(atPath: targetPath) {
                try data.write(to: targetURL, options: .atomic)
            }
            frameIndex += 1
        }
    }

    // MARK: - Null Sink

    private static func runNullSink(job: TranscodeJob) async throws {
        if job.inputFormat == "rawvideo" {
            let fd: FileDescriptor = (job.inputPath == "-" || job.inputPath == "pipe:0")
                ? .standardInput
                : try FileDescriptor.open(FilePath(job.inputPath), .readOnly)
            defer {
                if job.inputPath != "-" && job.inputPath != "pipe:0" { try? fd.close() }
            }
            var sink = [UInt8](repeating: 0, count: 1 << 20)
            while true {
                let n = try sink.withUnsafeMutableBytes { try fd.read(into: $0, retryOnInterrupt: true) }
                if n == 0 { break }
            }
            return
        }

        if job.inputFormat == "lavfi" {
            let src = try LavfiSourceKind.parse(job.inputPath)
            let filters = try AudioFilter.parseChain(job.audioFilterGraph)
            if !src.isVideo {
                let (sr, ch, dur): (Int, Int, Double) = switch src {
                case let .sine(_, r, c, d), let .anullsrc(r, c, d), let .anoisesrc(_, r, c, d): (r, c, d)
                default: (44_100, 1, 5.0)
                }
                let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(sr), channels: ch)
                let total = Int(((job.durationSeconds ?? dur) * Double(sr)).rounded())
                var cursor = 0
                while cursor < total {
                    let count = min(8192, total - cursor)
                    var samples = LavfiGenerator.generateAudioFloatSamples(source: src, startSampleFrame: cursor, frameCount: count)
                    if !dsp.isIdentity { dsp.process(&samples) }
                    cursor += count
                }
                dsp.flushSilenceDetectIfNeeded()
            }
            return
        }

        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        let selected = try RemuxPipeline.selectTracks(
            from: tracks,
            maps: job.maps,
            disableVideo: job.disableVideo,
            disableAudio: job.disableAudio,
            disableSubtitles: job.disableSubtitles
        )
        let reader = try AVAssetReader(asset: asset)
        if let range = try await RemuxPipeline.resolveTimeRange(
            asset: asset,
            start: job.startTimeSeconds,
            duration: job.durationSeconds,
            to: job.toTimeSeconds
        ) {
            reader.timeRange = range
        }

        struct ProviderBox: @unchecked Sendable {
            let value: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        }
        var providers: [ProviderBox] = []
        for track in selected {
            let settings: [String: any Sendable]? = switch track.mediaType {
            case .video: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            case .audio: [AVFormatIDKey: kAudioFormatLinearPCM]
            default: nil
            }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            providers.append(ProviderBox(value: reader.outputProvider(for: output)))
        }
        try reader.start()
        try await withThrowingDiscardingTaskGroup { group in
            for providerBox in providers {
                group.addTask {
                    while let _ = try await providerBox.value.next() {}
                }
            }
        }
    }

    // MARK: - Pixel & Audio Buffer Helpers

    public static func makePixelBufferAttributes(width: Int, height: Int) -> CVPixelBufferCreationAttributes {
        var attrs = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: width, height: height),
            compatibility: []
        )
        attrs.backing = .memory
        return attrs
    }

    public static func makeMutablePixelBuffer(width: Int, height: Int) throws -> CVMutablePixelBuffer {
        var ioAttrs = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: width, height: height),
            compatibility: [.metalTexture]
        )
        ioAttrs.backing = .ioSurface
        if let buffer = try? CVMutablePixelBuffer(ioAttrs) {
            return buffer
        }
        return try CVMutablePixelBuffer(makePixelBufferAttributes(width: width, height: height))
    }

    private static func allocateOutputPixelBuffer(
        pool: CVMutablePixelBuffer.Pool?,
        width: Int,
        height: Int
    ) throws -> CVMutablePixelBuffer {
        if let pool, let pooled = try? pool.makeMutablePixelBuffer() {
            return pooled
        }
        return try makeMutablePixelBuffer(width: width, height: height)
    }

    private static func rgbaBytesToBGRAPixelBuffer(
        _ rgba: [UInt8],
        width: Int,
        height: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let bgra = vImage.PixelBuffer<vImage.Interleaved8x4>(width: width, height: height)
        rgba.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            let view = vImage.PixelBuffer<vImage.Interleaved8x4>(
                data: UnsafeMutableRawPointer(mutating: ptr),
                width: width,
                height: height,
                byteCountPerRow: width * 4,
                pixelFormat: vImage.Interleaved8x4.self
            )
            view.permuteChannels(to: (2, 1, 0, 3), destination: bgra)
        }
        return bgra
    }

    public static func writeFloatAudioContainer(
        totalFrames: Int,
        sampleRate: Int,
        channels: Int,
        destination: URL,
        formatExtension: String,
        job: TranscodeJob,
        chunkProvider: (Int) -> [Float]
    ) async throws {
        let fileType = try RemuxPipeline.resolveFileType(extensionName: formatExtension)
        let codecName = job.audioCodec ?? defaultAudioCodec(for: fileType)
        let encodeSettings = try AudioPipeline.audioOutputSettings(
            codecName: codecName, sampleRate: sampleRate, channels: channels, bitrate: job.audioBitrate
        )

        try await RemuxPipeline.stageAndPublish(to: destination, overwrite: job.overwriteExisting ?? false) { staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: encodeSettings)
            let receiver = writer.inputReceiver(for: input)
            try writer.start()
            writer.startSession(atSourceTime: .zero)

            var asbd = AudioStreamBasicDescription(
                mSampleRate: Double(sampleRate),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(4 * channels),
                mFramesPerPacket: 1,
                mBytesPerFrame: UInt32(4 * channels),
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 32,
                mReserved: 0
            )
            var desc: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &asbd,
                layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &desc
            )

            if let desc {
                var writtenFrames = 0
                while writtenFrames < totalFrames {
                    let count = min(4096, totalFrames - writtenFrames)
                    let chunk = chunkProvider(count)
                    if let sampleBuf = makeFloatPCMSampleBuffer(
                        samples: chunk, frameCount: count, startFrame: writtenFrames,
                        sampleRate: sampleRate, channels: channels, formatDescription: desc
                    ) {
                        try await receiver.append(sampleBuf)
                    }
                    writtenFrames += count
                }
            }
            receiver.finish()
            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed while encoding audio container.")
            }
        }
    }

    private static func makeFloatPCMSampleBuffer(
        samples: [Float],
        frameCount: Int,
        startFrame: Int,
        sampleRate: Int,
        channels: Int,
        formatDescription: CMAudioFormatDescription
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let byteCount = samples.count * MemoryLayout<Float>.size
        guard byteCount > 0 else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block
        ) == noErr, let block else { return nil }

        let replaced = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard replaced == noErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue(startFrame), timescale: CMTimeScale(sampleRate))
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }
        return CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
    }

    private static func defaultAudioCodec(for fileType: AVFileType) -> String {
        switch fileType {
        case .wav, .aiff: "pcm_s16le"
        case .caf: "alac"
        default: "aac"
        }
    }

    public static func resolveAVVideoCodecType(_ name: String) throws -> AVVideoCodecType {
        switch name.lowercased() {
        case "h264", "libx264", "h264_videotoolbox": .h264
        case "hevc", "h265", "libx265", "hevc_videotoolbox": .hevc
        case "prores", "prores_ks", "prores_videotoolbox": .proRes422
        case "prores4444": .proRes4444
        case "mjpeg", "jpeg": .jpeg
        default: throw FFmpegError.unsupportedCodec(name)
        }
    }

    private static func applyAudioDSPInPlace(_ sampleBuffer: CMSampleBuffer, dsp: AudioDSPProcessor) throws {
        try AudioPipeline.withAudioBufferList(of: sampleBuffer) { abl in
            for buf in abl {
                guard let ptr = buf.mData else { continue }
                let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                let floats = ptr.assumingMemoryBound(to: Float.self)
                var arr = Array(UnsafeBufferPointer(start: floats, count: count))
                dsp.process(&arr)
                let copyCount = min(count, arr.count)
                arr.withUnsafeBufferPointer { src in
                    guard let sBase = src.baseAddress else { return }
                    memcpy(ptr, sBase, copyCount * MemoryLayout<Float>.size)
                }
            }
        }
    }

    private static func formatPatternPath(_ pattern: String, index: Int) -> String {
        if let range = pattern.range(of: #"%0?\d*d"#, options: .regularExpression) {
            let token = String(pattern[range])
            let width = Int(token.dropFirst().dropLast()) ?? 0
            let formatted = width > 0 ? String(format: "%0\(width)d", index) : String(index)
            return pattern.replacingCharacters(in: range, with: formatted)
        }
        return pattern
    }

    private static func readExactly(from fd: FileDescriptor, into buffer: inout [UInt8]) throws(FFmpegError) -> Int {
        var total = 0
        let count = buffer.count
        while total < count {
            let chunk: Int
            do {
                chunk = try buffer.withUnsafeMutableBytes { raw in
                    let slice = UnsafeMutableRawBufferPointer(rebasing: raw[total..<count])
                    return try fd.read(into: slice, retryOnInterrupt: true)
                }
            } catch {
                throw .ioError(operation: "read", errno: error as? Errno ?? .ioError)
            }
            if chunk == 0 { break }
            total += chunk
        }
        return total
    }
}
