import AVFoundation
import CoreMedia
import CoreVideo
import Synchronization
import VideoToolbox

public struct VideoSourceInfo: Sendable {
    public let width: Int
    public let height: Int
    public let codec: FourCharCode
    public let nominalFrameRate: Float
    public let frameCount: Int?
    public let duration: CMTime
}

public struct HardwareDecoder: Sendable {
    public let url: URL
    public let outputFormat: GPUPixelFormat
    public let reorderDepth: Int

    public init(url: URL, outputFormat: GPUPixelFormat = .yuv420p10, reorderDepth: Int = 8) {
        self.url = url
        self.outputFormat = outputFormat
        self.reorderDepth = reorderDepth
    }

    public func info() async throws -> VideoSourceInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw GPUError.readerFailed("no video track in \(url.lastPathComponent)")
        }
        let (size, rate, descriptions, duration) = try await track.load(
            .naturalSize, .nominalFrameRate, .formatDescriptions, .timeRange)
        let codec = descriptions.first.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
        let frames = rate > 0 ? Int((duration.duration.seconds * Double(rate)).rounded()) : nil
        return VideoSourceInfo(
            width: Int(size.width), height: Int(size.height), codec: codec, nominalFrameRate: rate,
            frameCount: frames, duration: duration.duration)
    }

    public func frames(context: GPUContext, buffer: Int = 4) -> DecodedFrames {
        DecodedFrames(decoder: self, context: context, buffer: buffer)
    }

    @concurrent
    func run(into channel: BoundedChannel<GPUFrame>, context: GPUContext) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw GPUError.readerFailed("no video track in \(url.lastPathComponent)")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let provider = reader.outputProvider(for: output)
        try reader.start()

        var session: VTDecompressionSession?
        var streamColor: ColorDescription?
        var reorder: [GPUFrame] = []
        let decoded = Mutex<[Result<GPUFrame, GPUError>]>([])
        defer {
            if let session { VTDecompressionSessionInvalidate(session) }
        }

        while let sample = try await provider.next() {
            try Task.checkCancellation()
            let status: OSStatus = sample.withUnsafeSampleBuffer { sampleBuffer in
                guard CMSampleBufferGetNumSamples(sampleBuffer) > 0,
                    let description = CMSampleBufferGetFormatDescription(sampleBuffer)
                else { return noErr }
                if streamColor == nil {
                    streamColor = ColorDescription(formatDescription: description)
                }
                if session == nil {
                    var created: VTDecompressionSession?
                    let attributes: [CFString: Any] = [
                        kCVPixelBufferPixelFormatTypeKey: outputFormat.osType,
                        kCVPixelBufferMetalCompatibilityKey: true,
                        kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
                    ]
                    let specification: [CFString: Any] = [
                        kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true
                    ]
                    let createStatus = VTDecompressionSessionCreate(
                        allocator: nil, formatDescription: description,
                        decoderSpecification: specification as CFDictionary,
                        imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                        decompressionSessionOut: &created)
                    guard createStatus == noErr, let created else { return createStatus }
                    session = created
                }
                guard let session else { return kVTInvalidSessionErr }
                let color = streamColor
                let isHidden = sampleBuffer.sampleAttachments.first?[.doNotDisplay] as? Bool ?? false
                return VTDecompressionSessionDecodeFrame(
                    session, sampleBuffer: sampleBuffer, flags: isHidden ? ._DoNotOutputFrame : [], infoFlagsOut: nil
                ) { status, _, imageBuffer, presentationTime, duration in
                    if isHidden && status == noErr { return }
                    guard status == noErr, let imageBuffer else {
                        decoded.withLock { $0.append(.failure(.decoderFailed("frame", status))) }
                        return
                    }
                    color?.apply(to: imageBuffer)
                    nonisolated(unsafe) let owned = imageBuffer
                    let readOnly = CVReadOnlyPixelBuffer(unsafeBuffer: owned)
                    do {
                        let frame = try GPUFrame(
                            buffer: readOnly, presentationTime: presentationTime, duration: duration, color: color)
                        decoded.withLock { $0.append(.success(frame)) }
                    } catch {
                        decoded.withLock {
                            $0.append(.failure(.decoderFailed("\(error)", kVTVideoDecoderBadDataErr)))
                        }
                    }
                }
            }
            guard status == noErr else { throw GPUError.decoderFailed("decode call", status) }
            for result in decoded.withLock({ results in defer { results = [] }; return results }) {
                reorder.append(try result.get())
                context.telemetry.recordDecodedFrame()
            }
            reorder.sort { $0.presentationTime < $1.presentationTime }
            while reorder.count > reorderDepth {
                await channel.send(reorder.removeFirst())
            }
        }
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        for result in decoded.withLock({ results in defer { results = [] }; return results }) {
            reorder.append(try result.get())
            context.telemetry.recordDecodedFrame()
        }
        reorder.sort { $0.presentationTime < $1.presentationTime }
        for frame in reorder { await channel.send(frame) }
    }
}

public struct DecodedFrames: AsyncSequence, Sendable {
    public typealias Element = GPUFrame
    let decoder: HardwareDecoder
    let context: GPUContext
    let buffer: Int

    public final class AsyncIterator: AsyncIteratorProtocol {
        private let channel: BoundedChannel<GPUFrame>
        private let producer: Task<Void, Never>

        init(decoder: HardwareDecoder, context: GPUContext, buffer: Int) {
            let channel = BoundedChannel<GPUFrame>(capacity: buffer)
            self.channel = channel
            producer = Task {
                do {
                    try await decoder.run(into: channel, context: context)
                    channel.finish()
                } catch {
                    channel.finish(throwing: error)
                }
            }
        }

        deinit {
            producer.cancel()
            channel.finish(throwing: CancellationError())
        }

        public func next() async throws -> GPUFrame? {
            try await channel.receive()
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(decoder: decoder, context: context, buffer: buffer)
    }
}
