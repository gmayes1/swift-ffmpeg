import Accelerate
import AVFAudio
import AVFoundation
import CoreMedia
import Foundation
import System

public enum AudioSampleFormat: String, Sendable {
    case u8
    case s16le
    case s16be
    case s24le
    case s32le
    case f32le
    case f64le

    public init?(ffmpegFormat: String) {
        switch ffmpegFormat.lowercased() {
        case "u8", "pcm_u8": self = .u8
        case "s16le", "pcm_s16le": self = .s16le
        case "s16be", "pcm_s16be": self = .s16be
        case "s24le", "pcm_s24le": self = .s24le
        case "s32le", "pcm_s32le": self = .s32le
        case "f32le", "pcm_f32le": self = .f32le
        case "f64le", "pcm_f64le": self = .f64le
        default: return nil
        }
    }

    public var bitDepth: Int {
        switch self {
        case .u8: 8
        case .s16le, .s16be: 16
        case .s24le: 24
        case .s32le, .f32le: 32
        case .f64le: 64
        }
    }

    public var isFloat: Bool {
        self == .f32le || self == .f64le
    }

    public var isBigEndian: Bool {
        self == .s16be
    }
}

public enum AudioFilter: Sendable {
    case anull
    case volume(Float)
    case aresample(sampleRate: Int)
    case aformat(sampleFormat: AudioSampleFormat?, sampleRate: Int?, channels: Int?)

    public static func parseChain(_ graph: String?) throws(FFmpegError) -> [AudioFilter] {
        guard let graph, !graph.trimmingCharacters(in: .whitespaces).isEmpty else {
            return []
        }
        var filters: [AudioFilter] = []
        for rawItem in graph.split(separator: ",") {
            let item = rawItem.trimmingCharacters(in: .whitespaces)
            let parts = item.split(separator: "=", maxSplits: 1)
            let name = String(parts[0]).lowercased()
            let arg = parts.count > 1 ? String(parts[1]) : ""

            switch name {
            case "anull":
                filters.append(.anull)
            case "volume":
                guard let factor = parseVolumeFactor(arg) else {
                    throw .unsupportedFilter("volume=\(arg)")
                }
                filters.append(.volume(factor))
            case "aresample":
                guard let sr = Int(arg), sr > 0 else {
                    throw .unsupportedFilter("aresample=\(arg)")
                }
                filters.append(.aresample(sampleRate: sr))
            case "aformat":
                var fmt: AudioSampleFormat?
                var sr: Int?
                var ch: Int?
                for kv in arg.split(separator: ":") {
                    let pair = kv.split(separator: "=", maxSplits: 1)
                    guard pair.count == 2 else { continue }
                    let k = pair[0].lowercased()
                    let v = String(pair[1])
                    switch k {
                    case "sample_fmts", "f": fmt = AudioSampleFormat(ffmpegFormat: v)
                    case "sample_rates", "r": sr = Int(v)
                    case "channel_layouts", "c":
                        if v.lowercased() == "mono" { ch = 1 }
                        else if v.lowercased() == "stereo" { ch = 2 }
                        else { ch = Int(v) }
                    default: break
                    }
                }
                filters.append(.aformat(sampleFormat: fmt, sampleRate: sr, channels: ch))
            default:
                throw .unsupportedFilter(item)
            }
        }
        return filters
    }

    private static func parseVolumeFactor(_ text: String) -> Float? {
        let lower = text.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasSuffix("db") {
            let numPart = lower.dropLast(2)
            guard let db = Float(numPart) else { return nil }
            return powf(10.0, db / 20.0)
        }
        return Float(lower)
    }
}

