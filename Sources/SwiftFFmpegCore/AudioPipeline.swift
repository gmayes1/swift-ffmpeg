import AVFAudio
import AVFoundation
import Accelerate
import AudioToolbox
import CoreMedia
import Foundation
import System

public enum AudioSampleFormat: String, Sendable {
    case u8
    case s8
    case s16le
    case s16be
    case s24le
    case s24be
    case s32le
    case s32be
    case f32le
    case f32be
    case f64le
    case f64be
    case mulaw
    case alaw
    case imaAdpcm
    case u16le
    case u16be
    case u24le
    case u24be
    case u32le
    case u32be
    case f16le
    case f24le
    case s24daud
    case msAdpcm
    case yamahaAdpcm
    case roqDpcm
    case dfpwm
    case g726
    case g722
    case vidc
    case g726le
    case s64le
    case s64be
    case dsdMSBF
    case dsdLSBF
    case adxRaw
    case argoRaw
    case imaSSI
    case imaALP
    case imaAPM
    case imaWS
    case swfAdpcm
    case comfortNoise
    case sbc
    case aptx
    case aptxHD
    case mp2Raw

    public init?(ffmpegFormat: String) {
        switch ffmpegFormat.lowercased() {
        case "u8", "pcm_u8": self = .u8
        case "s8", "pcm_s8": self = .s8
        case "s16le", "pcm_s16le": self = .s16le
        case "s16be", "pcm_s16be": self = .s16be
        case "s24le", "pcm_s24le": self = .s24le
        case "s24be", "pcm_s24be": self = .s24be
        case "s32le", "pcm_s32le": self = .s32le
        case "s32be", "pcm_s32be": self = .s32be
        case "f32le", "pcm_f32le": self = .f32le
        case "f32be", "pcm_f32be": self = .f32be
        case "f64le", "pcm_f64le": self = .f64le
        case "f64be", "pcm_f64be": self = .f64be
        case "mulaw", "pcm_mulaw": self = .mulaw
        case "alaw", "pcm_alaw": self = .alaw
        case "adpcm_ima_wav", "ima_adpcm", "imaadpcm": self = .imaAdpcm
        case "u16le", "pcm_u16le": self = .u16le
        case "u16be", "pcm_u16be": self = .u16be
        case "u24le", "pcm_u24le": self = .u24le
        case "u24be", "pcm_u24be": self = .u24be
        case "u32le", "pcm_u32le": self = .u32le
        case "u32be", "pcm_u32be": self = .u32be
        case "f16le", "pcm_f16le": self = .f16le
        case "f24le", "pcm_f24le": self = .f24le
        case "s24daud", "pcm_s24daud": self = .s24daud
        case "adpcm_ms": self = .msAdpcm
        case "adpcm_yamaha": self = .yamahaAdpcm
        case "roq_dpcm": self = .roqDpcm
        case "dfpwm": self = .dfpwm
        case "adpcm_g726", "g726": self = .g726
        case "adpcm_g722", "g722": self = .g722
        case "vidc", "pcm_vidc": self = .vidc
        case "g726le", "adpcm_g726le": self = .g726le
        case "s64le", "pcm_s64le": self = .s64le
        case "s64be", "pcm_s64be": self = .s64be
        case "sln": self = .s16le
        case "dsd_msbf": self = .dsdMSBF
        case "dsd_lsbf": self = .dsdLSBF
        case "adpcm_adx": self = .adxRaw
        case "adpcm_argo": self = .argoRaw
        case "adpcm_ima_ssi": self = .imaSSI
        case "adpcm_ima_alp": self = .imaALP
        case "adpcm_ima_apm": self = .imaAPM
        case "adpcm_ima_ws": self = .imaWS
        case "adpcm_swf": self = .swfAdpcm
        case "comfortnoise": self = .comfortNoise
        case "sbc": self = .sbc
        case "aptx": self = .aptx
        case "aptx_hd": self = .aptxHD
        case "mp2": self = .mp2Raw
        default: return nil
        }
    }

    public var bitDepth: Int {
        switch self {
        case .dfpwm, .dsdMSBF, .dsdLSBF: 1
        case .imaAdpcm, .msAdpcm, .yamahaAdpcm, .g726, .g726le, .g722, .adxRaw, .argoRaw, .imaSSI, .imaALP, .imaAPM, .imaWS, .swfAdpcm, .sbc, .aptx, .aptxHD, .mp2Raw: 4
        case .u8, .s8, .mulaw, .alaw, .roqDpcm, .vidc, .comfortNoise: 8
        case .s16le, .s16be, .u16le, .u16be, .f16le: 16
        case .s24le, .s24be, .u24le, .u24be, .f24le, .s24daud: 24
        case .s32le, .s32be, .u32le, .u32be, .f32le, .f32be: 32
        case .f64le, .f64be, .s64le, .s64be: 64
        }
    }

    public var isFloat: Bool {
        self == .f16le || self == .f24le || self == .f32le || self == .f32be || self == .f64le || self == .f64be
    }

