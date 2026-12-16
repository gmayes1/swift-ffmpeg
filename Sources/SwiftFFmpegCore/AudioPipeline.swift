import Accelerate
import AudioToolbox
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

public enum AudioPipeline {
    internal struct PCMWriteScratch {
        var scaled: [Float] = []
        var u8: [UInt8] = []
        var i16: [Int16] = []
        var i32: [Int32] = []
        var f64: [Double] = []
    }

    public static func decodeToRawPCM(job: TranscodeJob) async throws {
        let rawFormatName = job.outputFormat ?? "s16le"
        guard let targetFormat = AudioSampleFormat(ffmpegFormat: rawFormatName) else {
            throw FFmpegError.unsupportedFormat(rawFormatName)
        }

        let filters = try AudioFilter.parseChain(job.audioFilterGraph)
        var effectiveFormat = targetFormat
        var effectiveSampleRate = job.sampleRate
        var effectiveChannels = job.channels

        for filter in filters {
            switch filter {
            case let .aresample(sr):
                effectiveSampleRate = effectiveSampleRate ?? sr
            case let .aformat(fmt, sr, ch):
                if let fmt { effectiveFormat = fmt }
                if let sr { effectiveSampleRate = effectiveSampleRate ?? sr }
                if let ch { effectiveChannels = effectiveChannels ?? ch }
            default:
                break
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

        // Handle -f lavfi audio generator directly
        if job.inputFormat == "lavfi" {
            let src = try LavfiSourceKind.parse(job.inputPath)
            guard !src.isVideo else {
                throw FFmpegError.mediaFailure("lavfi source '\(job.inputPath)' is video, not audio.")
            }
            let (srcRate, srcChannels, dur): (Int, Int, Double) = switch src {
            case let .sine(_, r, c, d), let .anullsrc(r, c, d), let .anoisesrc(_, r, c, d): (r, c, d)
            default: (44_100, 1, 5.0)
            }
            let outRate = effectiveSampleRate ?? srcRate
            let outCh = effectiveChannels ?? srcChannels
            let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(outRate), channels: outCh)
            let totalFrames = Int(((job.durationSeconds ?? dur) * Double(srcRate)).rounded())
            var cursor = 0
            var scratch = PCMWriteScratch()
            while cursor < totalFrames {
                let n = min(8192, totalFrames - cursor)
                var samples = LavfiGenerator.generateAudioFloatSamples(source: src, startSampleFrame: cursor, frameCount: n)
                if !dsp.isIdentity { dsp.process(&samples) }
                try samples.withUnsafeBufferPointer { buf in
                    guard let ptr = buf.baseAddress else { return }
                    try writeConvertedFloatSamples(
                        floatPtr: ptr,
                        sampleCount: samples.count,
                        volumeGain: 1.0,
                        targetFormat: effectiveFormat,
                        scratch: &scratch,
                        outputFD: outputFD
                    )
                }
                cursor += n
            }
            dsp.flushSilenceDetectIfNeeded()
            return
        }

        // Check if input is pipe:0 or -
        if job.inputPath == "-" || job.inputPath == "pipe:0" {
            let spooled = try PipeInputSpooler.spoolStandardInput(formatHint: job.inputFormat)
            defer { spooled.cleanup() }
            var spooledJob = job
            spooledJob.inputPath = spooled.url.path(percentEncoded: false)
            try await decodeFileToRawPCM(
                job: spooledJob,
                filters: filters,
                targetFormat: effectiveFormat,
                sampleRate: effectiveSampleRate,
                channels: effectiveChannels,
                outputFD: outputFD
            )
            return
        }

        try await decodeFileToRawPCM(
            job: job,
            filters: filters,
            targetFormat: effectiveFormat,
            sampleRate: effectiveSampleRate,
            channels: effectiveChannels,
            outputFD: outputFD
        )
    }

    private static func decodeFileToRawPCM(
        job: TranscodeJob,
        filters: [AudioFilter],
        targetFormat: AudioSampleFormat,
        sampleRate: Int?,
        channels: Int?,
        outputFD: FileDescriptor
    ) async throws {
        let probeDSP = AudioDSPProcessor(filters: filters, sampleRate: Double(sampleRate ?? 48_000), channels: channels ?? 2)
        let isLocalFile = !job.inputPath.hasPrefix("http://") && !job.inputPath.hasPrefix("https://")
        let ext = URL(filePath: job.inputPath).pathExtension.lowercased()
        let canUseFastAVAudioFile = isLocalFile
            && ["wav", "aif", "aiff", "caf"].contains(ext)
            && targetFormat == .s16le
            && sampleRate == nil
            && channels == nil
            && job.startTimeSeconds == nil
            && job.durationSeconds == nil
            && job.toTimeSeconds == nil
            && job.maxAudioFrames == nil
            && probeDSP.isIdentity
            && (job.maps.isEmpty || job.maps == ["0:a:0"] || job.maps == ["0"])

        if canUseFastAVAudioFile,
           try decodeWithAVAudioFileFastPath(inputPath: job.inputPath, outputFD: outputFD) {
            return
        }

        do {
            try await decodeWithAVAssetReader(
                job: job,
                filters: filters,
                targetFormat: targetFormat,
                sampleRate: sampleRate,
                channels: channels,
                outputFD: outputFD
            )
        } catch let readerError {
            guard isLocalFile,
                  (job.maps.isEmpty || job.maps == ["0:a:0"] || job.maps == ["0"]) else {
                throw readerError
            }
            let handled = try decodeWithExtAudioFile(
                job: job,
                filters: filters,
                targetFormat: targetFormat,
                sampleRate: sampleRate,
                channels: channels,
                outputFD: outputFD
            )
            if !handled {
                throw readerError
            }
        }
    }

    internal static func decodeInputToFloatSamples(
        input: InputSpec,
        sampleRate: Int,
        channels: Int
    ) async throws -> [Float] {
        if input.format == "lavfi" {
            let src = try LavfiSourceKind.parse(input.path)
            let (srcRate, _, dur): (Int, Int, Double) = switch src {
            case let .sine(_, r, c, d), let .anullsrc(r, c, d), let .anoisesrc(_, r, c, d): (r, c, d)
            default: throw FFmpegError.mediaFailure("lavfi source '\(input.path)' is not audio.")
            }
            let frames = Int(((input.durationSeconds ?? dur) * Double(srcRate)).rounded())
            return LavfiGenerator.generateAudioFloatSamples(source: src, startSampleFrame: 0, frameCount: frames)
        }

        let asset = AVURLAsset(url: RemuxPipeline.makeAssetURL(from: input.path))
        let tracks = try await asset.load(.tracks)
        guard let track = tracks.first(where: { $0.mediaType == .audio }) else {
            throw FFmpegError.noMatchingStream("0:a:0")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()

        var samples: [Float] = []
        while let sample = try await provider.next() {
            try sample.withUnsafeSampleBuffer { cmBuf in
                try withAudioBufferList(of: cmBuf) { abl in
                    guard let first = abl.first, let mData = first.mData else { return }
                    let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                    let ptr = mData.assumingMemoryBound(to: Float.self)
                    samples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
                }
            }
        }
        return samples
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
        filters: [AudioFilter],
        targetFormat: AudioSampleFormat,
        sampleRate: Int?,
        channels: Int?,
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

        let descriptions = try await track.load(.formatDescriptions)
        let asbd = descriptions.first.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
        let actualRate = Double(sampleRate ?? Int(asbd?.mSampleRate ?? 48_000))
        let actualChannels = channels ?? Int(asbd?.mChannelsPerFrame ?? 2)
        let dsp = AudioDSPProcessor(filters: filters, sampleRate: actualRate, channels: actualChannels)

        let reader = try AVAssetReader(asset: asset)
        if let range = try await RemuxPipeline.resolveTimeRange(
            asset: asset,
            start: job.startTimeSeconds,
            duration: job.durationSeconds,
            to: job.toTimeSeconds
        ) {
            reader.timeRange = range
        }

        let decodeAsFloat = !dsp.isIdentity || targetFormat == .u8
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
        var scratch = PCMWriteScratch()

        while let readySample = try await provider.next() {
            if let maxFrames = job.maxAudioFrames, framesEmitted >= maxFrames {
                break
            }

            try readySample.withUnsafeSampleBuffer { sampleBuffer in
                try withAudioBufferList(of: sampleBuffer) { abl in
                    guard let first = abl.first, let mData = first.mData else { return }
                    let byteCount = Int(first.mDataByteSize)
                    guard byteCount > 0 else { return }

                    if !decodeAsFloat {
                        try RawPixelPipeline.writeAll(UnsafeRawBufferPointer(start: mData, count: byteCount), to: outputFD)
                    } else {
                        let sampleCount = byteCount / MemoryLayout<Float>.size
                        let floatPtr = mData.assumingMemoryBound(to: Float.self)
                        if dsp.isIdentity {
                            try writeConvertedFloatSamples(
                                floatPtr: floatPtr,
                                sampleCount: sampleCount,
                                volumeGain: 1.0,
                                targetFormat: targetFormat,
                                scratch: &scratch,
                                outputFD: outputFD
                            )
                        } else {
                            var samples = Array(UnsafeBufferPointer(start: floatPtr, count: sampleCount))
                            dsp.process(&samples)
                            if !samples.isEmpty {
                                try samples.withUnsafeBufferPointer { buf in
                                    guard let base = buf.baseAddress else { return }
                                    try writeConvertedFloatSamples(
                                        floatPtr: base,
                                        sampleCount: buf.count,
                                        volumeGain: 1.0,
                                        targetFormat: targetFormat,
                                        scratch: &scratch,
                                        outputFD: outputFD
                                    )
                                }
                            }
                        }
                    }
                }
            }
            framesEmitted += 1
        }
        dsp.flushSilenceDetectIfNeeded()

        if reader.status == .failed {
            throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed during audio decoding.")
        }
    }

    private static func decodeWithExtAudioFile(
        job: TranscodeJob,
        filters: [AudioFilter],
        targetFormat: AudioSampleFormat,
        sampleRate: Int?,
        channels: Int?,
        outputFD: FileDescriptor
    ) throws -> Bool {
        var extFile: ExtAudioFileRef?
        let openStatus = ExtAudioFileOpenURL(URL(filePath: job.inputPath) as CFURL, &extFile)
        guard openStatus == noErr, let file = extFile else {
            return false
        }
        defer { ExtAudioFileDispose(file) }

        var fileASBD = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &propSize, &fileASBD) == noErr else {
            return false
        }

        let outRate = Double(sampleRate ?? Int(fileASBD.mSampleRate))
        let outChannels = UInt32(channels ?? Int(fileASBD.mChannelsPerFrame))
        let bytesPerSample = UInt32(MemoryLayout<Float>.size)

        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: outRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerSample * outChannels,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerSample * outChannels,
            mChannelsPerFrame: outChannels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        guard ExtAudioFileSetProperty(
            file,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientASBD
        ) == noErr else {
            return false
        }

        if let start = job.startTimeSeconds, start > 0 {
            let startFrame = Int64((start * fileASBD.mSampleRate).rounded())
            ExtAudioFileSeek(file, startFrame)
        }

        let maxOutputFrames: Int64? = if let dur = job.durationSeconds {
            Int64((dur * outRate).rounded())
        } else if let to = job.toTimeSeconds {
            Int64((max(0.0, to - (job.startTimeSeconds ?? 0.0)) * outRate).rounded())
        } else {
            nil
        }

        let dsp = AudioDSPProcessor(filters: filters, sampleRate: outRate, channels: Int(outChannels))
        let chunkFrames: UInt32 = 16_384
        let bufferByteCount = Int(chunkFrames * clientASBD.mBytesPerFrame)
        let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufferByteCount, alignment: 16)
        defer { rawBuffer.deallocate() }

        var scratch = PCMWriteScratch()
        var totalFramesRead: Int64 = 0
        var packetsRead = 0

        while true {
            if let maxPackets = job.maxAudioFrames, packetsRead >= maxPackets { break }
            var toRead = chunkFrames
            if let maxFrames = maxOutputFrames {
                let remaining = maxFrames - totalFramesRead
                if remaining <= 0 { break }
                toRead = UInt32(min(Int64(chunkFrames), remaining))
            }

            var frameCount = toRead
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: outChannels,
                    mDataByteSize: frameCount * clientASBD.mBytesPerFrame,
                    mData: rawBuffer
                )
            )
            let readStatus = ExtAudioFileRead(file, &frameCount, &abl)
            guard readStatus == noErr else {
                throw FFmpegError.mediaFailure("ExtAudioFileRead failed (OSStatus \(readStatus)).")
            }
            if frameCount == 0 { break }