public enum AudioPipeline {
    public static func decodeToRawPCM(job: TranscodeJob) async throws {
        let rawFormatName = job.outputFormat ?? "s16le"
        guard let targetFormat = AudioSampleFormat(ffmpegFormat: rawFormatName) else {
            throw FFmpegError.unsupportedFormat(rawFormatName)
        }

        let filters = try AudioFilter.parseChain(job.audioFilterGraph)
        var effectiveFormat = targetFormat
        var effectiveSampleRate = job.sampleRate
        var effectiveChannels = job.channels
        var volumeGain: Float = 1.0

        for filter in filters {
            switch filter {
            case .anull:
                break
            case let .volume(gain):
                volumeGain *= gain
            case let .aresample(sr):
                effectiveSampleRate = effectiveSampleRate ?? sr
            case let .aformat(fmt, sr, ch):
                if let fmt { effectiveFormat = fmt }
                if let sr { effectiveSampleRate = effectiveSampleRate ?? sr }
                if let ch { effectiveChannels = effectiveChannels ?? ch }
            }
        }

        let outputFD: FileDescriptor
        if job.outputPath == "-" || job.outputPath == "pipe:1" {
            outputFD = .standardOutput
        } else {
            let options: FileDescriptor.OpenOptions = (job.overwriteExisting == true)
                ? [.create, .truncate]
                : [.create, .exclusiveCreate]
            do {
                outputFD = try FileDescriptor.open(
                    FilePath(job.outputPath),
                    .writeOnly,
                    options: options,
                    permissions: [.ownerReadWrite, .groupRead, .otherRead]
                )
            } catch let errno as Errno where errno == .fileExists {
                throw FFmpegError.outputAlreadyExists(job.outputPath)
            }
        }
        defer {
            if job.outputPath != "-" && job.outputPath != "pipe:1" {
                try? outputFD.close()
            }
        }

        let isLocalFile = !job.inputPath.hasPrefix("http://") && !job.inputPath.hasPrefix("https://")
        let ext = URL(filePath: job.inputPath).pathExtension.lowercased()
        let canUseFastAVAudioFile = isLocalFile
            && ["wav", "aif", "aiff", "caf"].contains(ext)
            && effectiveFormat == .s16le
            && effectiveSampleRate == nil
            && effectiveChannels == nil
            && job.startTimeSeconds == nil
            && job.durationSeconds == nil
            && job.toTimeSeconds == nil
            && job.maxAudioFrames == nil
            && abs(volumeGain - 1.0) < 1e-6
            && (job.maps.isEmpty || job.maps == ["0:a:0"] || job.maps == ["0"])

        if canUseFastAVAudioFile,
           try decodeWithAVAudioFileFastPath(inputPath: job.inputPath, outputFD: outputFD) {
            return
        }

        try await decodeWithAVAssetReader(
            job: job,
            targetFormat: effectiveFormat,
            sampleRate: effectiveSampleRate,
            channels: effectiveChannels,
            volumeGain: volumeGain,
            outputFD: outputFD
        )
    }