    public var isBigEndian: Bool {
        switch self {
        case .s16be, .u16be, .s24be, .u24be, .s24daud, .s32be, .u32be, .f32be, .f64be: true
        default: false
        }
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
            case .aresample(let sr):
                effectiveSampleRate = effectiveSampleRate ?? sr
            case .aformat(let fmt, let sr, let ch):
                if let fmt { effectiveFormat = fmt }
                if let sr { effectiveSampleRate = effectiveSampleRate ?? sr }
                if let ch { effectiveChannels = effectiveChannels ?? ch }
            default:
                break
            }
        }

        let (outputFD, shouldClose) = try OutputStaging.openWritableDescriptor(
            path: job.outputPath,
            overwrite: job.overwriteExisting
        )
        defer {
            if shouldClose {
                try? outputFD.close()
            }
        }

        // Handle -f lavfi audio generator directly
        if job.inputFormat == "lavfi" {
            let src = try LavfiSourceKind.parse(job.inputPath)
            guard !src.isVideo else {
                throw FFmpegError.mediaFailure("lavfi source '\(job.inputPath)' is video, not audio.")
            }
            let (srcRate, srcChannels, dur): (Int, Int, Double) =
                switch src {
                case .sine(_, let r, let c, let d), .anullsrc(let r, let c, let d),
                    .anoisesrc(_, let r, let c, let d), .aevalsrc(_, let r, let c, let d),
                    .sinc(let r, let c, let d), .hilbert(let r, let c, let d),
                    .afdelaysrc(_, _, let r, let c, let d), .afirsrc(_, _, let r, let c, let d),
                    .afireqsrc(_, let r, let c, let d):
                    (r, c, d)
                default: (44_100, 1, 5.0)
                }
            let outRate = effectiveSampleRate ?? srcRate
            let outCh = effectiveChannels ?? srcChannels
            let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(outRate), channels: outCh)
            let totalSrcFrames = Int(((job.durationSeconds ?? dur) * Double(srcRate)).rounded())
            var cursor = 0
            var framesWritten = 0
            var scratch = PCMWriteScratch()
            while cursor < totalSrcFrames {
                if let maxF = job.maxAudioFrames, framesWritten >= maxF { break }
                let n = min(8192, totalSrcFrames - cursor)
                var samples = LavfiGenerator.generateAudioFloatSamples(
                    source: src, startSampleFrame: cursor, frameCount: n)
                if outRate != srcRate || outCh != srcChannels {
                    samples = try resampleFloatSamples(
                        samples,
                        fromRate: srcRate,
                        fromChannels: srcChannels,
                        toRate: outRate,
                        toChannels: outCh
                    )
                }
                if !dsp.isIdentity { dsp.process(&samples) }
                var chunkFrames = samples.count / max(1, outCh)
                if let maxF = job.maxAudioFrames, framesWritten + chunkFrames > maxF {
                    chunkFrames = max(0, maxF - framesWritten)
                    samples = Array(samples.prefix(chunkFrames * outCh))
                }
                if !samples.isEmpty {
                    try samples.withUnsafeBufferPointer { buf in
                        guard let ptr = buf.baseAddress else { return }
                        try writeConvertedFloatSamples(
                            floatPtr: ptr,
                            sampleCount: buf.count,
                            volumeGain: 1.0,
                            targetFormat: effectiveFormat,
                            scratch: &scratch,
                            outputFD: outputFD
                        )
                    }
                    framesWritten += chunkFrames
                }
                cursor += n
            }
            var tail = dsp.flush()
            if let maxF = job.maxAudioFrames, framesWritten < maxF {
                let tailFrames = min(tail.count / max(1, outCh), maxF - framesWritten)
                tail = Array(tail.prefix(tailFrames * outCh))
            } else if job.maxAudioFrames != nil {
                tail = []
            }
            if !tail.isEmpty {
                try tail.withUnsafeBufferPointer { buf in
                    guard let ptr = buf.baseAddress else { return }
                    try writeConvertedFloatSamples(
                        floatPtr: ptr,
                        sampleCount: buf.count,
                        volumeGain: 1.0,
                        targetFormat: effectiveFormat,
                        scratch: &scratch,
                        outputFD: outputFD
                    )
                }
            }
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
        // Handle raw PCM / ADPCM / DPCM / DFPWM input formats directly
        if let inFmtStr = job.inputFormat, let inFmt = AudioSampleFormat(ffmpegFormat: inFmtStr) {
            let rawData = try Data(contentsOf: URL(filePath: job.inputPath))
            var samples = try decodeRawAudioBytes(rawData, format: inFmt)
            let srcRate = sampleRate ?? 48_000
            let srcCh = channels ?? 1
            let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(srcRate), channels: srcCh)
            if !dsp.isIdentity {
                dsp.process(&samples)
                samples.append(contentsOf: dsp.flush())
            }
            var scratch = PCMWriteScratch()
            if !samples.isEmpty {
                try samples.withUnsafeBufferPointer { buf in
                    guard let ptr = buf.baseAddress else { return }
                    try writeConvertedFloatSamples(
                        floatPtr: ptr,
                        sampleCount: buf.count,
                        volumeGain: 1.0,
                        targetFormat: targetFormat,
                        scratch: &scratch,
                        outputFD: outputFD
                    )
                }
            }
            return
        }

        let isLocalFile = !job.inputPath.hasPrefix("http://") && !job.inputPath.hasPrefix("https://")
        let ext = URL(filePath: job.inputPath).pathExtension.lowercased()

        // Direct pure-Swift WavPack (.wv) decode (bit-exact for native u8/s16le/s24le)
        if isLocalFile && (job.inputFormat == "wv" || job.inputFormat == "wavpack" || ext == "wv") {
            let wvBytes = try Data(contentsOf: URL(filePath: job.inputPath))
            let decoded = try WavPackCodec.decode(wvBytes)
            let srcRate = decoded.info.sampleRate
            let srcCh = decoded.info.channels
            let outRate = sampleRate ?? srcRate
            let outCh = channels ?? srcCh
            let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(outRate), channels: outCh)
            let matchesNativePCM =
                (decoded.info.bytesPerSample == 1 && targetFormat == .u8)
                || (decoded.info.bytesPerSample == 2 && targetFormat == .s16le)
                || (decoded.info.bytesPerSample == 3 && targetFormat == .s24le)
            if matchesNativePCM
                && outRate == srcRate
                && outCh == srcCh
                && dsp.isIdentity
                && job.startTimeSeconds == nil
                && job.durationSeconds == nil
                && job.toTimeSeconds == nil
                && job.maxAudioFrames == nil
            {
                let rawPCM = decoded.toRawPCMBytes()
                try rawPCM.withUnsafeBytes { raw in
                    try RawPixelPipeline.writeAll(raw, to: outputFD)
                }
                return
            }

            var samples = decoded.toFloatSamples()
            let startFrame = max(0, Int(((job.startTimeSeconds ?? 0.0) * Double(srcRate)).rounded()))
            let totalFrames = decoded.info.totalSamples
            let endFrame: Int
            if let dur = job.durationSeconds {
                endFrame = min(totalFrames, startFrame + Int((dur * Double(srcRate)).rounded()))
            } else if let toSec = job.toTimeSeconds {
                endFrame = min(totalFrames, Int((toSec * Double(srcRate)).rounded()))
            } else {
                endFrame = totalFrames
            }
            if startFrame > 0 || endFrame < totalFrames {
                let lo = min(samples.count, startFrame * srcCh)
                let hi = max(lo, min(samples.count, endFrame * srcCh))
                samples = Array(samples[lo..<hi])
            }
            if outRate != srcRate || outCh != srcCh {
                samples = try resampleFloatSamples(
                    samples, fromRate: srcRate, fromChannels: srcCh, toRate: outRate, toChannels: outCh)
            }
            if !dsp.isIdentity {
                dsp.process(&samples)
                samples.append(contentsOf: dsp.flush())
            }
            var scratch = PCMWriteScratch()
            if !samples.isEmpty {
                try samples.withUnsafeBufferPointer { buf in
                    guard let ptr = buf.baseAddress else { return }
                    try writeConvertedFloatSamples(
                        floatPtr: ptr,
                        sampleCount: buf.count,
                        volumeGain: 1.0,
                        targetFormat: targetFormat,
                        scratch: &scratch,
                        outputFD: outputFD
                    )
                }
            }
            return
        }

        // Direct pure-Swift TTA1 decode (bit-exact for native u8/s16le/s24le without float conversion)
        if isLocalFile && (job.inputFormat == "tta" || ext == "tta") {
            let ttaBytes = try Data(contentsOf: URL(filePath: job.inputPath))
            let decoded = try TTACodec.decode(ttaBytes)
            let srcRate = decoded.header.sampleRate
            let srcCh = decoded.header.channels
            let outRate = sampleRate ?? srcRate
            let outCh = channels ?? srcCh
            let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(outRate), channels: outCh)
            let matchesNativePCM =
                (decoded.header.bytesPerSample == 1 && targetFormat == .u8)
                || (decoded.header.bytesPerSample == 2 && targetFormat == .s16le)
                || (decoded.header.bytesPerSample == 3 && targetFormat == .s24le)
            if matchesNativePCM
                && outRate == srcRate
                && outCh == srcCh
                && dsp.isIdentity
                && job.startTimeSeconds == nil
                && job.durationSeconds == nil
                && job.toTimeSeconds == nil
                && job.maxAudioFrames == nil
            {
                let rawPCM = decoded.toRawPCMBytes()
                try rawPCM.withUnsafeBytes { raw in
                    try RawPixelPipeline.writeAll(raw, to: outputFD)
                }
                return
            }

            var samples = decoded.toFloatSamples()
            let startFrame = max(0, Int(((job.startTimeSeconds ?? 0.0) * Double(srcRate)).rounded()))
            let totalFrames = decoded.header.dataLength
            let endFrame: Int
            if let dur = job.durationSeconds {
                endFrame = min(totalFrames, startFrame + Int((dur * Double(srcRate)).rounded()))
            } else if let toSec = job.toTimeSeconds {
                endFrame = min(totalFrames, Int((toSec * Double(srcRate)).rounded()))
            } else {
                endFrame = totalFrames
            }
            if startFrame > 0 || endFrame < totalFrames {
                let lo = min(samples.count, startFrame * srcCh)
                let hi = max(lo, min(samples.count, endFrame * srcCh))
                samples = Array(samples[lo..<hi])
            }
            if outRate != srcRate || outCh != srcCh {
                samples = try resampleFloatSamples(
                    samples,
                    fromRate: srcRate,
                    fromChannels: srcCh,
                    toRate: outRate,
                    toChannels: outCh
                )
            }
            if !dsp.isIdentity {
                dsp.process(&samples)
                samples.append(contentsOf: dsp.flush())
            }
            if let maxF = job.maxAudioFrames {
                let maxSamples = max(0, maxF * outCh)
                if samples.count > maxSamples {
                    samples = Array(samples.prefix(maxSamples))
                }
            }
            var scratch = PCMWriteScratch()
            if !samples.isEmpty {
                try samples.withUnsafeBufferPointer { buf in
                    guard let ptr = buf.baseAddress else { return }
                    try writeConvertedFloatSamples(
                        floatPtr: ptr,
                        sampleCount: buf.count,
                        volumeGain: 1.0,
                        targetFormat: targetFormat,
                        scratch: &scratch,
                        outputFD: outputFD
                    )
                }
            }
            return
        }

        let probeDSP = AudioDSPProcessor(
            filters: filters, sampleRate: Double(sampleRate ?? 48_000), channels: channels ?? 2)
        let canUseFastAVAudioFile =
            isLocalFile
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
            try decodeWithAVAudioFileFastPath(inputPath: job.inputPath, outputFD: outputFD)
        {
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
                job.maps.isEmpty || job.maps == ["0:a:0"] || job.maps == ["0"]
            else {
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
            let (srcRate, srcChannels, dur): (Int, Int, Double) =
                switch src {
                case .sine(_, let r, let c, let d), .anullsrc(let r, let c, let d),
                    .anoisesrc(_, let r, let c, let d), .aevalsrc(_, let r, let c, let d),
                    .sinc(let r, let c, let d), .hilbert(let r, let c, let d),
                    .afdelaysrc(_, _, let r, let c, let d), .afirsrc(_, _, let r, let c, let d),
                    .afireqsrc(_, let r, let c, let d):
                    (r, c, d)
                default: throw FFmpegError.mediaFailure("lavfi source '\(input.path)' is not audio.")
                }
            let frames = Int(((input.durationSeconds ?? dur) * Double(srcRate)).rounded())
            let raw = LavfiGenerator.generateAudioFloatSamples(
                source: src, startSampleFrame: 0, frameCount: frames)
            if srcRate != sampleRate || srcChannels != channels {
                return try resampleFloatSamples(
                    raw,
                    fromRate: srcRate,
                    fromChannels: srcChannels,
                    toRate: sampleRate,
                    toChannels: channels
                )
            }
            return raw
        }

        if let inFmtStr = input.format, let inFmt = AudioSampleFormat(ffmpegFormat: inFmtStr) {
            let rawData = try Data(contentsOf: URL(filePath: input.path))
            return try decodeRawAudioBytes(rawData, format: inFmt)
        }

        if input.format == "wv" || input.format == "wavpack"
            || URL(filePath: input.path).pathExtension.lowercased() == "wv"
        {
            let wvBytes = try Data(contentsOf: URL(filePath: input.path))
            let decoded = try WavPackCodec.decode(wvBytes)
            let raw = decoded.toFloatSamples()
            if decoded.info.sampleRate != sampleRate || decoded.info.channels != channels {
                return try resampleFloatSamples(
                    raw,
                    fromRate: decoded.info.sampleRate,
                    fromChannels: decoded.info.channels,
                    toRate: sampleRate,
                    toChannels: channels
                )
            }
            return raw
        }

        if input.format == "tta" || URL(filePath: input.path).pathExtension.lowercased() == "tta" {
            let ttaBytes = try Data(contentsOf: URL(filePath: input.path))
            let decoded = try TTACodec.decode(ttaBytes)
            let raw = decoded.toFloatSamples()
            if decoded.header.sampleRate != sampleRate || decoded.header.channels != channels {
                return try resampleFloatSamples(
                    raw,
                    fromRate: decoded.header.sampleRate,
                    fromChannels: decoded.header.channels,
                    toRate: sampleRate,
                    toChannels: channels
                )
            }
            return raw
        }

        let asset = AVURLAsset(url: RemuxPipeline.makeAssetURL(from: input.path))
        let tracks = try await asset.load(.tracks)
        guard let track = tracks.first(where: { $0.mediaType == .audio }) else {
            throw FFmpegError.noMatchingStream("0:a:0")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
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
        try AssetReaderGuard.verifyCompleted(reader, context: "audio decode")
        return samples
    }

    private static func decodeWithAVAudioFileFastPath(
        inputPath: String,
        outputFD: FileDescriptor
    ) throws -> Bool {
        guard
            let file = try? AVAudioFile(
                forReading: URL(filePath: inputPath),
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
        else {
            return false
        }

        guard file.fileFormat.sampleRate == file.processingFormat.sampleRate,
            file.fileFormat.channelCount == file.processingFormat.channelCount
        else {
            return false
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536)
        else {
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
        let asbd = descriptions.first.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?
            .pointee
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

        let needsFloatConvert =
            targetFormat == .u8
            || targetFormat == .s8
            || targetFormat == .s24le
            || targetFormat == .s24be
            || targetFormat == .s32be
            || targetFormat == .f32be
            || targetFormat == .f64le
            || targetFormat == .f64be
            || targetFormat == .mulaw
            || targetFormat == .alaw
            || targetFormat == .imaAdpcm
        let decodeAsFloat = !dsp.isIdentity || needsFloatConvert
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
        let bytesPerFrame =
            max(1, actualChannels)
            * (decodeAsFloat ? MemoryLayout<Float>.size : (targetFormat.bitDepth / 8))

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
                        var chunkFrames = byteCount / bytesPerFrame
                        var writeBytes = byteCount
                        if let maxFrames = job.maxAudioFrames, framesEmitted + chunkFrames > maxFrames {
                            chunkFrames = max(0, maxFrames - framesEmitted)
                            writeBytes = chunkFrames * bytesPerFrame
                        }
                        if writeBytes > 0 {
                            try RawPixelPipeline.writeAll(
                                UnsafeRawBufferPointer(start: mData, count: writeBytes), to: outputFD)
                            framesEmitted += chunkFrames
                        }
                    } else {
                        let sampleCount = byteCount / MemoryLayout<Float>.size
                        let floatPtr = mData.assumingMemoryBound(to: Float.self)
                        if dsp.isIdentity {
                            var chunkFrames = sampleCount / max(1, actualChannels)
                            if let maxFrames = job.maxAudioFrames, framesEmitted + chunkFrames > maxFrames {
                                chunkFrames = max(0, maxFrames - framesEmitted)
                            }
                            let limitedSamples = chunkFrames * max(1, actualChannels)
                            if limitedSamples > 0 {
                                try writeConvertedFloatSamples(
                                    floatPtr: floatPtr,
                                    sampleCount: limitedSamples,
                                    volumeGain: 1.0,
                                    targetFormat: targetFormat,
                                    scratch: &scratch,
                                    outputFD: outputFD
                                )
                                framesEmitted += chunkFrames
                            }
                        } else {
                            var samples = Array(UnsafeBufferPointer(start: floatPtr, count: sampleCount))
                            dsp.process(&samples)
                            var chunkFrames = samples.count / max(1, actualChannels)
                            if let maxFrames = job.maxAudioFrames, framesEmitted + chunkFrames > maxFrames {
                                chunkFrames = max(0, maxFrames - framesEmitted)
                                samples = Array(samples.prefix(chunkFrames * actualChannels))
                            }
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
                                framesEmitted += chunkFrames
                            }
                        }
                    }
                }
            }
        }
        var tail = dsp.flush()
        if let maxFrames = job.maxAudioFrames, framesEmitted < maxFrames {
            let tailFrames = min(tail.count / max(1, actualChannels), maxFrames - framesEmitted)
            tail = Array(tail.prefix(tailFrames * max(1, actualChannels)))
        } else if job.maxAudioFrames != nil {
            tail = []
        }
        if !tail.isEmpty {
            try tail.withUnsafeBufferPointer { buf in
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

        if job.maxAudioFrames == nil {
            try AssetReaderGuard.verifyCompleted(reader, context: "AVAssetReader audio decoding")
        } else if reader.status == .failed {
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
        guard
            ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &propSize, &fileASBD)
                == noErr
        else {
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
        guard
            ExtAudioFileSetProperty(
                file,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &clientASBD
            ) == noErr
        else {
            return false
        }

        if let start = job.startTimeSeconds, start > 0 {
            let startFrame = Int64((start * fileASBD.mSampleRate).rounded())
            ExtAudioFileSeek(file, startFrame)
        }

        let maxOutputFrames: Int64? =
            if let dur = job.durationSeconds {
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
        var framesEmitted = 0

        while true {
            if let maxPCMFrames = job.maxAudioFrames, framesEmitted >= maxPCMFrames { break }
            var toRead = chunkFrames
            if let maxFrames = maxOutputFrames {
                let remaining = maxFrames - totalFramesRead
                if remaining <= 0 { break }
                toRead = UInt32(min(Int64(chunkFrames), remaining))
            }
            if let maxPCMFrames = job.maxAudioFrames {
                toRead = min(toRead, UInt32(max(0, maxPCMFrames - framesEmitted)))
            }
            if toRead == 0 { break }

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
                framesEmitted += Int(frameCount)
            } else {
                var samples = Array(UnsafeBufferPointer(start: floatPtr, count: sampleCount))
                dsp.process(&samples)
                if !samples.isEmpty {
                    let outCount = samples.count / max(1, Int(outChannels))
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
                    framesEmitted += outCount
                }
            }
            totalFramesRead += Int64(frameCount)
        }
        var tail = dsp.flush()
        if let maxPCMFrames = job.maxAudioFrames, framesEmitted < maxPCMFrames {
            let tailFrames = min(tail.count / max(1, Int(outChannels)), maxPCMFrames - framesEmitted)
            tail = Array(tail.prefix(tailFrames * max(1, Int(outChannels))))
        } else if job.maxAudioFrames != nil {
            tail = []
        }
        if !tail.isEmpty {
            try tail.withUnsafeBufferPointer { buf in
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
        case .f32be:
            scratch.i32.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                scratch.i32[i] = Int32(bitPattern: scratch.scaled[i].bitPattern.bigEndian)
            }
            try RawPixelPipeline.writeAll(scratch.i32.span.bytes, to: outputFD)
        case .f64le:
            scratch.f64.resize(count: sampleCount, defaultValue: 0)
            vDSP.convertElements(of: scratch.scaled, to: &scratch.f64)
            try RawPixelPipeline.writeAll(scratch.f64.span.bytes, to: outputFD)
        case .f64be:
            scratch.f64.resize(count: sampleCount, defaultValue: 0)
            vDSP.convertElements(of: scratch.scaled, to: &scratch.f64)
            var beBits = [UInt64](repeating: 0, count: sampleCount)
            for i in 0..<sampleCount {
                beBits[i] = scratch.f64[i].bitPattern.bigEndian
            }
            try RawPixelPipeline.writeAll(beBits.span.bytes, to: outputFD)
        case .u8:
            scratch.u8.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(scratch.scaled[i], -1.0), 1.0)
                scratch.u8[i] = UInt8(clamped * 127.0 + 128.0)
            }
            try RawPixelPipeline.writeAll(scratch.u8.span.bytes, to: outputFD)
        case .s8:
            scratch.u8.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(scratch.scaled[i], -1.0), 1.0)
                let signed = Int8((clamped * 127.0).rounded())
                scratch.u8[i] = UInt8(bitPattern: signed)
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
        case .s24le, .s24be:
            scratch.u8.resize(count: sampleCount * 3, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(Double(scratch.scaled[i]), -1.0), 1.0)
                let v = Int32((clamped * 8_388_607.0).rounded())
                let base = i * 3
                if targetFormat == .s24be {
                    scratch.u8[base] = UInt8(truncatingIfNeeded: v >> 16)
                    scratch.u8[base + 1] = UInt8(truncatingIfNeeded: v >> 8)
                    scratch.u8[base + 2] = UInt8(truncatingIfNeeded: v)
                } else {
                    scratch.u8[base] = UInt8(truncatingIfNeeded: v)
                    scratch.u8[base + 1] = UInt8(truncatingIfNeeded: v >> 8)
                    scratch.u8[base + 2] = UInt8(truncatingIfNeeded: v >> 16)
                }
            }
            try RawPixelPipeline.writeAll(scratch.u8.span.bytes, to: outputFD)
        case .s32le, .s32be:
            scratch.i32.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(Double(scratch.scaled[i]), -1.0), 1.0)
                let val = Int32((clamped * 2_147_483_647.0).rounded())
                scratch.i32[i] = (targetFormat == .s32be) ? val.bigEndian : val.littleEndian
            }
            try RawPixelPipeline.writeAll(scratch.i32.span.bytes, to: outputFD)
        case .mulaw:
            scratch.u8.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(scratch.scaled[i], -1.0), 1.0)
                scratch.u8[i] = PureSwiftAudioCodecs.encodeMuLawSample(Int16((clamped * 32767.0).rounded()))
            }
            try RawPixelPipeline.writeAll(scratch.u8.span.bytes, to: outputFD)
        case .alaw:
            scratch.u8.resize(count: sampleCount, defaultValue: 0)
            for i in 0..<sampleCount {
                let clamped = min(max(scratch.scaled[i], -1.0), 1.0)
                scratch.u8[i] = PureSwiftAudioCodecs.encodeALawSample(Int16((clamped * 32767.0).rounded()))
            }
            try RawPixelPipeline.writeAll(scratch.u8.span.bytes, to: outputFD)
        case .imaAdpcm:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                let clamped = min(max(scratch.scaled[i], -1.0), 1.0)
                return Int16((clamped * 32767.0).rounded())
            }
            let encoded = PureSwiftAudioCodecs.encodeIMAADPCM(pcm16)
            try encoded.withUnsafeBytes { raw in
                try RawPixelPipeline.writeAll(raw, to: outputFD)
            }
        case .u16le, .u16be:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                Int16((min(max(scratch.scaled[i], -1.0), 1.0) * 32767.0).rounded())
            }
            let encoded =
                targetFormat == .u16le
                ? AdditionalCodecs.encodeU16LE(pcm16) : V10Codecs.encodeU16BE(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .u24le, .u24be:
            let pcm24 = (0..<sampleCount).map { i -> Int32 in
                Int32((min(max(Double(scratch.scaled[i]), -1.0), 1.0) * 8_388_607.0).rounded())
            }
            let encoded =
                targetFormat == .u24le
                ? V09Codecs.encodeU24LE(pcm24) : V10Codecs.encodeU24BE(pcm24)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .u32le, .u32be:
            let pcm32 = (0..<sampleCount).map { i -> Int32 in
                Int32((min(max(Double(scratch.scaled[i]), -1.0), 1.0) * 2_147_483_647.0).rounded())
            }
            let encoded =
                targetFormat == .u32le
                ? V09Codecs.encodeU32LE(pcm32) : V10Codecs.encodeU32BE(pcm32)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .f16le:
            let encoded = UniversalCodecs.encodeFloat16LE(Array(scratch.scaled.prefix(sampleCount)))
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .f24le:
            let encoded = V13CodecsAndFormats.encodeFloat24LE(Array(scratch.scaled.prefix(sampleCount)))
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .s24daud:
            let pcm24 = (0..<sampleCount).map { i -> Int32 in
                Int32((min(max(Double(scratch.scaled[i]), -1.0), 1.0) * 8_388_607.0).rounded())
            }
            let encoded = V13CodecsAndFormats.encodeS24DAUD(pcm24)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .msAdpcm:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                Int16((min(max(scratch.scaled[i], -1.0), 1.0) * 32767.0).rounded())
            }
            let encoded = AdditionalCodecs.encodeMSADPCMMono(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .yamahaAdpcm:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                Int16((min(max(scratch.scaled[i], -1.0), 1.0) * 32767.0).rounded())
            }
            let encoded = V10Codecs.encodeYamahaADPCM(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .roqDpcm:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                Int16((min(max(scratch.scaled[i], -1.0), 1.0) * 32767.0).rounded())
            }
            let encoded = V08Codecs.encodeRoQDPCMMono(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .dfpwm:
            let pcm8 = (0..<sampleCount).map { i -> Int8 in
                Int8((min(max(scratch.scaled[i], -1.0), 1.0) * 127.0).rounded())
            }
            let encoded = UniversalCodecs.encodeDFPWM(pcm8)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .g726:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                Int16((min(max(scratch.scaled[i], -1.0), 1.0) * 32767.0).rounded())
            }
            let encoded = V13CodecsAndFormats.encodeADPCMG726FourBit(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .g722:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                Int16((min(max(scratch.scaled[i], -1.0), 1.0) * 32767.0).rounded())
            }
            let encoded = G722Codec.encode(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .vidc:
            let pcm16 = (0..<sampleCount).map { i -> Int16 in
                Int16((min(max(scratch.scaled[i], -1.0), 1.0) * 32767.0).rounded())
            }
            let encoded = V17AppleFrameworkCodecs.encodePCMVIDC(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .g726le:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeADPCMG726LE(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .s64le, .s64be:
            let pcm64 = (0..<sampleCount).map {
                Int64((Double(min(max(scratch.scaled[$0], -1.0), 1.0)) * Double(Int64.max / 2)).rounded())
            }
            let encoded = V18Codecs.encodePCMS64(pcm64, littleEndian: targetFormat == .s64le)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .dsdMSBF, .dsdLSBF:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeDSDMSBF(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .adxRaw:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeADPCMADX(pcm16, sampleRate: 8_000, channels: 1)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .argoRaw:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeADPCMArgo(pcm16, channels: 1)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .imaSSI, .imaALP, .imaAPM:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeADPCMIMAHighNibble(pcm16, channels: 1)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .imaWS:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeADPCMIMAWS(pcm16, channels: 1)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .swfAdpcm:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeADPCMSWF(pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .comfortNoise:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V18Codecs.encodeComfortNoise(samples: pcm16)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .sbc:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V19AudioCodecs.encodeSBC(samples: pcm16, sampleRate: 48_000, channels: 1)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .aptx, .aptxHD:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V19AudioCodecs.encodeAptX(pcm16, hd: targetFormat == .aptxHD)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        case .mp2Raw:
            let pcm16 = (0..<sampleCount).map { Int16((min(max(scratch.scaled[$0], -1.0), 1.0) * 32767.0).rounded()) }
            let encoded = V19AudioCodecs.encodeMP2(samples: pcm16, sampleRate: 48_000, channels: 1)
            try encoded.withUnsafeBytes { try RawPixelPipeline.writeAll($0, to: outputFD) }
        }
    }

    public static func decodeRawAudioBytes(_ data: Data, format: AudioSampleFormat) throws -> [Float] {
        switch format {
        case .u8:
            return data.map { (Float($0) - 128.0) / 128.0 }
        case .s8:
            return data.map { Float(Int8(bitPattern: $0)) / 128.0 }
        case .s16le, .s16be:
            let n = data.count / 2
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let raw =
                    format == .s16le
                    ? (UInt16(data[i * 2]) | (UInt16(data[i * 2 + 1]) << 8))
                    : ((UInt16(data[i * 2]) << 8) | UInt16(data[i * 2 + 1]))
                out[i] = Float(Int16(bitPattern: raw)) / 32768.0
            }
            return out
        case .u16le:
            return AdditionalCodecs.decodeU16LE(data).map { Float($0) / 32768.0 }
        case .u16be:
            return V10Codecs.decodeU16BE(data).map { Float($0) / 32768.0 }
        case .s24le, .s24be:
            let n = data.count / 3
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                var v: UInt32 =
                    format == .s24le
                    ? (UInt32(data[i * 3]) | (UInt32(data[i * 3 + 1]) << 8) | (UInt32(data[i * 3 + 2]) << 16))
                    : ((UInt32(data[i * 3]) << 16) | (UInt32(data[i * 3 + 1]) << 8) | UInt32(data[i * 3 + 2]))
                if (v & 0x800000) != 0 { v |= 0xFF00_0000 }
                out[i] = Float(Int32(bitPattern: v)) / 8_388_608.0
            }
            return out
        case .u24le:
            return V09Codecs.decodeU24LE(data).map { Float($0) / 8_388_608.0 }
        case .u24be:
            return V10Codecs.decodeU24BE(data).map { Float($0) / 8_388_608.0 }
        case .s24daud:
            return V13CodecsAndFormats.decodeS24DAUD(data).map { Float($0) / 8_388_608.0 }
        case .s32le, .s32be:
            let n = data.count / 4
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let raw: UInt32 =
                    format == .s32le
                    ? (UInt32(data[i * 4]) | (UInt32(data[i * 4 + 1]) << 8)
                        | (UInt32(data[i * 4 + 2]) << 16) | (UInt32(data[i * 4 + 3]) << 24))
                    : ((UInt32(data[i * 4]) << 24) | (UInt32(data[i * 4 + 1]) << 16)
                        | (UInt32(data[i * 4 + 2]) << 8) | UInt32(data[i * 4 + 3]))
                out[i] = Float(Double(Int32(bitPattern: raw)) / 2_147_483_648.0)
            }
            return out
        case .u32le:
            return V09Codecs.decodeU32LE(data).map { Float(Double($0) / 2_147_483_648.0) }
        case .u32be:
            return V10Codecs.decodeU32BE(data).map { Float(Double($0) / 2_147_483_648.0) }
        case .f16le:
            return UniversalCodecs.decodeFloat16LE(data)
        case .f24le:
            return V13CodecsAndFormats.decodeFloat24LE(data)
        case .f32le, .f32be:
            let n = data.count / 4
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let raw: UInt32 =
                    format == .f32le
                    ? (UInt32(data[i * 4]) | (UInt32(data[i * 4 + 1]) << 8)
                        | (UInt32(data[i * 4 + 2]) << 16) | (UInt32(data[i * 4 + 3]) << 24))
                    : ((UInt32(data[i * 4]) << 24) | (UInt32(data[i * 4 + 1]) << 16)
                        | (UInt32(data[i * 4 + 2]) << 8) | UInt32(data[i * 4 + 3]))
                out[i] = Float(bitPattern: raw)
            }
            return out
        case .f64le, .f64be:
            let n = data.count / 8
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                var bits: UInt64 = 0
                for b in 0..<8 {
                    let byte = UInt64(data[i * 8 + b])
                    bits |= format == .f64le ? (byte << (b * 8)) : (byte << ((7 - b) * 8))
                }
                out[i] = Float(Double(bitPattern: bits))
            }
            return out
        case .mulaw:
            return data.map { Float(PureSwiftAudioCodecs.decodeMuLawSample($0)) / 32768.0 }
        case .alaw:
            return data.map { Float(PureSwiftAudioCodecs.decodeALawSample($0)) / 32768.0 }
        case .imaAdpcm:
            return PureSwiftAudioCodecs.decodeIMAADPCM(data).map { Float($0) / 32768.0 }
        case .msAdpcm:
            return try AdditionalCodecs.decodeMSADPCMMono(data).map { Float($0) / 32768.0 }
        case .yamahaAdpcm:
            return V10Codecs.decodeYamahaADPCM(data).map { Float($0) / 32768.0 }
        case .roqDpcm:
            return V08Codecs.decodeRoQDPCMMono(data).map { Float($0) / 32768.0 }
        case .dfpwm:
            return UniversalCodecs.decodeDFPWM(data).map { Float($0) / 128.0 }
        case .g726:
            return V13CodecsAndFormats.decodeADPCMG726FourBit(data).map { Float($0) / 32768.0 }
        case .g722:
            return G722Codec.decode(data).map { Float($0) / 32768.0 }
        case .vidc:
            return V17AppleFrameworkCodecs.decodePCMVIDC(data).map { Float($0) / 32768.0 }
        case .g726le:
            return V18Codecs.decodeADPCMG726LE(data).map { Float($0) / 32768.0 }
        case .s64le, .s64be:
            return V18Codecs.decodePCMS64(data, littleEndian: format == .s64le).map {
                Float(Double($0) / Double(Int64.max / 2))
            }
        case .dsdMSBF:
            return V18Codecs.decodeDSD(data, lsbf: false).map { Float($0) / 32768.0 }
        case .dsdLSBF:
            return V18Codecs.decodeDSD(data, lsbf: true).map { Float($0) / 32768.0 }
        case .adxRaw:
            return V18Codecs.decodeADPCMADX(data, sampleRate: 8_000, channels: 1).map { Float($0) / 32768.0 }
        case .argoRaw:
            return V18Codecs.decodeADPCMArgo(data, channels: 1).map { Float($0) / 32768.0 }
        case .imaSSI, .imaALP, .imaAPM:
            return V18Codecs.decodeADPCMIMAHighNibble(data, channels: 1).map { Float($0) / 32768.0 }
        case .imaWS:
            return V18Codecs.decodeADPCMIMAWS(data, channels: 1).map { Float($0) / 32768.0 }
        case .swfAdpcm:
            return V18Codecs.decodeADPCMSWF(data).map { Float($0) / 32768.0 }
        case .comfortNoise:
            return V18Codecs.decodeComfortNoise(data).map { Float($0) / 32768.0 }
        case .sbc:
            return (try V19AudioCodecs.decodeSBC(data)).samples.map { Float($0) / 32768.0 }
        case .aptx:
            return V19AudioCodecs.decodeAptX(data, hd: false).map { Float($0) / 32768.0 }
        case .aptxHD:
            return V19AudioCodecs.decodeAptX(data, hd: true).map { Float($0) / 32768.0 }
        case .mp2Raw:
            return (try V17AppleFrameworkCodecs.decodeMPEGAudioLayer1Or2(data)).samples
        }
    }

    public static func resampleFloatSamples(
        _ samples: [Float],
        fromRate: Int,
        fromChannels: Int,
        toRate: Int,
        toChannels: Int
    ) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        if fromRate == toRate && fromChannels == toChannels { return samples }

        guard
            let srcFmt = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(fromRate),
                channels: AVAudioChannelCount(fromChannels),
                interleaved: true
            ),
            let dstFmt = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(toRate),
                channels: AVAudioChannelCount(toChannels),
                interleaved: true
            ),
            let converter = AVAudioConverter(from: srcFmt, to: dstFmt)
        else {
            throw FFmpegError.mediaFailure(
                "Failed to initialize AVAudioConverter (\(fromRate)Hz/\(fromChannels)ch -> \(toRate)Hz/\(toChannels)ch)."
            )
        }

        let inFrames = AVAudioFrameCount(samples.count / max(1, fromChannels))
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: inFrames) else {
            return samples
        }
        inBuf.frameLength = inFrames
        if let mData = inBuf.audioBufferList.pointee.mBuffers.mData {
            samples.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                memcpy(mData, base, samples.count * MemoryLayout<Float>.size)
            }
        }

        let estOutFrames =
            AVAudioFrameCount(ceil(Double(inFrames) * Double(toRate) / Double(fromRate))) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: estOutFrames) else {
            return samples
        }

        var error: NSError?
        var provided = false
        converter.convert(to: outBuf, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .endOfStream
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inBuf
        }
        if let error {
            throw error
        }

        let outFrames = Int(outBuf.frameLength)
        let outCount = outFrames * toChannels
        guard outCount > 0, let outData = outBuf.audioBufferList.pointee.mBuffers.mData else {
            return []
        }
        let ptr = outData.assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: ptr, count: outCount))
    }

    public static func snapOpusSampleRate(_ requestedRate: Int) -> Int {
        let supported = [8_000, 12_000, 16_000, 24_000, 48_000]
        return supported.min(by: { abs($0 - requestedRate) < abs($1 - requestedRate) }) ?? 48_000
    }

    public static func selectAudioTracks(from tracks: [AVAssetTrack], maps: [String]) throws
        -> [AVAssetTrack]
    {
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
        case "aac_he": kAudioFormatMPEG4AAC_HE
        case "alac": kAudioFormatAppleLossless
        case "flac": kAudioFormatFLAC
        case "opus": kAudioFormatOpus
        case "pcm_mulaw", "mulaw": kAudioFormatULaw
        case "pcm_alaw", "alaw": kAudioFormatALaw
        case "pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s24be",
            "pcm_s32le", "pcm_s32be", "pcm_f32le", "pcm_f32be",
            "pcm_f64le", "pcm_f64be", "pcm_u8", "pcm_s8":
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
        let resolvedRate = (formatID == kAudioFormatOpus) ? snapOpusSampleRate(sampleRate) : sampleRate

        if formatID == kAudioFormatLinearPCM {
            let fmt = AudioSampleFormat(ffmpegFormat: lower) ?? .s16le
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Double(resolvedRate),
                AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: fmt.bitDepth,
                AVLinearPCMIsFloatKey: fmt.isFloat,
                AVLinearPCMIsBigEndianKey: fmt.isBigEndian,
                AVLinearPCMIsNonInterleaved: false,
            ]
        }

        var settings: [String: any Sendable] = [
            AVFormatIDKey: formatID,
            AVSampleRateKey: Double(resolvedRate),
            AVNumberOfChannelsKey: channels,
        ]
        if formatID == kAudioFormatAppleLossless || formatID == kAudioFormatFLAC {
            settings[AVEncoderBitDepthHintKey] = 16
        }
        if formatID == kAudioFormatMPEG4AAC || formatID == kAudioFormatMPEG4AAC_HE
            || formatID == kAudioFormatOpus
        {
            settings[AVEncoderBitRateKey] = bitrate ?? 128_000
        }
        return settings
    }
}

extension Array {
    fileprivate mutating func resize(count newCount: Int, defaultValue: Element) {
        if count < newCount {
            append(contentsOf: repeatElement(defaultValue, count: newCount - count))
        } else if count > newCount {
            removeLast(count - newCount)
        }
    }
}
