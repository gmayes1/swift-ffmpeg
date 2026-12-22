import AVFoundation
import CoreMedia
import CoreVideo
import os
import VideoToolbox

public struct EncoderSettings: Sendable, Hashable {
    public enum Codec: Sendable, Hashable {
        case hevc
        case h264
        case proRes422HQ
        case proRes4444

        var codecType: CMVideoCodecType {
            switch self {
            case .hevc: kCMVideoCodecType_HEVC
            case .h264: kCMVideoCodecType_H264
            case .proRes422HQ: kCMVideoCodecType_AppleProRes422HQ
            case .proRes4444: kCMVideoCodecType_AppleProRes4444
            }
        }

        var isProRes: Bool { self == .proRes422HQ || self == .proRes4444 }
    }

    public enum RateControl: Sendable, Hashable {
        case averageBitRate(Int)
        case constantQuality(Float)
    }

    public var codec: Codec
    public var rateControl: RateControl
    public var keyFrameInterval: Double
    public var allowFrameReordering: Bool
    public var prioritizeSpeed: Bool

    public init(
        codec: Codec = .hevc, rateControl: RateControl = .constantQuality(0.65), keyFrameInterval: Double = 2,
        allowFrameReordering: Bool = true, prioritizeSpeed: Bool = false
    ) {
        self.codec = codec
        self.rateControl = rateControl
        self.keyFrameInterval = keyFrameInterval
        self.allowFrameReordering = allowFrameReordering
        self.prioritizeSpeed = prioritizeSpeed
    }
}