    private static func decodeWithAVAudioFileFastPath(
        inputPath: String,
        outputFD: FileDescriptor
    ) throws -> Bool {
        guard let file = try? AVAudioFile(
            forReading: URL(filePath: inputPath),
            commonFormat: .pcmFormatInt16,
            interleaved: true
        ) else {
            return false
        }

        // Only use fast path if the underlying file format matches processingFormat without implicit resampling
        guard file.fileFormat.sampleRate == file.processingFormat.sampleRate,
              file.fileFormat.channelCount == file.processingFormat.channelCount else {
            return false
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else {
            return false
        }

        let totalFrames = file.length
        while file.framePosition < totalFrames {
            let remaining = totalFrames - file.framePosition
            let requested = AVAudioFrameCount(min(Int64(buffer.frameCapacity), remaining))
            try file.read(into: buffer, frameCount: requested)
            guard buffer.frameLength > 0 else { break }
            let audio = buffer.audioBufferList.pointee
            guard audio.mNumberBuffers == 1, let samples = audio.mBuffers.mData else {
                return false
            }
            let bytes = UnsafeRawBufferPointer(start: samples, count: Int(audio.mBuffers.mDataByteSize))
            try RawPixelPipeline.writeAll(bytes, to: outputFD)
        }
        return true
    }

    private static func decodeWithAVAssetReader(
        job: TranscodeJob,
        targetFormat: AudioSampleFormat,
        sampleRate: Int?,
        channels: Int?,
        volumeGain: Float,
        outputFD: FileDescriptor
    ) async throws {
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        let audioTracks = try selectAudioTracks(from: tracks, maps: job.maps)
        guard let track = audioTracks.first else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0:a:0")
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

        // Decode to Float32 if we need volume scaling or unsigned 8-bit conversion; otherwise decode directly to target PCM format!
        let decodeAsFloat = abs(volumeGain - 1.0) > 1e-6 || targetFormat == .u8
        var outputSettings: [String: any Sendable] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: decodeAsFloat ? 32 : targetFormat.bitDepth,
            AVLinearPCMIsFloatKey: decodeAsFloat ? true : targetFormat.isFloat,
            AVLinearPCMIsBigEndianKey: decodeAsFloat ? false : targetFormat.isBigEndian,
            AVLinearPCMIsNonInterleaved: false,
        ]
        if let sampleRate {
            outputSettings[AVSampleRateKey] = Double(sampleRate)
        }
        if let channels {
            outputSettings[AVNumberOfChannelsKey] = channels
        }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        let provider = reader.outputProvider(for: output)
        try reader.start()

        var framesEmitted = 0
        var scratchU8: [UInt8] = []
        var scratchI16: [Int16] = []
        var scratchI32: [Int32] = []
        var scratchF64: [Double] = []

        while let readySample = try await provider.next() {
            if let maxFrames = job.maxAudioFrames, framesEmitted >= maxFrames {
                break
            }

            try readySample.withUnsafeSampleBuffer { sampleBuffer in
                var blockBuffer: CMBlockBuffer?
                var bufferListSize = 0
                CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                    sampleBuffer,
                    bufferListSizeNeededOut: &bufferListSize,
                    bufferListOut: nil,
                    bufferListSize: 0,
                    blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil,
                    flags: 0,
                    blockBufferOut: nil
                )
                guard bufferListSize > 0 else { return }

                let rawList = UnsafeMutableRawPointer.allocate(
                    byteCount: bufferListSize,
                    alignment: MemoryLayout<AudioBufferList>.alignment
                )
                defer { rawList.deallocate() }
                let ablPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)

                let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                    sampleBuffer,
                    bufferListSizeNeededOut: nil,
                    bufferListOut: ablPtr,
                    bufferListSize: bufferListSize,
                    blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil,
                    flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                    blockBufferOut: &blockBuffer
                )
                guard status == noErr else {
                    throw FFmpegError.mediaFailure("Failed to extract audio samples (OSStatus \(status)).")
                }

                let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
                guard let first = abl.first, let mData = first.mData else { return }
                let byteCount = Int(first.mDataByteSize)
                guard byteCount > 0 else { return }

