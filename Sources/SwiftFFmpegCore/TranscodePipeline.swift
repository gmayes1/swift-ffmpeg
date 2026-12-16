import Accelerate
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import System
import UniformTypeIdentifiers
import VideoToolbox

public enum TranscodePipeline {
    public static func run(job: TranscodeJob) async throws {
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

        // 4. Container -> Rawvideo
        if outExt == "rawvideo" {
            try await decodeContainerToRawVideo(job: job)
            return
        }

        // 5. Image output (png, jpg, jpeg, tiff, heic, image2)
        if ["png", "jpg", "jpeg", "tiff", "tif", "heic", "image2"].contains(outExt) {
            try await exportImages(job: job, formatExtension: outExt)
            return
        }

        // 6. Rawvideo -> Container
        if job.inputFormat == "rawvideo" {
            try await encodeRawVideoToContainer(job: job)
            return
        }

        // 7. Pure passthrough remux check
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

        // 8. Full Container-to-Container Transcode (macOS 26/27 AVAssetReader.outputProvider + AVAssetWriter.inputPixelBufferReceiver)
        try await transcodeContainer(job: job)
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
                    volumeGain: Float,
                    maxFrames: Int?
                )
            }

            var configs: [TrackTaskConfig] = []

            for track in selectedTracks {
                let (descriptions, naturalSize, nominalFPS, preferredTransform) = try await track.load(
                    .formatDescriptions,
                    .naturalSize,
                    .nominalFrameRate,
                    .preferredTransform
                )

                if track.mediaType == .video {
                    let codecPref = job.videoCodec ?? defaultVideoCodec(for: fileType)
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

                        let pbAttrs = CVPixelBufferCreationAttributes(
                            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                            size: CVImageSize(width: outDims.width, height: outDims.height),
                            compatibility: [.metalTexture]
                        )
                        let pbReceiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: pbAttrs)
                        let targetFPS = job.outputFrameRate ?? filterProcessor.targetFPS(
                            defaultFPS: nominalFPS > 0 ? nil : nil
                        )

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
                    var volumeGain: Float = 1.0
                    var filterSampleRate = job.sampleRate
                    var filterChannels = job.channels

                    for f in audioFilters {
                        switch f {
                        case .anull: break
                        case let .volume(g): volumeGain *= g
                        case let .aresample(sr): filterSampleRate = filterSampleRate ?? sr
                        case let .aformat(_, sr, ch):
                            if let sr { filterSampleRate = filterSampleRate ?? sr }
                            if let ch { filterChannels = filterChannels ?? ch }
                        }
                    }

                    let isPassthrough = codecPref == "copy"
                        && abs(volumeGain - 1.0) < 1e-6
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
                        let asbd = descriptions.first
                            .flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?
                            .pointee
                        let outRate = filterSampleRate ?? Int(asbd?.mSampleRate ?? 48_000)
                        let outChannels = filterChannels ?? Int(asbd?.mChannelsPerFrame ?? 2)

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
                            volumeGain: volumeGain,
                            maxFrames: job.maxAudioFrames
                        ))
                    }
                }
            }

            try reader.start()
            try writer.start()
            let startTime = job.startTimeSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .zero
            writer.startSession(atSourceTime: startTime)

            try await withThrowingTaskGroup(of: Void.self) { group in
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

                            while let sample = try await provider.next() {
                                if let maxFrames, frameCount >= maxFrames { break }
                                let pts = sample.presentationTimeStamp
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
                                    let ciImage = videoSample.content.withUnsafeBuffer { processor.apply(to: $0) }
                                    var mutablePB: CVMutablePixelBuffer
                                    if let pool = receiver.pixelBufferPool {
                                        mutablePB = try pool.makeMutablePixelBuffer()
                                    } else {
                                        let fallbackAttrs = CVPixelBufferCreationAttributes(
                                            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                                            size: CVImageSize(width: outDims.width, height: outDims.height),
                                            compatibility: [.metalTexture]
                                        )
                                        mutablePB = try CVMutablePixelBuffer(fallbackAttrs)
                                    }
                                    mutablePB.withUnsafeBuffer { rawOut in
                                        processor.render(ciImage, into: rawOut)
                                    }
                                    readOnlyBuffer = CVReadOnlyPixelBuffer(mutablePB)
                                }

                                try await receiver.append(readOnlyBuffer, with: pts)
                                frameCount += 1
                            }
                            receiver.finish()

                        case let .audioTranscode(providerBox, receiverBox, volumeGain, maxFrames):
                            let provider = providerBox.value
                            let receiver = receiverBox.value
                            var count = 0
                            while let sample = try await provider.next() {
                                if let maxFrames, count >= maxFrames { break }
                                if abs(volumeGain - 1.0) > 1e-6 {
                                    sample.withUnsafeSampleBuffer { cmBuf in
                                        scaleAudioSampleBufferInPlace(cmBuf, gain: volumeGain)
                                    }
                                }
                                try await receiver.append(sample)
                                count += 1
                            }
                            receiver.finish()
                        }
                    }
                }
                try await group.waitForAll()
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

        var filteredPB: CVPixelBuffer?
        if !processor.isIdentity {
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                outDims.width,
                outDims.height,
                kCVPixelFormatType_32BGRA,
                nil,
                &filteredPB
            )
        }

        var bgraBytes = [UInt8](repeating: 0, count: outDims.width * outDims.height * 4)
        var outBytes = [UInt8](repeating: 0, count: outFormat.frameByteCount(width: outDims.width, height: outDims.height))
        var count = 0

        while let sample = try await provider.next() {
            if let limit = job.maxVideoFrames, count >= limit { break }
            try sample.withUnsafeSampleBuffer { cmBuf in
                guard let imageBuffer = CMSampleBufferGetImageBuffer(cmBuf) else { return }
                let sourcePB: CVPixelBuffer
                if processor.isIdentity {
                    sourcePB = imageBuffer
                } else if let dest = filteredPB {
                    let img = processor.apply(to: imageBuffer)
                    processor.render(img, into: dest)
                    sourcePB = dest
                } else {
                    sourcePB = imageBuffer
                }

                CVPixelBufferLockBaseAddress(sourcePB, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(sourcePB, .readOnly) }
                guard let base = CVPixelBufferGetBaseAddress(sourcePB) else { return }
                let bytesPerRow = CVPixelBufferGetBytesPerRow(sourcePB)
                let rowBytes = outDims.width * 4

                bgraBytes.withUnsafeMutableBytes { dstRaw in
                    guard let dstBase = dstRaw.baseAddress else { return }
                    for y in 0..<outDims.height {
                        memcpy(dstBase.advanced(by: y * rowBytes), base.advanced(by: y * bytesPerRow), rowBytes)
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
        let avCodec = try resolveAVVideoCodecType(job.videoCodec ?? defaultVideoCodec(for: fileType))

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

            let pbAttrs = CVPixelBufferCreationAttributes(
                pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                size: CVImageSize(width: outDims.width, height: outDims.height),
                compatibility: [.metalTexture]
            )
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

                let inAttrs = CVPixelBufferCreationAttributes(
                    pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                    size: CVImageSize(width: inDims.width, height: inDims.height),
                    compatibility: [.metalTexture]
                )
                var mutableInput = try CVMutablePixelBuffer(inAttrs)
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

                let readOnlyPB: CVReadOnlyPixelBuffer
                if processor.isIdentity {
                    readOnlyPB = CVReadOnlyPixelBuffer(mutableInput)
                } else {
                    let img = mutableInput.withUnsafeBuffer { processor.apply(to: $0) }
                    guard let pool = receiver.pixelBufferPool else {
                        throw FFmpegError.mediaFailure("Missing pixelBufferPool from AVAssetWriter.")
                    }
                    let mutablePB = try pool.makeMutablePixelBuffer()
                    mutablePB.withUnsafeBuffer { destRaw in
                        processor.render(img, into: destRaw)
                    }
                    readOnlyPB = CVReadOnlyPixelBuffer(mutablePB)
                }

                let pts = CMTime(value: Int64(frameIndex) * stepValue, timescale: timescale)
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

    // MARK: - Image Export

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
        let maxFrames = job.maxVideoFrames ?? (isSequence ? Int.max : 1)
        let ciContext = processor.context
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        var frameIndex = 1
        while let sample = try await provider.next() {
            if frameIndex > maxFrames { break }
            let renderedData: Data? = sample.withUnsafeSampleBuffer { cmBuf in
                guard let pb = CMSampleBufferGetImageBuffer(cmBuf) else { return nil }
                let img = processor.apply(to: pb)
                let ext = isSequence
                    ? URL(filePath: job.outputPath).pathExtension.lowercased()
                    : formatExtension
                switch ext {
                case "png":
                    return ciContext.pngRepresentation(of: img, format: .RGBA8, colorSpace: colorSpace)
                case "jpg", "jpeg":
                    return ciContext.jpegRepresentation(of: img, colorSpace: colorSpace)
                case "tiff", "tif":
                    return ciContext.tiffRepresentation(of: img, format: .RGBA8, colorSpace: colorSpace)
                case "heic":
                    return ciContext.heifRepresentation(of: img, format: .RGBA8, colorSpace: colorSpace)
                default:
                    return ciContext.pngRepresentation(of: img, format: .RGBA8, colorSpace: colorSpace)
                }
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
        try await withThrowingTaskGroup(of: Void.self) { group in
            for providerBox in providers {
                group.addTask {
                    while let _ = try await providerBox.value.next() {}
                }
            }
            try await group.waitForAll()
        }
    }

    // MARK: - Helpers

    private static func defaultVideoCodec(for fileType: AVFileType) -> String {
        switch fileType {
        case .mov: "h264"
        default: "h264"
        }
    }

    private static func defaultAudioCodec(for fileType: AVFileType) -> String {
        switch fileType {
        case .wav, .aiff: "pcm_s16le"
        case .caf: "alac"
        default: "aac"
        }
    }

    private static func resolveAVVideoCodecType(_ name: String) throws(FFmpegError) -> AVVideoCodecType {
        switch name.lowercased() {
        case "h264", "libx264", "h264_videotoolbox": .h264
        case "hevc", "h265", "libx265", "hevc_videotoolbox": .hevc
        case "prores", "prores_ks", "prores_videotoolbox": .proRes422
        case "prores4444": .proRes4444
        case "mjpeg", "jpeg": .jpeg
        default: throw .unsupportedCodec(name)
        }
    }

    private static func scaleAudioSampleBufferInPlace(_ sampleBuffer: CMSampleBuffer, gain: Float) {
        var blockBuffer: CMBlockBuffer?
        var sizeNeeded = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &sizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeNeeded > 0 else { return }
        let mem = UnsafeMutableRawPointer.allocate(byteCount: sizeNeeded, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { mem.deallocate() }
        let ablPtr = mem.bindMemory(to: AudioBufferList.self, capacity: 1)
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: sizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }
        let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
        var g = gain
        for buf in abl {
            guard let ptr = buf.mData else { continue }
            let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let floats = ptr.assumingMemoryBound(to: Float.self)
            vDSP_vsmul(floats, 1, &g, floats, 1, vDSP_Length(count))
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