public actor HardwareEncoder {
    public nonisolated let outputURL: URL
    public nonisolated let settings: EncoderSettings
    private let session: VTCompressionSession
    private let channel = BoundedChannel<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>(capacity: 16)
    private let writerTask: Task<Void, any Error>
    private let telemetry: GPUTelemetry
    private let failure = OSAllocatedUnfairLock<GPUError?>(initialState: nil)
    private var isClosed = false
    private let firstPresentationTime = OSAllocatedUnfairLock<CMTime?>(initialState: nil)

    public init(
        outputURL: URL, width: Int, height: Int, color: ColorDescription, bitDepth: Int,
        settings: EncoderSettings = EncoderSettings(), copyingAudioFrom audioSource: URL? = nil,
        context: GPUContext
    ) throws {
        self.outputURL = outputURL
        self.settings = settings
        self.telemetry = context.telemetry
        var created: VTCompressionSession?
        let specification: [CFString: Any] = [
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
        ]
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: settings.codec.codecType,
            encoderSpecification: specification as CFDictionary, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { throw GPUError.encoderFailed("create session", status) }
        session = created

        var properties: [CFString: Any] = [kVTCompressionPropertyKey_RealTime: false]
        if let primaries = color.primariesKey { properties[kVTCompressionPropertyKey_ColorPrimaries] = primaries }
        if let transfer = color.transferKey { properties[kVTCompressionPropertyKey_TransferFunction] = transfer }
        if let matrix = color.matrixKey { properties[kVTCompressionPropertyKey_YCbCrMatrix] = matrix }
        if !settings.codec.isProRes {
            properties[kVTCompressionPropertyKey_AllowFrameReordering] = settings.allowFrameReordering
            properties[kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration] = settings.keyFrameInterval
            properties[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality] = settings.prioritizeSpeed
            switch settings.rateControl {
            case .averageBitRate(let bitRate):
                properties[kVTCompressionPropertyKey_AverageBitRate] = bitRate
            case .constantQuality(let quality):
                properties[kVTCompressionPropertyKey_Quality] = quality
            }
        }
        if settings.codec == .hevc {
            properties[kVTCompressionPropertyKey_ProfileLevel] =
                bitDepth > 8 ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
        }
        if settings.codec == .h264 {
            properties[kVTCompressionPropertyKey_ProfileLevel] = kVTProfileLevel_H264_High_AutoLevel
        }
        if let mastering = color.masteringDisplayColorVolume {
            properties[kVTCompressionPropertyKey_MasteringDisplayColorVolume] = mastering
        }
        if let light = color.contentLightLevel {
            properties[kVTCompressionPropertyKey_ContentLightLevelInfo] = light
        }
        for (key, value) in properties {
            let setStatus = VTSessionSetProperty(created, key: key, value: value as CFTypeRef)
            guard setStatus == noErr else {
                VTCompressionSessionInvalidate(created)
                throw GPUError.encoderFailed("set \(key)", setStatus)
            }
        }
        VTCompressionSessionPrepareToEncodeFrames(created)

        let channel = self.channel
        let firstPresentationTime = self.firstPresentationTime
        let failure = self.failure
        let fileType: AVFileType = outputURL.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
        writerTask = Task {
            do {
                try await Self.write(
                    channel: channel, to: outputURL, fileType: fileType, sessionStart: firstPresentationTime,
                    audioSource: audioSource)
            } catch {
                let reported = error as? GPUError ?? .writerFailed("\(error)")
                failure.withLock { $0 = $0 ?? reported }
                channel.finish(throwing: error)
                throw error
            }
        }
    }

    public func encode(_ frame: GPUFrame) async throws {
        guard !isClosed else { throw GPUError.encoderFailed("encoder already closed", kVTInvalidSessionErr) }
        if let error = failure.withLock({ $0 }) { throw error }
        firstPresentationTime.withLock { $0 = $0 ?? frame.presentationTime }
        let telemetry = self.telemetry
        let channel = self.channel
        let failure = self.failure
        let status = frame.buffer.withUnsafeBuffer { pixelBuffer in
            VTCompressionSessionEncodeFrame(
                session, imageBuffer: pixelBuffer, presentationTimeStamp: frame.presentationTime,
                duration: frame.duration, frameProperties: nil, infoFlagsOut: nil
            ) { status, _, sampleBuffer in
                guard status == noErr else {
                    failure.withLock { $0 = $0 ?? .encoderFailed("frame", status) }
                    return
                }
                guard let sampleBuffer else { return }
                telemetry.recordEncodedFrame()
                nonisolated(unsafe) let owned = sampleBuffer
                channel.sendWithoutWaiting(CMReadySampleBuffer(unsafeBuffer: owned))
            }
        }
        guard status == noErr else { throw GPUError.encoderFailed("encode call", status) }
    }

    public func finish() async throws {
        guard !isClosed else { throw GPUError.encoderFailed("encoder already closed", kVTInvalidSessionErr) }
        isClosed = true
        let status = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        if let error = failure.withLock({ $0 }) {
            channel.finish(throwing: error)
            _ = try? await writerTask.value
            throw error
        }
        guard status == noErr else {
            channel.finish(throwing: GPUError.encoderFailed("complete frames", status))
            _ = try? await writerTask.value
            throw GPUError.encoderFailed("complete frames", status)
        }
        channel.finish()
        try await writerTask.value
    }

    public func cancel() async {
        guard !isClosed else { return }
        isClosed = true
        VTCompressionSessionInvalidate(session)
        channel.finish(throwing: CancellationError())
        _ = try? await writerTask.value
        try? FileManager.default.removeItem(at: outputURL)
    }

    @concurrent
    private static func write(
        channel: BoundedChannel<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>, to url: URL,
        fileType: AVFileType, sessionStart: OSAllocatedUnfairLock<CMTime?>, audioSource: URL?
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        guard let first = try await channel.receive() else {
            throw GPUError.writerFailed("encoder produced no samples")
        }
        let audio: AudioPassthrough? = if let audioSource { try await AudioPassthrough(url: audioSource) } else { nil }
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        do {
            let input = AVAssetWriterInput(
                mediaType: .video, outputSettings: nil, sourceFormatHint: first.formatDescription)
            guard writer.canAdd(input) else { throw GPUError.writerFailed("cannot add video input") }
            let video = TrackWriter(writer.inputReceiver(for: input))
            var audioCopies: [(id: CMPersistentTrackID, writer: TrackWriter)] = []
            for track in audio?.tracks ?? [] {
                guard let input = audio?.makeInput(for: track), writer.canAdd(input) else {
                    throw GPUError.writerFailed(
                        "\(fileType.rawValue) cannot hold this audio format without re-encoding")
                }
                audioCopies.append((track.id, TrackWriter(writer.inputReceiver(for: input))))
            }
            if let timescale = audio?.timescale { writer.movieTimeScale = timescale }
            try writer.start()
            let videoStart = sessionStart.withLock { $0 } ?? first.presentationTimeStamp
            writer.startSession(atSourceTime: min(videoStart, audio?.earliestStart ?? videoStart))
            try await withThrowingTaskGroup(of: Void.self) { group in
                if let asset = audio?.asset {
                    for copy in audioCopies {
                        group.addTask {
                            do {
                                try await copy.writer.copyTrack(copy.id, of: asset)
                            } catch {
                                channel.finish(throwing: error)
                                throw error
                            }
                        }
                    }
                }
                group.addTask { try await video.write(first, then: channel) }
                try await group.waitForAll()
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw GPUError.writerFailed(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)")
        }
    }
}
