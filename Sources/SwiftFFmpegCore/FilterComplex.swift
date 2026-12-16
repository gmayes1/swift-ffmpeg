import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import System

public enum FilterComplexOp: Sendable {
    case overlay(x: Int, y: Int)
    case hstack(inputs: Int)
    case vstack(inputs: Int)
    case concat(inputs: Int, hasVideo: Bool, hasAudio: Bool)
    case amix(inputs: Int)

    public static func parse(_ graph: String) throws -> FilterComplexOp {
        // Strip optional [0:v][1:v] pad labels and trailing [out] label
        var body = graph.trimmingCharacters(in: .whitespaces)
        while body.hasPrefix("["), let close = body.firstIndex(of: "]") {
            body = String(body[body.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        }
        if let open = body.lastIndex(of: "["), body.hasSuffix("]") {
            body = String(body[..<open]).trimmingCharacters(in: .whitespaces)
        }

        let parts = body.split(separator: "=", maxSplits: 1)
        let name = String(parts[0]).lowercased()
        let argStr = parts.count > 1 ? String(parts[1]) : ""

        var kv: [String: String] = [:]
        for item in argStr.split(separator: ":") {
            let pair = item.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { kv[pair[0].lowercased()] = String(pair[1]) }
        }

        switch name {
        case "overlay":
            let positional = argStr.split(separator: ":").map(String.init)
            let x = kv["x"].flatMap(Int.init) ?? (positional.count > 0 ? Int(positional[0]) : nil) ?? 0
            let y = kv["y"].flatMap(Int.init) ?? (positional.count > 1 ? Int(positional[1]) : nil) ?? 0
            return .overlay(x: x, y: y)
        case "hstack":
            let n = kv["inputs"].flatMap(Int.init) ?? 2
            return .hstack(inputs: max(2, n))
        case "vstack":
            let n = kv["inputs"].flatMap(Int.init) ?? 2
            return .vstack(inputs: max(2, n))
        case "concat":
            let n = kv["n"].flatMap(Int.init) ?? 2
            let v = (kv["v"].flatMap(Int.init) ?? 1) > 0
            let a = (kv["a"].flatMap(Int.init) ?? 0) > 0
            return .concat(inputs: max(2, n), hasVideo: v, hasAudio: a)
        case "amix":
            let n = kv["inputs"].flatMap(Int.init) ?? 2
            return .amix(inputs: max(2, n))
        default:
            throw FFmpegError.unsupportedFilter("filter_complex '\(name)'")
        }
    }
}

public enum FilterComplexPipeline {
    public static func run(job: TranscodeJob) async throws {
        guard let graph = job.filterComplex else {
            throw FFmpegError.invalidArguments("Missing -filter_complex expression")
        }
        let op = try FilterComplexOp.parse(graph)

        switch op {
        case let .overlay(x, y):
            try await runOverlay(job: job, x: x, y: y)
        case let .hstack(count):
            try await runStack(job: job, count: count, horizontal: true)
        case let .vstack(count):
            try await runStack(job: job, count: count, horizontal: false)
        case let .concat(count, hasVideo, hasAudio):
            try await runConcat(job: job, count: count, hasVideo: hasVideo, hasAudio: hasAudio)
        case let .amix(count):
            try await runAmix(job: job, count: count)
        }
    }

    // MARK: - Video Frame Helpers (works for lavfi, image files, and container assets)

    private struct LoadedVideoFrames {
        let frames: [vImage.PixelBuffer<vImage.Interleaved8x4>]
        let fps: Double
        let width: Int
        let height: Int
    }

    private static func loadBGRAFrames(for input: InputSpec, maxFrames: Int?) async throws -> LoadedVideoFrames {
        if input.format == "lavfi" {
            let src = try LavfiSourceKind.parse(input.path)
            guard case let .testsrc(dims, fps, dur) = src else {
                switch src {
                case let .rgbtestsrc(dims, fps, dur), let .color(_, dims, fps, dur):
                    return renderLavfiFrames(src: src, dims: dims, fps: fps, dur: dur, maxFrames: maxFrames)
                default:
                    throw FFmpegError.mediaFailure("lavfi source '\(input.path)' is not a video source.")
                }
            }
            return renderLavfiFrames(src: src, dims: dims, fps: fps, dur: dur, maxFrames: maxFrames)
        }

        let ext = URL(filePath: input.path).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "bmp", "ppm", "pgm", "pam", "gif", "tiff", "tif", "heic"].contains(ext) {
            let frames = try ImageFormatPipeline.decodeImageFramesBGRA(url: URL(filePath: input.path))
            let fps = input.frameRate ?? 25.0
            let first = frames.first ?? vImage.PixelBuffer<vImage.Interleaved8x4>(width: 2, height: 2)
            return LoadedVideoFrames(frames: frames, fps: fps, width: first.width, height: first.height)
        }

        let asset = AVURLAsset(url: RemuxPipeline.makeAssetURL(from: input.path))
        let tracks = try await asset.load(.tracks)
        guard let vTrack = tracks.first(where: { $0.mediaType == .video }) else {
            throw FFmpegError.noMatchingStream("0:v:0")
        }
        let (naturalSize, nominalFPS) = try await vTrack.load(.naturalSize, .nominalFrameRate)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()

        var frames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        let processor = VideoFilterProcessor(filters: [])
        while let sample = try await provider.next() {
            if let maxFrames, frames.count >= maxFrames { break }
            sample.withUnsafeSampleBuffer { cmBuf in
                guard let pb = CMSampleBufferGetImageBuffer(cmBuf) else { return }
                frames.append(processor.processBGRA(pb))
            }
        }
        return LoadedVideoFrames(
            frames: frames,
            fps: input.frameRate ?? (nominalFPS > 0 ? Double(nominalFPS) : 30.0),
            width: max(1, Int(naturalSize.width.rounded())),
            height: max(1, Int(naturalSize.height.rounded()))
        )
    }

    private static func renderLavfiFrames(
        src: LavfiSourceKind,
        dims: VideoDimensions,
        fps: Double,
        dur: Double,
        maxFrames: Int?
    ) -> LoadedVideoFrames {
        let total = min(maxFrames ?? Int.max, max(1, Int((fps * dur).rounded())))
        var frames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        frames.reserveCapacity(total)
        var rgbaBytes = [UInt8]()
        for idx in 0..<total {
            LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: idx, into: &rgbaBytes)
            let bgra = vImage.PixelBuffer<vImage.Interleaved8x4>(width: dims.width, height: dims.height)
            rgbaBytes.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress else { return }
                let rgbaView = vImage.PixelBuffer<vImage.Interleaved8x4>(
                    data: UnsafeMutableRawPointer(mutating: ptr),
                    width: dims.width,
                    height: dims.height,
                    byteCountPerRow: dims.width * 4,
                    pixelFormat: vImage.Interleaved8x4.self
                )
                rgbaView.permuteChannels(to: (2, 1, 0, 3), destination: bgra)
            }
            frames.append(bgra)
        }
        return LoadedVideoFrames(frames: frames, fps: fps, width: dims.width, height: dims.height)
    }

    private static func writeCompositeVideo(
        frames: [vImage.PixelBuffer<vImage.Interleaved8x4>],
        fps: Double,
        job: TranscodeJob
    ) async throws {
        guard let first = frames.first else {
            throw FFmpegError.mediaFailure("No video frames produced by -filter_complex.")
        }
        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()
        let extraFilters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: extraFilters, explicitOutputSize: job.outputDimensions)

        if ["png", "jpg", "jpeg", "bmp", "ppm", "pgm", "pam", "gif", "tiff", "tif", "heic"].contains(outExt) {
            if outExt == "gif" && frames.count > 1 && !job.outputPath.contains("%") {
                let processed = frames.enumerated().map { idx, f in
                    processor.processBuffer(f, timeSeconds: Double(idx) / fps)
                }
                let data = try ImageFormatPipeline.encodeAnimatedGIF(framesBGRA: processed, fps: fps)
                try data.write(to: URL(filePath: job.outputPath), options: .atomic)
                return
            }
            let processed = processor.processBuffer(first, timeSeconds: 0)
            let data = try processor.encodeImage(from: processed, formatExtension: outExt)
            try data.write(to: URL(filePath: job.outputPath), options: .atomic)
            return
        }

        if outExt == "rawvideo" {
            let outFormat = job.outputPixelFormat ?? .rgba
            let outDims = try VideoDimensions(width: first.width, height: first.height)
            let targetDims = processor.outputDimensions(for: outDims)
            let fd = try openOutputFile(path: job.outputPath, overwrite: job.overwriteExisting)
            defer { if job.outputPath != "-" && job.outputPath != "pipe:1" { try? fd.close() } }

            var bgraBytes = [UInt8](repeating: 0, count: targetDims.width * targetDims.height * 4)
            var outBytes = [UInt8](repeating: 0, count: outFormat.frameByteCount(width: targetDims.width, height: targetDims.height))
            for (idx, f) in frames.enumerated() {
                if let maxF = job.maxVideoFrames, idx >= maxF { break }
                let processed = processor.processBuffer(f, timeSeconds: Double(idx) / fps)
                copyBGRAPixelBuffer(processed, into: &bgraBytes, width: targetDims.width, height: targetDims.height)
                try RawPixelPipeline.convertFrame(
                    src: bgraBytes.span, srcFormat: .bgra, srcDims: targetDims,
                    dst: &outBytes, dstFormat: outFormat, dstDims: targetDims
                )
                try RawPixelPipeline.writeAll(outBytes.span.bytes, to: fd)
            }
            return
        }

        let destination = URL(filePath: job.outputPath)
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        let outDims = processor.outputDimensions(for: try VideoDimensions(width: first.width, height: first.height))
        let avCodec = try TranscodePipeline.resolveAVVideoCodecType(job.videoCodec ?? "h264")

        try await RemuxPipeline.stageAndPublish(to: destination, overwrite: job.overwriteExisting ?? false) { staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            var settings: [String: any Sendable] = [
                AVVideoCodecKey: avCodec,
                AVVideoWidthKey: outDims.width,
                AVVideoHeightKey: outDims.height,
            ]
            if let bps = job.videoBitrate {
                settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: bps]
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            let attrs = TranscodePipeline.makePixelBufferAttributes(width: outDims.width, height: outDims.height)
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attrs)
            try writer.start()
            writer.startSession(atSourceTime: .zero)

            let timescale: Int32 = 60_000
            let step = Int64((Double(timescale) / fps).rounded())
            for (idx, f) in frames.enumerated() {
                if let maxF = job.maxVideoFrames, idx >= maxF { break }
                let processed = processor.processBuffer(f, timeSeconds: Double(idx) / fps)
                let mutablePB = try TranscodePipeline.makeMutablePixelBuffer(width: outDims.width, height: outDims.height)
                mutablePB.withUnsafeBuffer { dstBuf in
                    processor.render(processed, into: dstBuf)
                }
                let ro = CVReadOnlyPixelBuffer(mutablePB)
                try await receiver.append(ro, with: CMTime(value: Int64(idx) * step, timescale: timescale))
            }
            receiver.finish()
            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed in filter_complex.")
            }
        }
    }

    // MARK: - Filter Implementations

    private static func runOverlay(job: TranscodeJob, x: Int, y: Int) async throws {
        guard job.inputs.count >= 2 else {
            throw FFmpegError.invalidArguments("overlay requires at least 2 inputs")
        }
        let baseStream = try await loadBGRAFrames(for: job.inputs[0], maxFrames: job.maxVideoFrames)
        let topStream = try await loadBGRAFrames(for: job.inputs[1], maxFrames: job.maxVideoFrames)
        guard !baseStream.frames.isEmpty, !topStream.frames.isEmpty else {
            throw FFmpegError.mediaFailure("overlay received empty video stream.")
        }

        var composed: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        composed.reserveCapacity(baseStream.frames.count)
        for (idx, baseFrame) in baseStream.frames.enumerated() {
            let topFrame = topStream.frames[min(idx, topStream.frames.count - 1)]
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: baseFrame.width, height: baseFrame.height)
            baseFrame.copy(to: dest)

            dest.withUnsafeVImageBuffer { dstBuf in
                topFrame.withUnsafeVImageBuffer { topBuf in
                    guard let dBase = dstBuf.data, let tBase = topBuf.data else { return }
                    for row in 0..<topFrame.height {
                        let dy = y + row
                        if dy < 0 || dy >= baseFrame.height { continue }
                        for col in 0..<topFrame.width {
                            let dx = x + col
                            if dx < 0 || dx >= baseFrame.width { continue }
                            let tOff = row * topBuf.rowBytes + col * 4
                            let dOff = dy * dstBuf.rowBytes + dx * 4
                            let ta = Int(tBase.load(fromByteOffset: tOff + 3, as: UInt8.self))
                            if ta == 255 {
                                dBase.storeBytes(of: tBase.load(fromByteOffset: tOff + 0, as: UInt8.self), toByteOffset: dOff + 0, as: UInt8.self)
                                dBase.storeBytes(of: tBase.load(fromByteOffset: tOff + 1, as: UInt8.self), toByteOffset: dOff + 1, as: UInt8.self)
                                dBase.storeBytes(of: tBase.load(fromByteOffset: tOff + 2, as: UInt8.self), toByteOffset: dOff + 2, as: UInt8.self)
                                dBase.storeBytes(of: 255, toByteOffset: dOff + 3, as: UInt8.self)
                            } else if ta > 0 {
                                let inv = 255 - ta
                                for c in 0..<3 {
                                    let fg = Int(tBase.load(fromByteOffset: tOff + c, as: UInt8.self))
                                    let bg = Int(dBase.load(fromByteOffset: dOff + c, as: UInt8.self))
                                    dBase.storeBytes(of: UInt8((fg * ta + bg * inv) / 255), toByteOffset: dOff + c, as: UInt8.self)
                                }
                                dBase.storeBytes(of: 255, toByteOffset: dOff + 3, as: UInt8.self)
                            }
                        }
                    }
                }
            }
            composed.append(dest)
        }
        try await writeCompositeVideo(frames: composed, fps: job.outputFrameRate ?? baseStream.fps, job: job)
    }

    private static func runStack(job: TranscodeJob, count: Int, horizontal: Bool) async throws {
        guard job.inputs.count >= count else {
            throw FFmpegError.invalidArguments("\(horizontal ? "hstack" : "vstack") requires \(count) inputs")
        }
        var streams: [LoadedVideoFrames] = []
        for i in 0..<count {
            streams.append(try await loadBGRAFrames(for: job.inputs[i], maxFrames: job.maxVideoFrames))
        }
        let minFrames = streams.map(\.frames.count).min() ?? 0
        guard minFrames > 0 else { throw FFmpegError.mediaFailure("Stack input has 0 frames.") }

        let totalW = horizontal ? streams.reduce(0) { $0 + $1.width } : streams[0].width
        let totalH = horizontal ? streams[0].height : streams.reduce(0) { $0 + $1.height }

        var composed: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        composed.reserveCapacity(minFrames)

        for frameIdx in 0..<minFrames {
            let dest = vImage.PixelBuffer<vImage.Interleaved8x4>(width: totalW, height: totalH)
            dest.withUnsafeVImageBuffer { dstBuf in
                guard let dBase = dstBuf.data else { return }
                var cursorX = 0
                var cursorY = 0
                for s in streams {
                    let src = s.frames[frameIdx]
                    src.withUnsafeVImageBuffer { srcBuf in
                        guard let sBase = srcBuf.data else { return }
                        let copyW = min(src.width, totalW - cursorX) * 4
                        let copyH = min(src.height, totalH - cursorY)
                        for row in 0..<copyH {
                            memcpy(
                                dBase.advanced(by: (cursorY + row) * dstBuf.rowBytes + cursorX * 4),
                                sBase.advanced(by: row * srcBuf.rowBytes),
                                copyW
                            )
                        }
                    }
                    if horizontal { cursorX += src.width } else { cursorY += src.height }
                }
            }
            composed.append(dest)
        }
        try await writeCompositeVideo(frames: composed, fps: job.outputFrameRate ?? streams[0].fps, job: job)
    }

    private static func runConcat(job: TranscodeJob, count: Int, hasVideo: Bool, hasAudio: Bool) async throws {
        guard job.inputs.count >= count else {
            throw FFmpegError.invalidArguments("concat requires \(count) inputs")
        }

        // Fast AVMutableComposition path when concatenating container files
        let allContainers = job.inputs.prefix(count).allSatisfy { input in
            input.format == nil && !["png", "jpg", "jpeg", "gif", "bmp", "ppm"].contains(URL(filePath: input.path).pathExtension.lowercased())
        }
        if allContainers {
            let composition = AVMutableComposition()
            let compVideo = hasVideo ? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
            let compAudio = hasAudio ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) : nil

            var cursor = CMTime.zero
            for i in 0..<count {
                let asset = AVURLAsset(url: RemuxPipeline.makeAssetURL(from: job.inputs[i].path))
                let (tracks, dur) = try await asset.load(.tracks, .duration)
                let range = CMTimeRange(start: .zero, duration: dur)
                if let compVideo, let vt = tracks.first(where: { $0.mediaType == .video }) {
                    try compVideo.insertTimeRange(range, of: vt, at: cursor)
                }
                if let compAudio, let at = tracks.first(where: { $0.mediaType == .audio }) {
                    try compAudio.insertTimeRange(range, of: at, at: cursor)
                }
                cursor = cursor + dur
            }

            let destination = URL(filePath: job.outputPath)
            let fileType = try RemuxPipeline.resolveFileType(extensionName: job.outputFormat ?? destination.pathExtension)
            try await RemuxPipeline.stageAndPublish(to: destination, overwrite: job.overwriteExisting ?? false) { staged in
                guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
                      session.supportedFileTypes.contains(fileType) else {
                    throw FFmpegError.mediaFailure("AVAssetExportSession cannot export concatenated composition to \(fileType.rawValue).")
                }
                try await session.export(to: staged, as: fileType)
            }
            return
        }

        var allFrames: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
        var firstFPS = 25.0
        for i in 0..<count {
            let loaded = try await loadBGRAFrames(for: job.inputs[i], maxFrames: job.maxVideoFrames)
            if i == 0 { firstFPS = loaded.fps }
            allFrames.append(contentsOf: loaded.frames)
        }
        try await writeCompositeVideo(frames: allFrames, fps: job.outputFrameRate ?? firstFPS, job: job)
    }

    private static func runAmix(job: TranscodeJob, count: Int) async throws {
        guard job.inputs.count >= count else {
            throw FFmpegError.invalidArguments("amix requires \(count) inputs")
        }
        let targetRate = job.sampleRate ?? 48_000
        let targetChannels = job.channels ?? 2

        var tracksSamples: [[Float]] = []
        for i in 0..<count {
            tracksSamples.append(try await AudioPipeline.decodeInputToFloatSamples(
                input: job.inputs[i],
                sampleRate: targetRate,
                channels: targetChannels
            ))
        }
        let maxLen = tracksSamples.map(\.count).max() ?? 0
        var mixed = [Float](repeating: 0, count: maxLen)
        let scale = 1.0 / Float(count)
        for samples in tracksSamples {
            for idx in samples.indices {
                mixed[idx] += samples[idx] * scale
            }
        }

        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()
        if let fmt = AudioSampleFormat(ffmpegFormat: outExt) {
            let fd = try openOutputFile(path: job.outputPath, overwrite: job.overwriteExisting)
            defer { if job.outputPath != "-" && job.outputPath != "pipe:1" { try? fd.close() } }
            var scratch = AudioPipeline.PCMWriteScratch()
            try mixed.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                try AudioPipeline.writeConvertedFloatSamples(
                    floatPtr: base,
                    sampleCount: buf.count,
                    volumeGain: 1.0,
                    targetFormat: fmt,
                    scratch: &scratch,
                    outputFD: fd
                )
            }
        } else {
            let totalFrames = maxLen / targetChannels
            var offset = 0
            try await TranscodePipeline.writeFloatAudioContainer(
                totalFrames: totalFrames,
                sampleRate: targetRate,
                channels: targetChannels,
                destination: URL(filePath: job.outputPath),
                formatExtension: outExt,
                job: job
            ) { frameCount in
                let sampleCount = frameCount * targetChannels
                let end = min(mixed.count, offset + sampleCount)
                let slice = Array(mixed[offset..<end])
                offset = end
                return slice
            }
        }
    }

    // MARK: - Helpers

    private static func copyBGRAPixelBuffer(
        _ buffer: vImage.PixelBuffer<vImage.Interleaved8x4>,
        into dst: inout [UInt8],
        width: Int,
        height: Int
    ) {
        let rowBytes = width * 4
        buffer.withUnsafeVImageBuffer { srcBuf in
            dst.withUnsafeMutableBytes { dstRaw in
                guard let sBase = srcBuf.data, let dBase = dstRaw.baseAddress else { return }
                for y in 0..<height {
                    memcpy(dBase.advanced(by: y * rowBytes), sBase.advanced(by: y * srcBuf.rowBytes), rowBytes)
                }
            }
        }
    }

    private static func openOutputFile(path: String, overwrite: Bool?) throws -> FileDescriptor {
        if path == "-" || path == "pipe:1" { return .standardOutput }
        let options: FileDescriptor.OpenOptions = (overwrite == true) ? [.create, .truncate] : [.create, .exclusiveCreate]
        return try FileDescriptor.open(
            FilePath(path),
            .writeOnly,
            options: options,
            permissions: [.ownerReadWrite, .groupRead, .otherRead]
        )
    }
}