                if !decodeAsFloat {
                    try RawPixelPipeline.writeAll(UnsafeRawBufferPointer(start: mData, count: byteCount), to: outputFD)
                } else {
                    let sampleCount = byteCount / MemoryLayout<Float>.size
                    let floatPtr = mData.assumingMemoryBound(to: Float.self)
                    var gain = volumeGain
                    let scaled = [Float](unsafeUninitializedCapacity: sampleCount) { dest, count in
                        vDSP_vsmul(floatPtr, 1, &gain, dest.baseAddress!, 1, vDSP_Length(sampleCount))
                        count = sampleCount
                    }

                    switch targetFormat {
                    case .f32le:
                        try scaled.withUnsafeBytes { raw in
                            try RawPixelPipeline.writeAll(raw, to: outputFD)
                        }
                    case .f64le:
                        scratchF64.resize(count: sampleCount, defaultValue: 0)
                        scaled.withUnsafeBufferPointer { src in
                            vDSP_vspdp(src.baseAddress!, 1, &scratchF64, 1, vDSP_Length(sampleCount))
                        }
                        try scratchF64.withUnsafeBytes { raw in
                            try RawPixelPipeline.writeAll(raw, to: outputFD)
                        }
                    case .u8:
                        scratchU8.resize(count: sampleCount, defaultValue: 0)
                        for i in 0..<sampleCount {
                            let clamped = min(max(scaled[i], -1.0), 1.0)
                            scratchU8[i] = UInt8(clamped * 127.0 + 128.0)
                        }
                        try scratchU8.withUnsafeBytes { raw in
                            try RawPixelPipeline.writeAll(raw, to: outputFD)
                        }
                    case .s16le, .s16be:
                        scratchI16.resize(count: sampleCount, defaultValue: 0)
                        for i in 0..<sampleCount {
                            let clamped = min(max(scaled[i], -1.0), 1.0)
                            let val = Int16((clamped * 32767.0).rounded())
                            scratchI16[i] = (targetFormat == .s16be) ? val.bigEndian : val.littleEndian
                        }
                        try scratchI16.withUnsafeBytes { raw in
                            try RawPixelPipeline.writeAll(raw, to: outputFD)
                        }
                    case .s24le:
                        scratchU8.resize(count: sampleCount * 3, defaultValue: 0)
                        for i in 0..<sampleCount {
                            let clamped = min(max(Double(scaled[i]), -1.0), 1.0)
                            let v = Int32((clamped * 8_388_607.0).rounded())
                            let base = i * 3
                            scratchU8[base] = UInt8(truncatingIfNeeded: v)
                            scratchU8[base + 1] = UInt8(truncatingIfNeeded: v >> 8)
                            scratchU8[base + 2] = UInt8(truncatingIfNeeded: v >> 16)
                        }
                        try scratchU8.withUnsafeBytes { raw in
                            try RawPixelPipeline.writeAll(raw, to: outputFD)
                        }
                    case .s32le:
                        scratchI32.resize(count: sampleCount, defaultValue: 0)
                        for i in 0..<sampleCount {
                            let clamped = min(max(Double(scaled[i]), -1.0), 1.0)
                            scratchI32[i] = Int32((clamped * 2_147_483_647.0).rounded()).littleEndian
                        }
                        try scratchI32.withUnsafeBytes { raw in
                            try RawPixelPipeline.writeAll(raw, to: outputFD)
                        }
                    }
                }
            }
            framesEmitted += 1
        }

        if reader.status == .failed {
            throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed during audio decoding.")
        }
    }

    public static func selectAudioTracks(from tracks: [AVAssetTrack], maps: [String]) throws -> [AVAssetTrack] {
        if maps.isEmpty {
            return tracks.filter { $0.mediaType == .audio }
        }
        let selected = try RemuxPipeline.selectTracks(
            from: tracks,
            maps: maps,
            disableVideo: false,
            disableAudio: false,
            disableSubtitles: false
        )
        return selected.filter { $0.mediaType == .audio }
    }

    public static func resolveAudioCodecID(name: String) throws(FFmpegError) -> AudioFormatID {
        switch name.lowercased() {
        case "aac": kAudioFormatMPEG4AAC
        case "alac": kAudioFormatAppleLossless
        case "flac": kAudioFormatFLAC
        case "opus": kAudioFormatOpus
        case "pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s32le", "pcm_f32le", "pcm_u8":
            kAudioFormatLinearPCM
        default:
            throw .unsupportedCodec(name)
        }
    }

    public static func audioOutputSettings(
        codecName: String,
        sampleRate: Int,
        channels: Int,
        bitrate: Int?
    ) throws(FFmpegError) -> [String: any Sendable] {
        let lower = codecName.lowercased()
        let formatID = try resolveAudioCodecID(name: lower)

        if formatID == kAudioFormatLinearPCM {
            let fmt = AudioSampleFormat(ffmpegFormat: lower) ?? .s16le
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Double(sampleRate),
                AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: fmt.bitDepth,
                AVLinearPCMIsFloatKey: fmt.isFloat,
                AVLinearPCMIsBigEndianKey: fmt.isBigEndian,
                AVLinearPCMIsNonInterleaved: false,
            ]
        }

        var settings: [String: any Sendable] = [
            AVFormatIDKey: formatID,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: channels,
        ]
        if formatID == kAudioFormatMPEG4AAC || formatID == kAudioFormatOpus {
            settings[AVEncoderBitRateKey] = bitrate ?? 128_000
        }
        return settings
    }
}

private extension Array {
    mutating func resize(count newCount: Int, defaultValue: Element) {
        if count < newCount {
            append(contentsOf: repeatElement(defaultValue, count: newCount - count))
        } else if count > newCount {
            removeLast(count - newCount)
        }
    }
}