            let sampleCount = Int(frameCount * outChannels)
            let floatPtr = rawBuffer.assumingMemoryBound(to: Float.self)
            if dsp.isIdentity {
                try writeConvertedFloatSamples(
                    floatPtr: floatPtr,
                    sampleCount: sampleCount,
                    volumeGain: 1.0,
                    targetFormat: targetFormat,
                    scratch: &scratch,
                    outputFD: outputFD
                )
            } else {
                var samples = Array(UnsafeBufferPointer(start: floatPtr, count: sampleCount))
                dsp.process(&samples)
                if !samples.isEmpty {
                    try samples.withUnsafeBufferPointer { buf in
                        guard let base = buf.baseAddress else { return }
                        try writeConvertedFloatSamples(
                            floatPtr: base,
                            sampleCount: buf.count,
                            volumeGain: 1.0,
                            targetFormat: targetFormat,
                            scratch: &scratch,
                            outputFD: outputFD
                        )
                    }
                }
            }
            totalFramesRead += Int64(frameCount)
            packetsRead += 1
        }
        dsp.flushSilenceDetectIfNeeded()

        return true
    }

    internal static func withAudioBufferList(
        of sampleBuffer: CMSampleBuffer,
        _ body: (UnsafeMutableAudioBufferListPointer) throws -> Void
    ) throws {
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
        try body(UnsafeMutableAudioBufferListPointer(ablPtr))
    }

    internal static func writeConvertedFloatSamples(
        floatPtr: UnsafePointer<Float>,
        sampleCount: Int,
        volumeGain: Float,
        targetFormat: AudioSampleFormat,
        scratch: inout PCMWriteScratch,
        outputFD: FileDescriptor
    ) throws {
        scratch.scaled.resize(count: sampleCount, defaultValue: 0)
        let inputSamples = UnsafeBufferPointer(start: floatPtr, count: sampleCount)
        vDSP.multiply(volumeGain, inputSamples, result: &scratch.scaled)

        switch targetFormat {
        case .f32le:
            try RawPixelPipeline.writeAll(scratch.scaled.span.bytes, to: outputFD)
        case .f64le:
            scratch.f64.resize(count: sampleCount, defaultValue: 0)
            vDSP.convertElements(of: scratch.scaled, to: &scratch.f64)
            try RawPixelPipeline.writeAll(scratch.f64.span.bytes, to: outputFD)
        case .u8:
            scratch.u8.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(scratch.scaled[i], -1.0), 1.0)
                scratch.u8[i] = UInt8(clamped * 127.0 + 128.0)
            }
            try RawPixelPipeline.writeAll(scratch.u8.span.bytes, to: outputFD)
        case .s16le, .s16be:
            scratch.i16.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(scratch.scaled[i], -1.0), 1.0)
                let val = Int16((clamped * 32767.0).rounded())
                scratch.i16[i] = (targetFormat == .s16be) ? val.bigEndian : val.littleEndian
            }
            try RawPixelPipeline.writeAll(scratch.i16.span.bytes, to: outputFD)
        case .s24le:
            scratch.u8.resize(count: sampleCount * 3, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(Double(scratch.scaled[i]), -1.0), 1.0)
                let v = Int32((clamped * 8_388_607.0).rounded())
                let base = i * 3
                scratch.u8[base] = UInt8(truncatingIfNeeded: v)
                scratch.u8[base + 1] = UInt8(truncatingIfNeeded: v >> 8)
                scratch.u8[base + 2] = UInt8(truncatingIfNeeded: v >> 16)
            }
            try RawPixelPipeline.writeAll(scratch.u8.span.bytes, to: outputFD)
        case .s32le:
            scratch.i32.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(Double(scratch.scaled[i]), -1.0), 1.0)
                scratch.i32[i] = Int32((clamped * 2_147_483_647.0).rounded()).littleEndian
            }
            try RawPixelPipeline.writeAll(scratch.i32.span.bytes, to: outputFD)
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

    public static func resolveAudioCodecID(name: String) throws -> AudioFormatID {
        switch name.lowercased() {
        case "aac": kAudioFormatMPEG4AAC
        case "alac": kAudioFormatAppleLossless
        case "flac": kAudioFormatFLAC
        case "opus": kAudioFormatOpus
        case "pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s32le", "pcm_f32le", "pcm_u8":
            kAudioFormatLinearPCM
        default:
            throw FFmpegError.unsupportedCodec(name)
        }
    }

    public static func audioOutputSettings(
        codecName: String,
        sampleRate: Int,
        channels: Int,
        bitrate: Int?
    ) throws -> [String: any Sendable] {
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
        if formatID == kAudioFormatAppleLossless || formatID == kAudioFormatFLAC {
            settings[AVEncoderBitDepthHintKey] = 16
        }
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
