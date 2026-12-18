import AVFoundation
import Accelerate
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import System
import VideoToolbox

public enum TranscodePipeline {
    public final class NormalizedJobScope {
        public let inputs: [InputSpec]
        private let tempDirs: [URL]
        private let spooledInputs: [PipeInputSpooler.SpooledFile]

        private init(
            inputs: [InputSpec], tempDirs: [URL], spooledInputs: [PipeInputSpooler.SpooledFile]
        ) {
            self.inputs = inputs
            self.tempDirs = tempDirs
            self.spooledInputs = spooledInputs
        }

        public func cleanup() {
            for s in spooledInputs { s.cleanup() }
            for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        }

        public static func prepare(
            inputs: [InputSpec],
            stageTTAAsWAV: Bool = true
        ) async throws -> NormalizedJobScope {
            var normalized: [InputSpec] = []
            var tempDirs: [URL] = []
            var spooled: [PipeInputSpooler.SpooledFile] = []

            do {
                for (idx, rawInput) in inputs.enumerated() {
                    var input = rawInput
                    if let fmt = input.format {
                        input.format = Capabilities.normalizeFormatAlias(fmt)
                    }

                    if let resolved = try await ProtocolIO.resolveInput(input.path) {
                        if let dir = resolved.tempDir { tempDirs.append(dir) }
                        input.path = resolved.path
                    }

                    if (input.path == "-" || input.path == "pipe:0") && input.format != "rawvideo" {
                        let s = try PipeInputSpooler.spoolStandardInput(formatHint: input.format)
                        spooled.append(s)
                        input.path = s.url.path(percentEncoded: false)
                    }

                    let effFmt = (input.format ?? URL(filePath: input.path).pathExtension).lowercased()
                    let isNonAVContainer = ["mkv", "webm", "ts", "m2ts", "mpegts"].contains(effFmt)
                    if isNonAVContainer && input.format != "rawvideo" && input.format != "lavfi"
                        && input.format != "image2"
                    {
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-in-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)

                        let stagedMOV = dir.appending(component: "normalized.mov").path(percentEncoded: false)
                        var demuxJob = TranscodeJob(inputPath: input.path, outputPath: stagedMOV)
                        demuxJob.inputFormat = effFmt
                        demuxJob.outputFormat = "mov"
                        demuxJob.overwriteExisting = true
                        if effFmt == "mkv" || effFmt == "webm" {
                            try await MatroskaContainer.remuxToAVFoundation(job: demuxJob)
                        } else {
                            try await MpegTSContainer.remuxToAVFoundation(job: demuxJob)
                        }
                        input.path = stagedMOV
                        input.format = nil
                    } else if (effFmt == "y4m" || effFmt == "yuv4mpegpipe") && input.format != "rawvideo"
                        && input.format != "lavfi"
                    {
                        let rawY4M = try Data(contentsOf: URL(filePath: input.path))
                        let (hdr, frames) = try AdditionalFormats.parseY4M(rawY4M)
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-y4m-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        let rawPath = dir.appending(component: "frames.yuv")
                        var joined = Data(capacity: frames.reduce(0) { $0 + $1.count })
                        for f in frames { joined.append(f) }
                        try joined.write(to: rawPath)
                        input.path = rawPath.path(percentEncoded: false)
                        input.format = "rawvideo"
                        input.dimensions = try VideoDimensions(width: hdr.width, height: hdr.height)
                        input.pixelFormat = hdr.colorspace == "mono" ? .gray : .yuv420p
                        input.frameRate = Double(hdr.fpsNum) / Double(max(1, hdr.fpsDen))
                    } else if stageTTAAsWAV && effFmt == "tta" && input.format != "rawvideo"
                        && input.format != "lavfi"
                    {
                        let ttaData = try Data(contentsOf: URL(filePath: input.path))
                        let decoded = try TTACodec.decode(ttaData)
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-tta-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        let wavURL = dir.appending(component: "normalized.wav")
                        try decoded.toWAVData().write(to: wavURL)
                        input.path = wavURL.path(percentEncoded: false)
                        input.format = nil
                    } else if stageTTAAsWAV && (effFmt == "wv" || effFmt == "wavpack")
                        && input.format != "rawvideo" && input.format != "lavfi"
                    {
                        let wvData = try Data(contentsOf: URL(filePath: input.path))
                        let decoded = try WavPackCodec.decode(wvData)
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-wv-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        let wavURL = dir.appending(component: "normalized.wav")
                        try decoded.toWAVData().write(to: wavURL)
                        input.path = wavURL.path(percentEncoded: false)
                        input.format = nil
                    } else if effFmt == "avi" && input.format != "rawvideo" && input.format != "lavfi",
                        let aviInfo = try? AVIContainer.parse(url: URL(filePath: input.path)),
                        aviInfo.videoFourCC.uppercased() == "HFYU"
                    {
                        let aviData = try Data(contentsOf: URL(filePath: input.path))
                        let decoded = try HuffYUVCodec.decodeAVI(aviData)
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-hfyu-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        let rawPath = dir.appending(component: "frames.bgra")
                        var joined = Data()
                        for frameBGRA in decoded.framesBGRA {
                            joined.append(contentsOf: frameBGRA)
                        }
                        try joined.write(to: rawPath)
                        input.path = rawPath.path(percentEncoded: false)
                        input.format = "rawvideo"
                        input.dimensions = try VideoDimensions(width: decoded.width, height: decoded.height)
                        input.pixelFormat = .bgra
                        input.frameRate = decoded.fps
                    } else if [
                        "w64", "sox", "ircam", "nist", "nistsphere", "voc", "avr", "pvf", "ilbc", "amr", "amrnb",
                        "amrwb", "ac3", "eac3", "mp1", "mp2", "adx", "ast", "rso", "kvag", "alp", "apm", "argo_asf",
                        "wsaud", "qoa", "dsf", "epaf", "brstm", "bfstm", "daud",
                        "vag", "svag", "ads", "vpk", "xvag", "msf", "rsd", "apc", "derf", "wady", "sol", "wve", "xa", "sbg", "sds", "sbc",
                    ].contains(effFmt)
                        && input.format != "rawvideo" && input.format != "lavfi"
                    {
                        let rawData = try Data(contentsOf: URL(filePath: input.path))
                        let decoded: V17RawESAndAudioContainers.DecodedAudio
                        switch effFmt {
                        case "w64": decoded = try V17RawESAndAudioContainers.decodeW64(rawData)
                        case "sox": decoded = try V17RawESAndAudioContainers.decodeSoX(rawData)
                        case "ircam": decoded = try V17RawESAndAudioContainers.decodeIRCAM(rawData)
                        case "nist", "nistsphere": decoded = try V17RawESAndAudioContainers.decodeNIST(rawData)
                        case "voc": decoded = try V17RawESAndAudioContainers.decodeVOC(rawData)
                        case "avr": decoded = try V17RawESAndAudioContainers.decodeAVR(rawData)
                        case "pvf": decoded = try V17RawESAndAudioContainers.decodePVF(rawData)
                        case "adx": decoded = try V18FormatsAndContainers.decodeADX(rawData)
                        case "ast": decoded = try V18FormatsAndContainers.decodeAST(rawData)
                        case "rso": decoded = try V18FormatsAndContainers.decodeRSO(rawData)
                        case "kvag": decoded = try V18FormatsAndContainers.decodeKVAG(rawData)
                        case "alp": decoded = try V18FormatsAndContainers.decodeALP(rawData)
                        case "apm": decoded = try V18FormatsAndContainers.decodeAPM(rawData)
                        case "argo_asf": decoded = try V18FormatsAndContainers.decodeArgoASF(rawData)
                        case "wsaud": decoded = try V18FormatsAndContainers.decodeWSAUD(rawData)
                        case "qoa": decoded = try V18Codecs.decodeQOA(rawData)
                        case "dsf": decoded = try V18FormatsAndContainers.decodeDSF(rawData)
                        case "epaf": decoded = try V18FormatsAndContainers.decodeEPAF(rawData)
                        case "brstm", "bfstm": decoded = try V18FormatsAndContainers.decodeBRSTMOrBFSTM(rawData)
                        case "vag": decoded = try V19Containers.decodeVAG(rawData)
                        case "svag": decoded = try V19Containers.decodeSVAG(rawData)
                        case "ads", "vpk", "xvag", "msf", "rsd":
                            decoded = try V19Containers.decodePS2AudioContainer(rawData, format: effFmt)
                        case "apc": decoded = try V19Containers.decodeAPC(rawData)
                        case "derf": decoded = try V19Containers.decodeDERF(rawData)
                        case "wady": decoded = try V19Containers.decodeWADY(rawData)
                        case "sol": decoded = try V19Containers.decodeSOL(rawData)
                        case "wve": decoded = try V19Containers.decodeWVE(rawData)
                        case "xa": decoded = try V19Containers.decodeXA(rawData)
                        case "sbg":
                            decoded = try V19Containers.decodeSBGScript(String(decoding: rawData, as: UTF8.self))
                        case "sds": decoded = try V19Containers.decodeSDS(rawData)
                        case "sbc": decoded = try V19AudioCodecs.decodeSBC(rawData)
                        case "daud":
                            let s24 = try V18FormatsAndContainers.decodeDAUD(rawData)
                            let i16 = s24.map { Int16(clamping: Int($0 >> 8)) }
                            decoded = .init(samples: i16, sampleRate: 96_000, channels: 6)
                        case "ilbc":
                            let r = try V17AppleFrameworkCodecs.decodeILBCFile(rawData)
                            let i16 = r.samples.map { Int16(clamping: Int((max(-1, min(1, $0)) * 32767).rounded())) }
                            decoded = .init(samples: i16, sampleRate: r.sampleRate, channels: r.channels)
                        case "amr", "amrnb", "amrwb":
                            let r = try V17AppleFrameworkCodecs.decodeAMRFile(rawData)
                            let i16 = r.samples.map { Int16(clamping: Int((max(-1, min(1, $0)) * 32767).rounded())) }
                            decoded = .init(samples: i16, sampleRate: r.sampleRate, channels: r.channels)
                        case "ac3", "eac3":
                            let r = try V17RawESAndAudioContainers.decodeAC3OrEAC3(rawData)
                            let i16 = r.samples.map { Int16(clamping: Int((max(-1, min(1, $0)) * 32767).rounded())) }
                            decoded = .init(samples: i16, sampleRate: r.sampleRate, channels: r.channels)
                        default:  // mp1, mp2
                            let r = try V17AppleFrameworkCodecs.decodeMPEGAudioLayer1Or2(rawData)
                            let i16 = r.samples.map { Int16(clamping: Int((max(-1, min(1, $0)) * 32767).rounded())) }
                            decoded = .init(samples: i16, sampleRate: r.sampleRate, channels: r.channels)
                        }
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-\(effFmt)-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        let wavURL = dir.appending(component: "normalized.wav")
                        try decoded.toWAVData().write(to: wavURL)
                        input.path = wavURL.path(percentEncoded: false)
                        input.format = nil
                    } else if ["h264", "264", "hevc", "265", "h265"].contains(effFmt)
                        && input.format != "rawvideo" && input.format != "lavfi"
                    {
                        let rawData = try Data(contentsOf: URL(filePath: input.path))
                        let isHEVC = ["hevc", "265", "h265"].contains(effFmt)
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-es-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        let movURL = dir.appending(component: "normalized.mov")
                        try await V17RawESAndAudioContainers.demuxAnnexBToMOV(
                            annexBData: rawData, outputMOV: movURL, isHEVC: isHEVC, fps: input.frameRate ?? 25.0)
                        input.path = movURL.path(percentEncoded: false)
                        input.format = nil
                    } else if (effFmt == "hls" || effFmt == "m3u8") && input.format != "rawvideo"
                        && input.format != "lavfi"
                    {
                        let (assembled, isFMP4) = try V18FormatsAndContainers.assembleLocalHLSSegments(
                            playlistURL: URL(filePath: input.path))
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-hls-in-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        if isFMP4 {
                            let mp4URL = dir.appending(component: "hls_assembled.mp4")
                            try assembled.write(to: mp4URL)
                            input.path = mp4URL.path(percentEncoded: false)
                            input.format = nil
                        } else {
                            let tsURL = dir.appending(component: "hls_assembled.ts")
                            try assembled.write(to: tsURL)
                            let movURL = dir.appending(component: "hls_normalized.mov")
                            var demuxJob = TranscodeJob(
                                inputPath: tsURL.path(percentEncoded: false),
                                outputPath: movURL.path(percentEncoded: false))
                            demuxJob.inputFormat = "mpegts"
                            demuxJob.outputFormat = "mov"
                            demuxJob.overwriteExisting = true
                            try await MpegTSContainer.remuxToAVFoundation(job: demuxJob)
                            input.path = movURL.path(percentEncoded: false)
                            input.format = nil
                        }
                    } else if (effFmt == "filmstrip" || effFmt == "flm" || effFmt == "ser" || effFmt == "pdv" || effFmt == "roq")
                        && input.format != "rawvideo" && input.format != "lavfi"
                    {
                        let rawData = try Data(contentsOf: URL(filePath: input.path))
                        let framesBGRA: [[UInt8]]
                        let w: Int
                        let h: Int
                        let fps: Double
                        if effFmt == "ser" {
                            let dec = try V18FormatsAndContainers.decodeSER(rawData)
                            framesBGRA = dec.framesBGRA; w = dec.width; h = dec.height; fps = 25.0
                        } else if effFmt == "pdv" {
                            let dec = try V19VideoCodecs.decodePDV(rawData)
                            framesBGRA = dec.framesBGRA; w = dec.width; h = dec.height; fps = Double(dec.fps)
                        } else if effFmt == "roq" {
                            let dec = try V19VideoCodecs.decodeRoQContainer(rawData)
                            framesBGRA = dec.framesBGRA; w = dec.width; h = dec.height; fps = 30.0
                        } else {
                            let dec = try V18FormatsAndContainers.decodeFilmstrip(rawData)
                            framesBGRA = dec.framesBGRA; w = dec.width; h = dec.height; fps = Double(dec.fps)
                        }
                        let dir = FileManager.default.temporaryDirectory
                            .appending(
                                component: "swift-ffmpeg-v18vid-\(idx)-" + UUID().uuidString,
                                directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        tempDirs.append(dir)
                        let rawPath = dir.appending(component: "frames.bgra")
                        var joined = Data()
                        for f in framesBGRA { joined.append(contentsOf: f) }
                        try joined.write(to: rawPath)
                        input.path = rawPath.path(percentEncoded: false)
                        input.format = "rawvideo"
                        input.dimensions = try VideoDimensions(width: w, height: h)
                        input.pixelFormat = .bgra
                        input.frameRate = fps
                    }

                    normalized.append(input)
                }
            } catch {
                for s in spooled { s.cleanup() }
                for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
                throw error
            }

            return NormalizedJobScope(inputs: normalized, tempDirs: tempDirs, spooledInputs: spooled)
        }
    }

    public static func run(job rawJob: TranscodeJob) async throws {
        var job = rawJob
        if let outFmt = job.outputFormat {
            job.outputFormat = Capabilities.normalizeFormatAlias(outFmt)
        }
        job.inputs = job.inputs.map { spec in
            var copy = spec
            if let f = copy.format { copy.format = Capabilities.normalizeFormatAlias(f) }
            return copy
        }

        // 0a. Virtual output protocols (tee:, md5:, sha256:, fd:, file://)
        if ProtocolIO.isInterceptedOutputProtocol(job.outputPath) {
            if job.outputPath.hasPrefix("file://") {
                var unwrapped = job
                unwrapped.outputPath = RemuxPipeline.makeAssetURL(from: job.outputPath).path(percentEncoded: false)
                try await run(job: unwrapped)
                return
            }
            let tempDir = FileManager.default.temporaryDirectory
                .appending(component: "swift-ffmpeg-proto-out-" + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            var fallbackExt = "bin"
            if let fmt = job.outputFormat {
                fallbackExt = fmt
            } else if job.outputPath.hasPrefix("tee:"),
                let firstTarget = job.outputPath.dropFirst(4).split(separator: "|").first
            {
                let e = URL(filePath: String(firstTarget)).pathExtension
                if !e.isEmpty { fallbackExt = e }
            } else if RTMPProtocol.detectScheme(job.outputPath) != nil {
                fallbackExt = "flv"
            } else if job.outputPath.hasPrefix("ftp://") || job.outputPath.hasPrefix("icecast://")
                || job.outputPath.hasPrefix("http://") || job.outputPath.hasPrefix("https://")
                || job.outputPath.hasPrefix("httpproxy://") || job.outputPath.hasPrefix("gopher://")
                || job.outputPath.hasPrefix("gophers://")
            {
                let noQuery = job.outputPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
                let e = URL(filePath: noQuery).pathExtension
                if !e.isEmpty { fallbackExt = e }
            }
            let stagedURL = tempDir.appending(component: "staged.\(fallbackExt)")
            var stagedJob = job
            stagedJob.outputPath = stagedURL.path(percentEncoded: false)
            stagedJob.overwriteExisting = true
            try await run(job: stagedJob)
            let bytes = try Data(contentsOf: stagedURL)
            try await ProtocolIO.dispatchOutputBytes(bytes, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        // 0b. Concat script demuxer (-f concat)
        if job.inputFormat == "concat" && job.inputs.count == 1 {
            let scriptText = try String(contentsOfFile: job.inputPath, encoding: .utf8)
            let entries = AdditionalFormats.parseConcatScript(scriptText)
            guard !entries.isEmpty else {
                throw FFmpegError.invalidArguments("Empty concat script '\(job.inputPath)'")
            }
            let baseDir = URL(filePath: job.inputPath).deletingLastPathComponent()
            let resolvedInputs = entries.map { entry -> InputSpec in
                let p =
                    entry.path.hasPrefix("/")
                    ? entry.path : baseDir.appending(component: entry.path).path(percentEncoded: false)
                var spec = InputSpec(path: p)
                spec.durationSeconds = entry.duration
                return spec
            }
            if resolvedInputs.count == 1 {
                var singleJob = job
                singleJob.inputs = resolvedInputs
                try await run(job: singleJob)
            } else {
                var fcJob = job
                fcJob.inputs = resolvedInputs
                let hasAudioOnly = AudioSampleFormat(ffmpegFormat: job.outputFormat ?? "") != nil
                let n = resolvedInputs.count
                if hasAudioOnly {
                    let pads = (0..<n).map { "[\($0):a]" }.joined()
                    fcJob.filterComplex = "\(pads)concat=n=\(n):v=0:a=1[aout]"
                    fcJob.maps = ["[aout]"]
                } else {
                    let pads = (0..<n).map { "[\($0):v]" }.joined()
                    fcJob.filterComplex = "\(pads)concat=n=\(n):v=1:a=0[vout]"
                    fcJob.maps = ["[vout]"]
                }
                try await FilterComplexPipeline.run(job: fcJob)
            }
            return
        }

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

        // 2. Subtitle conversion or extraction (.srt, .vtt, .ass) when no secondary media muxing
        let inExt = (job.inputFormat ?? URL(filePath: job.inputPath).pathExtension).lowercased()
        let isPureSubtitleOut = SubtitlePipeline.subtitleExtensions.contains(outExt)
        let isPureSubtitleIn =
            SubtitlePipeline.subtitleExtensions.contains(inExt) && job.inputs.count == 1
        if isPureSubtitleIn || isPureSubtitleOut {
            if isPureSubtitleOut {
                let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
                defer { scope.cleanup() }
                var normJob = job
                normJob.inputs = scope.inputs
                try await SubtitlePipeline.run(job: normJob)
            } else {
                try await SubtitlePipeline.run(job: job)
            }
            return
        }

        // 3. Fast single-pass container passthrough remuxing for MKV/TS -> MP4/MOV or MP4/MOV -> MKV/TS/HLS
        let hasNoVideoTransforms =
            (job.videoCodec == nil || job.videoCodec == "copy")
            && job.videoFilterGraph == nil
            && job.outputDimensions == nil
            && job.outputFrameRate == nil
            && job.videoBitrate == nil
            && job.videoQuality == nil
            && job.videoProfile == nil
            && job.videoLevel == nil
            && job.preset == nil
            && job.maxVideoFrames == nil
        let hasNoAudioTransforms =
            (job.audioCodec == nil || job.audioCodec == "copy")
            && job.audioFilterGraph == nil
            && job.sampleRate == nil
            && job.channels == nil
            && job.audioBitrate == nil
            && job.maxAudioFrames == nil
        let hasNoTimingOrMulti =
            job.inputs.count == 1
            && (job.inputs[0].streamLoop ?? 0) == 0
            && job.inputFormat != "lavfi"
            && job.inputFormat != "rawvideo"
            && job.inputFormat != "image2"
            && !ImageFormatPipeline.imageExtensions.contains(inExt)
            && !ImageFormatPipeline.imageExtensions.contains(outExt)
            && outExt != "rawvideo"
            && outExt != "null"
            && job.outputPath != "/dev/null"
            && AudioSampleFormat(ffmpegFormat: outExt) == nil

        if hasNoTimingOrMulti && job.inputPath != "-" && job.inputPath != "pipe:0" {
            if ["mkv", "webm"].contains(inExt) && ["mp4", "mov", "m4a", "m4v"].contains(outExt)
                && (hasNoVideoTransforms || job.videoCodec == nil)
            {
                try await MatroskaContainer.remuxToAVFoundation(job: job)
                return
            }
            if ["ts", "m2ts"].contains(inExt) && ["mp4", "mov", "m4a", "m4v"].contains(outExt)
                && (hasNoVideoTransforms || job.videoCodec == nil)
            {
                try await MpegTSContainer.remuxToAVFoundation(job: job)
                return
            }
            if !["mkv", "webm", "ts", "m2ts"].contains(inExt) {
                if ["mkv", "webm"].contains(outExt) && hasNoVideoTransforms && hasNoAudioTransforms {
                    try await MatroskaContainer.muxFromAsset(job: job)
                    return
                }
                if ["hls", "m3u8"].contains(outExt) && hasNoVideoTransforms && hasNoAudioTransforms {
                    try await MpegTSContainer.muxHLS(job: job)
                    return
                }
                if ["ts", "m2ts"].contains(outExt) && hasNoVideoTransforms && hasNoAudioTransforms {
                    try await MpegTSContainer.muxFromAsset(job: job)
                    return
                }
            }
        }

        // 3b. Network streaming output (udp://, tcp://, rtp://)
        if job.outputPath.hasPrefix("udp://") || job.outputPath.hasPrefix("tcp://")
            || job.outputPath.hasPrefix("rtp://")
        {
            guard let url = URL(string: job.outputPath), let host = url.host, let port = url.port else {
                throw FFmpegError.invalidArguments("Invalid network output URL '\(job.outputPath)'")
            }
            let tempDir = FileManager.default.temporaryDirectory
                .appending(component: "swift-ffmpeg-net-" + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let tsFile = tempDir.appending(component: "stream.ts")
            var tsJob = job
            tsJob.outputPath = tsFile.path(percentEncoded: false)
            tsJob.outputFormat = "ts"
            tsJob.overwriteExisting = true
            try await run(job: tsJob)

            let tsData = try Data(contentsOf: tsFile)
            let isTCP = job.outputPath.hasPrefix("tcp://")
            let isRTP = job.outputPath.hasPrefix("rtp://")
            let packetBytes = 188 * 7  // 1316-byte standard MTU-safe MPEG-TS datagram
            var seq: UInt16 = 0
            var offset = 0
            while offset < tsData.count {
                let end = min(tsData.count, offset + packetBytes)
                let slice = Data(tsData[offset..<end])
                let payload =
                    isRTP
                    ? NetworkStreaming.RTPPacket(
                        payloadType: 33,
                        marker: end == tsData.count,
                        sequenceNumber: seq,
                        timestamp: UInt32(seq) * 3000,
                        ssrc: 0x5357_4646,
                        payload: slice
                    ).encode()
                    : slice
                try await NetworkStreaming.sendDatagram(
                    host: host,
                    port: UInt16(port),
                    useTCP: isTCP,
                    payload: payload
                )
                seq &+= 1
                offset = end
            }
            return
        }

        // 3b. Pure-Swift HuffYUV lossless AVI muxer
        if job.videoCodec?.lowercased() == "huffyuv" {
            try await runHuffYUVMuxer(job: job)
            return
        }

        // 4. Target container staging when outputting .mkv / .webm / .ts / .m2ts / .m3u8 / .hls / .ogg / .opus / .avi / .flv
        if ["mkv", "webm", "ts", "m2ts", "m3u8", "hls", "ogg", "oga", "ogv", "opus", "avi", "flv"].contains(outExt) {
            let mappedExt = (outExt == "oga" || outExt == "ogv") ? "ogg" : outExt
            try await runStagedCustomContainer(job: job, outExt: mappedExt)
            return
        }
        // 4b. ISO BMFF brand aliases (f4v, ipod, ismv, psp -> MP4)
        if ["f4v", "ipod", "ismv", "psp"].contains(outExt) {
            var mp4Job = job
            mp4Job.outputFormat = "mp4"
            try await run(job: mp4Job)
            return
        }

        // 5. Null sink
        if outExt == "null" || job.outputPath == "/dev/null" {
            let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
            defer { scope.cleanup() }
            var normJob = job
            normJob.inputs = scope.inputs
            try await runNullSink(job: normJob)
            return
        }

        if ["md5", "hash", "crc", "framecrc"].contains(outExt) {
            try await runDigestFormatMuxer(job: job, format: outExt)
            return
        }
        if ["framehash", "framemd5", "streamhash", "uncodedframecrc", "mkvtimestamp_v2"].contains(outExt) {
            try await runV18UtilityMuxer(job: job, format: outExt)
            return
        }
        if outExt == "iterm2" {
            let dir = FileManager.default.temporaryDirectory
                .appending(component: "swift-ffmpeg-iterm2-" + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: dir) }
            let pngURL = dir.appending(component: "frame.png")
            var pngJob = job
            pngJob.outputPath = pngURL.path(percentEncoded: false)
            pngJob.outputFormat = "png"
            pngJob.maxVideoFrames = 1
            pngJob.overwriteExisting = true
            try await run(job: pngJob)
            let itermBytes = V18FormatsAndContainers.encodeITerm2InlineImage(pngData: try Data(contentsOf: pngURL))
            try await writeDataStaged(itermBytes, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }
        if ["adx", "ast", "rso", "kvag", "alp", "apm", "argo_asf", "wsaud", "daud"].contains(outExt) {
            try await runV18AudioContainerMuxer(job: job, format: outExt)
            return
        }
        if ["segment", "ssegment", "stream_segment"].contains(outExt) {
            var segJob = job
            let ext = URL(filePath: job.outputPath).pathExtension.lowercased()
            segJob.outputFormat = ext.isEmpty ? "mpegts" : ext
            try await run(job: segJob)
            return
        }
        if outExt == "fifo" {
            var passJob = job
            passJob.outputFormat = nil
            try await run(job: passJob)
            return
        }
        if outExt == "tee" {
            let targets = job.outputPath.split(separator: "|").map { String($0) }
            for target in targets where !target.isEmpty {
                var tJob = job
                tJob.outputPath = target
                tJob.outputFormat = nil
                try await run(job: tJob)
            }
            return
        }
        if outExt == "webm_dash_manifest" {
            let xml = V18FormatsAndContainers.buildWebMDASHManifest(
                fileName: URL(filePath: job.inputPath).lastPathComponent)
            try await writeDataStaged(Data(xml.utf8), to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }
        if outExt == "smoothstreaming" {
            let xml = V18FormatsAndContainers.buildSmoothStreamingManifest(
                durationTicks: 10_000_000, chunkDurations: [10_000_000])
            try await writeDataStaged(Data(xml.utf8), to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }
        if outExt == "hds" {
            let xml = V18FormatsAndContainers.buildHDSManifest(durationSeconds: 1.0)
            try await writeDataStaged(Data(xml.utf8), to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }
        if outExt == "ffmetadata" {
            try await runFFMetadataExport(job: job)
            return
        }
        if outExt == "yuv4mpegpipe" || outExt == "y4m" {
            try await runY4MMuxer(job: job)
            return
        }
        if outExt == "flac" {
            try await runFLACMuxer(job: job)
            return
        }
        if outExt == "tta" || job.audioCodec?.lowercased() == "tta" {
            try await runTTAMuxer(job: job)
            return
        }
        if outExt == "wv" || outExt == "wavpack" || job.audioCodec?.lowercased() == "wavpack" {
            try await runWavPackMuxer(job: job)
            return
        }
        if ["w64", "sox", "ircam", "voc", "ilbc"].contains(outExt) || job.audioCodec?.lowercased() == "ilbc" {
            let targetFmt = job.audioCodec?.lowercased() == "ilbc" ? "ilbc" : outExt
            try await runV17AudioContainerMuxer(job: job, format: targetFmt)
            return
        }
        if ["h264", "264", "hevc", "265", "h265"].contains(outExt) {
            let isHEVC = ["hevc", "265", "h265"].contains(outExt)
            try await runRawAnnexBMuxer(job: job, isHEVC: isHEVC)
            return
        }
        if outExt == "data" {
            let raw = try Data(contentsOf: URL(filePath: job.inputPath))
            try await writeDataStaged(raw, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        // 6. Normalize inputs (pipe:0 spooling & MKV/TS -> temp MOV demux) once upfront
        let isRawPCMOutput = AudioSampleFormat(ffmpegFormat: outExt) != nil
        let scope = try await NormalizedJobScope.prepare(
            inputs: job.inputs,
            stageTTAAsWAV: !isRawPCMOutput && outExt != "wav"
        )
        defer { scope.cleanup() }
        job.inputs = scope.inputs

        // Direct bit-exact .tta -> .wav fast path when no filtering/resampling/trimming is requested
        let isSingleTTAInput =
            job.inputs.count == 1
            && (job.inputFormat == "tta" || URL(filePath: job.inputPath).pathExtension.lowercased() == "tta")
        if outExt == "wav",
            isSingleTTAInput,
            job.audioFilterGraph == nil,
            job.sampleRate == nil,
            job.channels == nil,
            job.startTimeSeconds == nil,
            job.durationSeconds == nil,
            job.toTimeSeconds == nil,
            job.maxAudioFrames == nil
        {
            let ttaData = try Data(contentsOf: URL(filePath: job.inputPath))
            let decoded = try TTACodec.decode(ttaData)
            try await writeDataStaged(decoded.toWAVData(), to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        // If .tta -> .wav needed filtering/resampling/trimming, stage as lossless WAV and recurse into pipeline
        if outExt == "wav", isSingleTTAInput {
            let wavScope = try await NormalizedJobScope.prepare(inputs: job.inputs, stageTTAAsWAV: true)
            defer { wavScope.cleanup() }
            var stagedJob = job
            stagedJob.inputs = wavScope.inputs
            try await run(job: stagedJob)
            return
        }

        // Direct bit-exact .wv -> .wav fast path when no filtering/resampling/trimming is requested
        let isSingleWVInput =
            job.inputs.count == 1
            && (job.inputFormat == "wv" || job.inputFormat == "wavpack"
                || URL(filePath: job.inputPath).pathExtension.lowercased() == "wv")
        if outExt == "wav",
            isSingleWVInput,
            job.audioFilterGraph == nil,
            job.sampleRate == nil,
            job.channels == nil,
            job.startTimeSeconds == nil,
            job.durationSeconds == nil,
            job.toTimeSeconds == nil,
            job.maxAudioFrames == nil
        {
            let wvData = try Data(contentsOf: URL(filePath: job.inputPath))
            let decoded = try WavPackCodec.decode(wvData)
            try await writeDataStaged(decoded.toWAVData(), to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        if outExt == "wav", isSingleWVInput {
            let wavScope = try await NormalizedJobScope.prepare(inputs: job.inputs, stageTTAAsWAV: true)
            defer { wavScope.cleanup() }
            var stagedJob = job
            stagedJob.inputs = wavScope.inputs
            try await run(job: stagedJob)
            return
        }

        // 7. Raw PCM audio output (s16le, f32le, etc.)
        if isRawPCMOutput {
            try await AudioPipeline.decodeToRawPCM(job: job)
            return
        }

        // 8. lavfi synthetic source -> Container / Image / GIF / Rawvideo
        if job.inputFormat == "lavfi" {
            try await runLavfiPipeline(job: job, outExt: outExt)
            return
        }

        // 9. Image / sequence input -> Container / GIF / Image / Rawvideo
        let normInExt = (job.inputFormat ?? URL(filePath: job.inputPath).pathExtension).lowercased()
        if job.inputFormat == "image2" || ImageFormatPipeline.imageExtensions.contains(normInExt) {
            try await ImageFormatPipeline.runImageInputPipeline(job: job)
            return
        }

        // 10. Rawvideo -> Rawvideo / Image / Container (also covers demuxed .y4m)
        if job.inputFormat == "rawvideo" {
            if outExt == "rawvideo" {
                try RawPixelPipeline.runRawVideo(job: job)
            } else if ImageFormatPipeline.imageExtensions.contains(outExt) {
                try await exportRawVideoToImage(job: job, formatExtension: outExt)
            } else {
                try await encodeRawVideoToContainer(job: job)
            }
            return
        }

        // 11. Container -> Rawvideo
        if outExt == "rawvideo" {
            try await decodeContainerToRawVideo(job: job)
            return
        }

        // 12. Container -> Image(s) or Animated GIF
        if ImageFormatPipeline.imageExtensions.contains(outExt) {
            try await exportImages(job: job, formatExtension: outExt)
            return
        }

        // 13. Pure passthrough remux check (multi-input or single-input with -c copy)
        if hasNoVideoTransforms && hasNoAudioTransforms
            && job.inputs.count == 1
            && (job.inputs[0].streamLoop ?? 0) == 0
            && job.videoCodec == "copy"
            && (job.audioCodec == "copy" || job.disableAudio)
        {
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

        // 14. Full Container-to-Container (or multi-input) Transcode
        try await transcodeContainer(job: job)
    }

    private static func runStagedCustomContainer(job: TranscodeJob, outExt: String) async throws {
        _ = try OutputStaging.prepareDestination(
            path: job.outputPath, overwrite: job.overwriteExisting,
            allowPipe: outExt != "m3u8" && outExt != "hls")
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-out-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stagedMOV = tempDir.appending(component: "intermediate.mov").path(percentEncoded: false)
        var intermediateJob = job
        intermediateJob.outputPath = stagedMOV
        intermediateJob.outputFormat = "mov"
        intermediateJob.overwriteExisting = true
        // Preserve Opus / FLAC / Vorbis compat or convert smoothly via MOV/PCM when targeting Matroska
        if intermediateJob.videoCodec == nil { intermediateJob.videoCodec = "h264" }
        if intermediateJob.audioCodec == nil {
            intermediateJob.audioCodec = (outExt == "webm" || outExt == "ogg" || outExt == "opus") ? "opus" : "aac"
        }
        try await run(job: intermediateJob)

        var muxJob = job
        muxJob.inputs = [InputSpec(path: stagedMOV)]
        muxJob.videoCodec = "copy"
        muxJob.audioCodec = "copy"
        muxJob.videoFilterGraph = nil
        muxJob.audioFilterGraph = nil
        muxJob.filterComplex = nil
        muxJob.startTimeSeconds = nil
        muxJob.durationSeconds = nil
        muxJob.toTimeSeconds = nil

        if outExt == "mkv" || outExt == "webm" {
            try await MatroskaContainer.muxFromAsset(job: muxJob)
        } else if outExt == "ogg" || outExt == "opus" {
            try await OggContainer.muxFromAsset(job: muxJob)
        } else if outExt == "avi" {
            try await AVIContainer.muxFromAsset(job: muxJob)
        } else if outExt == "flv" {
            try await FLVContainer.muxFromAsset(job: muxJob)
        } else if outExt == "m3u8" || outExt == "hls" {
            try await MpegTSContainer.muxHLS(job: muxJob)
        } else {
            try await MpegTSContainer.muxFromAsset(job: muxJob)
        }
    }

    // MARK: - Lavfi Generator Pipeline

    private static func runLavfiPipeline(job: TranscodeJob, outExt: String) async throws {
        let src = try LavfiSourceKind.parse(job.inputPath)
        if !src.isVideo {
            let (srcRate, srcCh, dur): (Int, Int, Double) =
                switch src {
                case .sine(_, let r, let c, let d), .anullsrc(let r, let c, let d),
                    .anoisesrc(_, let r, let c, let d), .aevalsrc(_, let r, let c, let d),
                    .sinc(let r, let c, let d), .hilbert(let r, let c, let d),
                    .afdelaysrc(_, _, let r, let c, let d), .afirsrc(_, _, let r, let c, let d),
                    .afireqsrc(_, let r, let c, let d):
                    (r, c, d)
                default: (44_100, 1, 5.0)
                }
            let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
            let outCodec = job.audioCodec ?? defaultAudioCodec(for: fileType)
            var outRate = job.sampleRate ?? srcRate
            if outCodec.lowercased() == "opus" { outRate = AudioPipeline.snapOpusSampleRate(outRate) }
            let outCh = job.channels ?? srcCh
            let totalSrcFrames = Int(((job.durationSeconds ?? dur) * Double(srcRate)).rounded())
            let filters = try AudioFilter.parseChain(job.audioFilterGraph)
            let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(outRate), channels: outCh)

            guard
                let destination = try OutputStaging.prepareDestination(
                    path: job.outputPath, overwrite: job.overwriteExisting, allowPipe: false)
            else {
                throw FFmpegError.outputCancelledExisting(job.outputPath)
            }
            var cursor = 0
            var flushedTail = false
            try await writeFloatAudioContainer(
                totalFrames: max(
                    1, Int((Double(totalSrcFrames) * Double(outRate) / Double(srcRate)).rounded()) * 4),
                sampleRate: outRate,
                channels: outCh,
                destination: destination,
                formatExtension: outExt,
                job: job
            ) { reqFrames in
                while true {
                    if cursor >= totalSrcFrames {
                        if !flushedTail {
                            flushedTail = true
                            return dsp.flush()
                        }
                        return []
                    }
                    let srcNeeded = max(
                        1, Int((Double(reqFrames) * Double(srcRate) / Double(outRate)).rounded()))
                    let chunkSrc = min(srcNeeded, totalSrcFrames - cursor)
                    var samples = LavfiGenerator.generateAudioFloatSamples(
                        source: src, startSampleFrame: cursor, frameCount: chunkSrc)
                    cursor += chunkSrc
                    if outRate != srcRate || outCh != srcCh {
                        samples =
                            (try? AudioPipeline.resampleFloatSamples(
                                samples, fromRate: srcRate, fromChannels: srcCh, toRate: outRate, toChannels: outCh
                            )) ?? samples
                    }
                    if !dsp.isIdentity {
                        dsp.process(&samples)
                    }
                    if !samples.isEmpty {
                        return samples
                    }
                }
            }
            return
        }

        // Video lavfi -> RGBA buffer -> reuse rawvideo/image/container pipelines
        let (dims, fps, dur): (VideoDimensions, Double, Double) =
            switch src {
            case .testsrc(let d, let f, let l),
                .testsrc2(let d, let f, let l),
                .smptebars(let d, let f, let l),
                .rgbtestsrc(let d, let f, let l),
                .color(_, let d, let f, let l),
                .pattern(_, let d, let f, let l), .coreimagesrc(_, let d, let f, let l):
                (d, f, l)
            default: (try VideoDimensions(width: 320, height: 240), 25.0, 5.0)
            }
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)
        let targetFPS = job.outputFrameRate ?? processor.targetFPS(defaultFPS: fps) ?? fps
        let totalFrames = min(
            job.maxVideoFrames ?? Int.max,
            max(1, Int(((job.durationSeconds ?? dur) * targetFPS).rounded())))

        if ImageFormatPipeline.imageExtensions.contains(outExt) {
            var rgba = [UInt8]()
            let isSequence = job.outputPath.contains("%")
            if outExt == "gif" && !isSequence {
                var framesBGRA: [vImage.PixelBuffer<vImage.Interleaved8x4>] = []
                for i in 0..<totalFrames {
                    LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: i, into: &rgba)
                    let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
                    framesBGRA.append(
                        processor.processBuffer(bgra, timeSeconds: Double(i) / targetFPS, frameIndex: i))
                }
                let data = try ImageFormatPipeline.encodeAnimatedGIF(framesBGRA: framesBGRA, fps: targetFPS)
                try await writeDataStaged(data, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
            if isSequence {
                for i in 0..<totalFrames {
                    LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: i, into: &rgba)
                    let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
                    let proc = processor.processBuffer(
                        bgra, timeSeconds: Double(i) / targetFPS, frameIndex: i)
                    let data = try processor.encodeImage(from: proc, formatExtension: outExt)
                    let path = formatSequencePath(pattern: job.outputPath, index: i + 1)
                    try await writeDataStaged(data, to: path, overwrite: job.overwriteExisting)
                }
                return
            }
            LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: 0, into: &rgba)
            let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
            let proc = processor.processBuffer(bgra, timeSeconds: 0, frameIndex: 0)
            let data = try processor.encodeImage(from: proc, formatExtension: outExt)
            try await writeDataStaged(data, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        if outExt == "rawvideo" {
            let outFormat = job.outputPixelFormat ?? .rgba
            let outDims = processor.outputDimensions(for: dims)
            let (fd, shouldClose) = try OutputStaging.openWritableDescriptor(
                path: job.outputPath, overwrite: job.overwriteExisting)
            defer { if shouldClose { try? fd.close() } }

            var rgba = [UInt8]()
            var bgraBytes = [UInt8](repeating: 0, count: outDims.width * outDims.height * 4)
            var outBytes = [UInt8](
                repeating: 0, count: outFormat.frameByteCount(width: outDims.width, height: outDims.height))
            for i in 0..<totalFrames {
                LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: i, into: &rgba)
                let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
                let proc = processor.processBuffer(bgra, timeSeconds: Double(i) / targetFPS, frameIndex: i)
                let rowBytes = outDims.width * 4
                proc.withUnsafeVImageBuffer { srcBuf in
                    bgraBytes.withUnsafeMutableBytes { dstRaw in
                        guard let sBase = srcBuf.data, let dBase = dstRaw.baseAddress else { return }
                        for y in 0..<outDims.height {
                            memcpy(
                                dBase.advanced(by: y * rowBytes), sBase.advanced(by: y * srcBuf.rowBytes), rowBytes)
                        }
                    }
                }
                try RawPixelPipeline.convertFrame(
                    src: bgraBytes.span, srcFormat: .bgra, srcDims: outDims, dst: &outBytes,
                    dstFormat: outFormat, dstDims: outDims)
                try RawPixelPipeline.writeAll(outBytes.span.bytes, to: fd)
            }
            return
        }

        // Video lavfi -> Container (MP4/MOV)
        guard
            let destination = try OutputStaging.prepareDestination(
                path: job.outputPath, overwrite: job.overwriteExisting, allowPipe: false)
        else {
            throw FFmpegError.outputCancelledExisting(job.outputPath)
        }
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        let outDims = processor.outputDimensions(for: dims)
        let codecType = try MediaWriterConfig.resolveAVVideoCodecType(job.videoCodec ?? "h264")
        let videoSettings = MediaWriterConfig.buildVideoOutputSettings(
            codecType: codecType,
            width: outDims.width,
            height: outDims.height,
            bitrate: job.videoBitrate,
            quality: job.videoQuality,
            profile: job.videoProfile,
            level: job.videoLevel,
            preset: job.preset
        )

        try await OutputStaging.stageAndPublish(to: destination, overwrite: job.overwriteExisting) {
            staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            writer.shouldOptimizeForNetworkUse = job.optimizeForNetworkUse && !job.fragmentedMP4
            if job.fragmentedMP4 {
                writer.movieFragmentInterval = CMTime(seconds: 2.0, preferredTimescale: 600)
            }
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            let attrs = MediaWriterConfig.buildPixelBufferAttributes(
                width: outDims.width, height: outDims.height, allowIOSurface: true)
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attrs)
            try writer.start()
            writer.startSession(atSourceTime: .zero)

            var rgba = [UInt8]()
            let timescale: Int32 = 60_000
            let step = Int64((Double(timescale) / targetFPS).rounded())
            for i in 0..<totalFrames {
                LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: i, into: &rgba)
                let bgra = rgbaBytesToBGRAPixelBuffer(rgba, width: dims.width, height: dims.height)
                let proc = processor.processBuffer(bgra, timeSeconds: Double(i) / targetFPS, frameIndex: i)
                let mutablePB = try MediaWriterConfig.buildMutablePixelBuffer(
                    width: outDims.width, height: outDims.height)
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
        guard
            let destination = try OutputStaging.prepareDestination(
                path: job.outputPath, overwrite: job.overwriteExisting, allowPipe: false)
        else {
            throw FFmpegError.outputCancelledExisting(job.outputPath)
        }

        let outExt = (job.outputFormat ?? destination.pathExtension).lowercased()
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)

        var assetEntries: [(inputIndex: Int, spec: InputSpec, asset: AVURLAsset, tracks: [AVAssetTrack])] = []
        var subtitleSidecars: [SubtitleCue] = []

        for (idx, spec) in job.inputs.enumerated() {
            let ext = (spec.format ?? URL(filePath: spec.path).pathExtension).lowercased()
            if SubtitlePipeline.subtitleExtensions.contains(ext) {
                if !job.disableSubtitles {
                    subtitleSidecars.append(
                        contentsOf: try SubtitleDocument.parse(url: RemuxPipeline.makeAssetURL(from: spec.path))
                    )
                }
                continue
            }
            let asset = AVURLAsset(
                url: RemuxPipeline.makeAssetURL(from: spec.path),
                options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            )
            let tracks = try await asset.load(.tracks)
            assetEntries.append((idx, spec, asset, tracks))
        }

        let selectedTracks = try RemuxPipeline.selectMultiInputTracks(
            inputs: assetEntries.map { ($0.inputIndex, $0.tracks) },
            maps: job.maps,
            disableVideo: job.disableVideo,
            disableAudio: job.disableAudio,
            disableSubtitles: job.disableSubtitles
        )
        guard !selectedTracks.isEmpty || !subtitleSidecars.isEmpty else {
            throw FFmpegError.noMatchingStream(job.maps.first ?? "0")
        }

        let videoFilters = try VideoFilter.parseChain(job.videoFilterGraph)
        let filterProcessor = VideoFilterProcessor(
            filters: videoFilters,
            explicitOutputSize: job.outputDimensions
        )
        let audioFilters = try AudioFilter.parseChain(job.audioFilterGraph)

        // Compute -shortest cutoff duration across finite selected media tracks if requested
        var shortestDurationLimit: Double?
        if job.shortest {
            var finiteDurations: [Double] = []
            for entry in assetEntries {
                let loops = entry.spec.streamLoop ?? 0
                if loops == -1 { continue }
                let assetDur = try await entry.asset.load(.duration).seconds
                if assetDur.isFinite && assetDur > 0 {
                    let effStart = entry.spec.startTimeSeconds ?? job.startTimeSeconds ?? 0.0
                    let trimmed =
                        if let d = entry.spec.durationSeconds ?? job.durationSeconds {
                            min(d, max(0.0, assetDur - effStart))
                        } else if let to = job.toTimeSeconds {
                            min(max(0.0, to - effStart), max(0.0, assetDur - effStart))
                        } else {
                            max(0.0, assetDur - effStart)
                        }
                    let total = trimmed * Double(max(1, loops + 1))
                    if total > 0 { finiteDurations.append(total) }
                }
            }
            shortestDurationLimit = finiteDurations.min()
        }

        try await OutputStaging.stageAndPublish(to: destination, overwrite: job.overwriteExisting) {
            staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            writer.shouldOptimizeForNetworkUse = job.optimizeForNetworkUse && !job.fragmentedMP4
            if job.fragmentedMP4 {
                writer.movieFragmentInterval = CMTime(seconds: 2.0, preferredTimescale: 600)
            }
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)

            struct UncheckedBox<T>: @unchecked Sendable {
                let value: T
            }

            enum TrackTaskConfig: Sendable {
                case samplePassthrough(
                    assetBox: UncheckedBox<AVURLAsset>,
                    trackBox: UncheckedBox<AVAssetTrack>,
                    readerBox: UncheckedBox<AVAssetReader>,
                    provider: UncheckedBox<
                        AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
                    >,
                    receiver: UncheckedBox<AVAssetWriterInput.SampleBufferReceiver>,
                    timeRange: CMTimeRange?,
                    streamLoop: Int,
                    maxDurationSeconds: Double?
                )
                case videoTranscode(
                    assetBox: UncheckedBox<AVURLAsset>,
                    trackBox: UncheckedBox<AVAssetTrack>,
                    readerBox: UncheckedBox<AVAssetReader>,
                    provider: UncheckedBox<
                        AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
                    >,
                    receiver: UncheckedBox<AVAssetWriterInput.PixelBufferReceiver>,
                    processor: VideoFilterProcessor,
                    outputDims: VideoDimensions,
                    targetFPS: Double?,
                    maxFrames: Int?,
                    useNV12FastPath: Bool,
                    timeRange: CMTimeRange?,
                    streamLoop: Int,
                    maxDurationSeconds: Double?
                )
                case audioTranscode(
                    assetBox: UncheckedBox<AVURLAsset>,
                    trackBox: UncheckedBox<AVAssetTrack>,
                    readerBox: UncheckedBox<AVAssetReader>,
                    provider: UncheckedBox<
                        AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
                    >,
                    receiver: UncheckedBox<AVAssetWriterInput.SampleBufferReceiver>,
                    decodeSettings: [String: any Sendable],
                    dsp: UncheckedBox<AudioDSPProcessor>,
                    sampleRate: Int,
                    channels: Int,
                    maxFrames: Int?,
                    timeRange: CMTimeRange?,
                    streamLoop: Int,
                    maxDurationSeconds: Double?
                )
            }

            // One AVAssetReader per input index so tracks in the same input share a synced reader
            var readersByInput: [Int: (AVURLAsset, InputSpec, AVAssetReader, CMTimeRange?)] = [:]
            for (inputIndex, _) in selectedTracks {
                if readersByInput[inputIndex] == nil,
                    let entry = assetEntries.first(where: { $0.inputIndex == inputIndex })
                {
                    let reader = try AVAssetReader(asset: entry.asset)
                    let effStart = entry.spec.startTimeSeconds ?? job.startTimeSeconds
                    let effDur = entry.spec.durationSeconds ?? job.durationSeconds ?? shortestDurationLimit
                    let effTo = (effDur == nil) ? job.toTimeSeconds : nil
                    let range = try await RemuxPipeline.resolveTimeRange(
                        asset: entry.asset,
                        start: effStart,
                        duration: effDur,
                        to: effTo
                    )
                    if let range {
                        reader.timeRange = range
                    }
                    readersByInput[inputIndex] = (entry.asset, entry.spec, reader, range)
                }
            }

            var configs: [TrackTaskConfig] = []

            for (inputIndex, track) in selectedTracks {
                guard let (asset, spec, reader, timeRange) = readersByInput[inputIndex] else { continue }
                let (descriptions, naturalSize, _, preferredTransform) = try await track.load(
                    .formatDescriptions,
                    .naturalSize,
                    .nominalFrameRate,
                    .preferredTransform
                )

                let loops = spec.streamLoop ?? 0

                if track.mediaType == .video {
                    let codecPref = job.videoCodec ?? "h264"
                    let needsBGRA = filterProcessor.needsBGRAPixelProcessing
                    let isPassthrough =
                        codecPref == "copy"
                        && !needsBGRA
                        && job.outputFrameRate == nil
                        && job.videoBitrate == nil
                        && job.videoQuality == nil
                        && job.videoProfile == nil
                        && job.videoLevel == nil
                        && job.preset == nil
                        && job.maxVideoFrames == nil
                        && loops == 0

                    if isPassthrough {
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                        let input = AVAssetWriterInput(
                            mediaType: .video, outputSettings: nil, sourceFormatHint: descriptions.first)
                        input.transform = preferredTransform
                        configs.append(
                            .samplePassthrough(
                                assetBox: UncheckedBox(value: asset),
                                trackBox: UncheckedBox(value: track),
                                readerBox: UncheckedBox(value: reader),
                                provider: UncheckedBox(value: reader.outputProvider(for: output)),
                                receiver: UncheckedBox(value: writer.inputReceiver(for: input)),
                                timeRange: timeRange,
                                streamLoop: loops,
                                maxDurationSeconds: shortestDurationLimit
                            ))
                    } else {
                        let useNV12 = !needsBGRA
                        let pixelFormat =
                            useNV12
                            ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                            : kCVPixelFormatType_32BGRA
                        let output = AVAssetReaderTrackOutput(
                            track: track,
                            outputSettings: [
                                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat
                            ])

                        let inDims = try VideoDimensions(
                            width: max(1, Int(naturalSize.width.rounded())),
                            height: max(1, Int(naturalSize.height.rounded()))
                        )
                        let outDims = filterProcessor.outputDimensions(for: inDims)
                        let codecType = try MediaWriterConfig.resolveAVVideoCodecType(codecPref)
                        let videoSettings = MediaWriterConfig.buildVideoOutputSettings(
                            codecType: codecType,
                            width: outDims.width,
                            height: outDims.height,
                            bitrate: job.videoBitrate,
                            quality: job.videoQuality,
                            profile: job.videoProfile,
                            level: job.videoLevel,
                            preset: job.preset
                        )

                        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                        input.transform = preferredTransform

                        let pbAttrs: CVPixelBufferCreationAttributes? =
                            useNV12
                            ? nil
                            : MediaWriterConfig.buildPixelBufferAttributes(
                                width: outDims.width, height: outDims.height, allowIOSurface: true)
                        let pbReceiver = writer.inputPixelBufferReceiver(
                            for: input, pixelBufferAttributes: pbAttrs)
                        let targetFPS = job.outputFrameRate ?? filterProcessor.targetFPS(defaultFPS: nil)

                        configs.append(
                            .videoTranscode(
                                assetBox: UncheckedBox(value: asset),
                                trackBox: UncheckedBox(value: track),
                                readerBox: UncheckedBox(value: reader),
                                provider: UncheckedBox(value: reader.outputProvider(for: output)),
                                receiver: UncheckedBox(value: pbReceiver),
                                processor: filterProcessor,
                                outputDims: outDims,
                                targetFPS: targetFPS,
                                maxFrames: job.maxVideoFrames,
                                useNV12FastPath: useNV12,
                                timeRange: timeRange,
                                streamLoop: loops,
                                maxDurationSeconds: shortestDurationLimit
                            ))
                    }
                } else if track.mediaType == .audio {
                    let codecPref = job.audioCodec ?? defaultAudioCodec(for: fileType)
                    var filterSampleRate = job.sampleRate
                    var filterChannels = job.channels

                    for f in audioFilters {
                        switch f {
                        case .aresample(let sr): filterSampleRate = filterSampleRate ?? sr
                        case .aformat(_, let sr, let ch):
                            if let sr { filterSampleRate = filterSampleRate ?? sr }
                            if let ch { filterChannels = filterChannels ?? ch }
                        default: break
                        }
                    }

                    let asbd = descriptions.first
                        .flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?
                        .pointee
                    var outRate = filterSampleRate ?? Int(asbd?.mSampleRate ?? 48_000)
                    if codecPref.lowercased() == "opus" {
                        outRate = AudioPipeline.snapOpusSampleRate(outRate)
                    }
                    let outChannels = filterChannels ?? Int(asbd?.mChannelsPerFrame ?? 2)
                    let dsp = AudioDSPProcessor(
                        filters: audioFilters, sampleRate: Double(outRate), channels: outChannels)

                    let isPassthrough =
                        codecPref == "copy"
                        && dsp.isIdentity
                        && filterSampleRate == nil
                        && filterChannels == nil
                        && job.audioBitrate == nil
                        && job.maxAudioFrames == nil
                        && loops == 0

                    if isPassthrough {
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                        let input = AVAssetWriterInput(
                            mediaType: .audio, outputSettings: nil, sourceFormatHint: descriptions.first)
                        configs.append(
                            .samplePassthrough(
                                assetBox: UncheckedBox(value: asset),
                                trackBox: UncheckedBox(value: track),
                                readerBox: UncheckedBox(value: reader),
                                provider: UncheckedBox(value: reader.outputProvider(for: output)),
                                receiver: UncheckedBox(value: writer.inputReceiver(for: input)),
                                timeRange: timeRange,
                                streamLoop: loops,
                                maxDurationSeconds: shortestDurationLimit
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

                        configs.append(
                            .audioTranscode(
                                assetBox: UncheckedBox(value: asset),
                                trackBox: UncheckedBox(value: track),
                                readerBox: UncheckedBox(value: reader),
                                provider: UncheckedBox(value: reader.outputProvider(for: output)),
                                receiver: UncheckedBox(value: writer.inputReceiver(for: input)),
                                decodeSettings: decodeSettings,
                                dsp: UncheckedBox(value: dsp),
                                sampleRate: outRate,
                                channels: outChannels,
                                maxFrames: job.maxAudioFrames,
                                timeRange: timeRange,
                                streamLoop: loops,
                                maxDurationSeconds: shortestDurationLimit
                            ))
                    }
                } else if [.subtitle, .text, .closedCaption].contains(track.mediaType) {
                    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                    let subHint = descriptions.first ?? SubtitlePipeline.makeTx3gFormatDescription()
                    let subInput = AVAssetWriterInput(
                        mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: subHint)
                    configs.append(
                        .samplePassthrough(
                            assetBox: UncheckedBox(value: asset),
                            trackBox: UncheckedBox(value: track),
                            readerBox: UncheckedBox(value: reader),
                            provider: UncheckedBox(value: reader.outputProvider(for: output)),
                            receiver: UncheckedBox(value: writer.inputReceiver(for: subInput)),
                            timeRange: timeRange,
                            streamLoop: 0,
                            maxDurationSeconds: shortestDurationLimit
                        ))
                }
            }

            // Optional sidecar subtitle track (.srt/.vtt/.ass input + video/audio container)
            var sidecarSubReceiver: UncheckedBox<AVAssetWriterInput.SampleBufferReceiver>?
            var sidecarTx3gDesc: CMFormatDescription?
            if !subtitleSidecars.isEmpty && !job.disableSubtitles,
                let tx3g = SubtitlePipeline.makeTx3gFormatDescription()
            {
                let sInput = AVAssetWriterInput(
                    mediaType: .text, outputSettings: nil, sourceFormatHint: tx3g)
                if writer.canAdd(sInput) {
                    sidecarTx3gDesc = tx3g
                    sidecarSubReceiver = UncheckedBox(value: writer.inputReceiver(for: sInput))
                }
            }

            for (_, _, reader, _) in readersByInput.values {
                try reader.start()
            }
            try writer.start()
            let sessionStart =
                job.startTimeSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .zero
            writer.startSession(atSourceTime: sessionStart)

            try await withThrowingDiscardingTaskGroup { group in
                for config in configs {
                    group.addTask {
                        switch config {
                        case .samplePassthrough(_, _, _, let providerBox, let receiverBox, _, _, let maxDur):
                            let provider = providerBox.value
                            let receiver = receiverBox.value
                            while let sample = try await provider.next() {
                                if let maxDur, sample.presentationTimeStamp.seconds > maxDur { break }
                                try await receiver.append(sample)
                            }
                            receiver.finish()

                        case .videoTranscode(
                            let assetBox, let trackBox, _, let initialProviderBox, let receiverBox, let processor,
                            let outDims, let targetFPS, let maxFrames, let useNV12, let timeRange, let streamLoop,
                            let maxDur):
                            let receiver = receiverBox.value
                            var frameCount = 0
                            var nextAllowedTime: CMTime?
                            let frameDuration = targetFPS.map {
                                CMTime(seconds: 1.0 / $0, preferredTimescale: 60_000)
                            }
                            let ptsScale = processor.ptsFactor
                            var loopPass = 0
                            var timeOffset = 0.0
                            var maxPassEnd = 0.0
                            var currentProvider = initialProviderBox.value

                            loopOuter: while true {
                                while let sample = try await currentProvider.next() {
                                    if let maxFrames, frameCount >= maxFrames { break loopOuter }
                                    let rawPTS = sample.presentationTimeStamp
                                    let rawSec = rawPTS.seconds.isFinite ? rawPTS.seconds : 0.0
                                    let shiftedSec = rawSec * ptsScale + timeOffset
                                    if let maxDur, shiftedSec > maxDur { break loopOuter }
                                    maxPassEnd = max(
                                        maxPassEnd,
                                        shiftedSec
                                            + (sample.duration.seconds.isFinite
                                                ? sample.duration.seconds : (1.0 / 30.0)))

                                    let pts =
                                        (abs(ptsScale - 1.0) > 1e-4 || timeOffset > 0)
                                        ? CMTime(seconds: shiftedSec, preferredTimescale: 60_000)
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
                                    if useNV12 || processor.isIdentity {
                                        readOnlyBuffer = videoSample.content
                                    } else {
                                        let mutablePB = try allocateOutputPixelBuffer(
                                            pool: receiver.pixelBufferPool,
                                            width: outDims.width,
                                            height: outDims.height
                                        )
                                        processor.apply(
                                            from: videoSample.content, to: mutablePB, timeSeconds: pts.seconds,
                                            frameIndex: frameCount)
                                        readOnlyBuffer = CVReadOnlyPixelBuffer(mutablePB)
                                    }

                                    try await receiver.append(readOnlyBuffer, with: pts)
                                    frameCount += 1
                                }

                                let shouldLoop = (streamLoop == -1) || (loopPass < streamLoop)
                                if !shouldLoop { break }
                                if let maxDur, maxPassEnd >= maxDur { break }
                                if let maxFrames, frameCount >= maxFrames { break }
                                loopPass += 1
                                timeOffset = maxPassEnd
                                let nextReader = try AVAssetReader(asset: assetBox.value)
                                if let timeRange { nextReader.timeRange = timeRange }
                                let pxFmt =
                                    useNV12
                                    ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA
                                let out = AVAssetReaderTrackOutput(
                                    track: trackBox.value,
                                    outputSettings: [
                                        kCVPixelBufferPixelFormatTypeKey as String: pxFmt
                                    ])
                                currentProvider = nextReader.outputProvider(for: out)
                                try nextReader.start()
                            }
                            receiver.finish()

                        case .audioTranscode(
                            let assetBox, let trackBox, _, let initialProviderBox, let receiverBox,
                            let decodeSettings, let dspBox, let sampleRate, let channels, let maxFrames,
                            let timeRange, let streamLoop, let maxDur):
                            let receiver = receiverBox.value
                            let dsp = dspBox.value
                            var writtenFrames = 0
                            var loopPass = 0
                            var timeOffsetSec = 0.0
                            var currentProvider = initialProviderBox.value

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
                            var pcmDesc: CMAudioFormatDescription?
                            CMAudioFormatDescriptionCreate(
                                allocator: kCFAllocatorDefault,
                                asbd: &asbd,
                                layoutSize: 0,
                                layout: nil,
                                magicCookieSize: 0,
                                magicCookie: nil,
                                extensions: nil,
                                formatDescriptionOut: &pcmDesc
                            )

                            loopAudioOuter: while true {
                                while let sample = try await currentProvider.next() {
                                    if let maxFrames, writtenFrames >= maxFrames { break loopAudioOuter }
                                    if let maxDur,
                                        Double(writtenFrames) / Double(sampleRate) + timeOffsetSec >= maxDur
                                    {
                                        break loopAudioOuter
                                    }

                                    var extracted: [Float] = []
                                    try sample.withUnsafeSampleBuffer { cmBuf in
                                        try AudioPipeline.withAudioBufferList(of: cmBuf) { abl in
                                            guard let first = abl.first, let ptr = first.mData else { return }
                                            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                                            extracted = Array(
                                                UnsafeBufferPointer(
                                                    start: ptr.assumingMemoryBound(to: Float.self), count: count))
                                        }
                                    }
                                    if !dsp.isIdentity {
                                        dsp.process(&extracted)
                                    }
                                    var chunkFrames = extracted.count / max(1, channels)
                                    if let maxFrames, writtenFrames + chunkFrames > maxFrames {
                                        chunkFrames = max(0, maxFrames - writtenFrames)
                                        extracted = Array(extracted.prefix(chunkFrames * channels))
                                    }
                                    if chunkFrames > 0, let pcmDesc,
                                        let outSB = makeFloatPCMSampleBuffer(
                                            samples: extracted,
                                            frameCount: chunkFrames,
                                            startFrame: writtenFrames,
                                            sampleRate: sampleRate,
                                            channels: channels,
                                            formatDescription: pcmDesc
                                        )
                                    {
                                        try await receiver.append(outSB)
                                        writtenFrames += chunkFrames
                                    }
                                }
                                let shouldLoop = (streamLoop == -1) || (loopPass < streamLoop)
                                if !shouldLoop { break }
                                loopPass += 1
                                timeOffsetSec = Double(writtenFrames) / Double(sampleRate)
                                let nextReader = try AVAssetReader(asset: assetBox.value)
                                if let timeRange { nextReader.timeRange = timeRange }
                                let out = AVAssetReaderTrackOutput(
                                    track: trackBox.value, outputSettings: decodeSettings)
                                currentProvider = nextReader.outputProvider(for: out)
                                try nextReader.start()
                            }

                            var tail = dsp.flush()
                            if let maxFrames, writtenFrames < maxFrames {
                                let allowed = min(tail.count / max(1, channels), maxFrames - writtenFrames)
                                tail = Array(tail.prefix(allowed * channels))
                            } else if maxFrames != nil {
                                tail = []
                            }
                            let tailFrames = tail.count / max(1, channels)
                            if tailFrames > 0, let pcmDesc,
                                let tailSB = makeFloatPCMSampleBuffer(
                                    samples: tail,
                                    frameCount: tailFrames,
                                    startFrame: writtenFrames,
                                    sampleRate: sampleRate,
                                    channels: channels,
                                    formatDescription: pcmDesc
                                )
                            {
                                try await receiver.append(tailSB)
                            }
                            receiver.finish()
                        }
                    }
                }
                if let subBox = sidecarSubReceiver, let tx3gDesc = sidecarTx3gDesc {
                    let cuesToWrite = subtitleSidecars
                    group.addTask {
                        let receiver = subBox.value
                        for cue in cuesToWrite {
                            if let sb = SubtitlePipeline.makeTx3gSampleBuffer(
                                text: cue.text,
                                startSeconds: cue.startSeconds,
                                endSeconds: cue.endSeconds,
                                formatDescription: tx3gDesc
                            ) {
                                try await receiver.append(sb)
                            }
                        }
                        receiver.finish()
                    }
                }
            }

            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed to finalize output.")
            }
            for (_, _, reader, _) in readersByInput.values {
                if job.maxVideoFrames == nil && job.maxAudioFrames == nil && !job.shortest {
                    try AssetReaderGuard.verifyCompleted(reader, context: "container transcode")
                } else if reader.status == .failed {
                    throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed during transcode.")
                }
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

        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
        let provider = reader.outputProvider(for: output)
        try reader.start()

        let (outputFD, shouldClose) = try OutputStaging.openWritableDescriptor(
            path: job.outputPath, overwrite: job.overwriteExisting)
        defer { if shouldClose { try? outputFD.close() } }

        var bgraBytes = [UInt8](repeating: 0, count: outDims.width * outDims.height * 4)
        var outBytes = [UInt8](
            repeating: 0, count: outFormat.frameByteCount(width: outDims.width, height: outDims.height))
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
                            memcpy(
                                dstBase.advanced(by: y * rowBytes), base.advanced(by: y * bytesPerRow), rowBytes)
                        }
                    }
                } else {
                    let processed = processor.processBGRA(
                        imageBuffer, timeSeconds: t.isFinite ? t : 0.0, frameIndex: count)
                    let rowBytes = outDims.width * 4
                    processed.withUnsafeVImageBuffer { srcBuf in
                        bgraBytes.withUnsafeMutableBytes { dstRaw in
                            guard let srcBase = srcBuf.data, let dstBase = dstRaw.baseAddress else { return }
                            for y in 0..<outDims.height {
                                memcpy(
                                    dstBase.advanced(by: y * rowBytes), srcBase.advanced(by: y * srcBuf.rowBytes),
                                    rowBytes)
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
        if job.maxVideoFrames == nil {
            try AssetReaderGuard.verifyCompleted(reader, context: "rawvideo decode")
        } else if reader.status == .failed {
            throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed during rawvideo decode.")
        }
    }

    // MARK: - Rawvideo -> Container

    private static func encodeRawVideoToContainer(job: TranscodeJob) async throws {
        guard let inDims = job.inputDimensions else {
            throw FFmpegError.missingDimensions
        }
        let inFormat = job.inputPixelFormat ?? .rgba
        guard
            let destination = try OutputStaging.prepareDestination(
                path: job.outputPath, overwrite: job.overwriteExisting, allowPipe: false)
        else {
            throw FFmpegError.outputCancelledExisting(job.outputPath)
        }

        let outExt = (job.outputFormat ?? destination.pathExtension).lowercased()
        let fileType = try RemuxPipeline.resolveFileType(extensionName: outExt)
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)
        let outDims = processor.outputDimensions(for: inDims)
        let fps =
            job.outputFrameRate ?? processor.targetFPS(defaultFPS: job.inputFrameRate) ?? job
            .inputFrameRate ?? 30.0
        let codecType = try MediaWriterConfig.resolveAVVideoCodecType(job.videoCodec ?? "h264")
        let videoSettings = MediaWriterConfig.buildVideoOutputSettings(
            codecType: codecType,
            width: outDims.width,
            height: outDims.height,
            bitrate: job.videoBitrate,
            quality: job.videoQuality,
            profile: job.videoProfile,
            level: job.videoLevel,
            preset: job.preset
        )

        let inputFD: FileDescriptor =
            (job.inputPath == "-" || job.inputPath == "pipe:0")
            ? .standardInput
            : try FileDescriptor.open(FilePath(job.inputPath), .readOnly)
        defer {
            if job.inputPath != "-" && job.inputPath != "pipe:0" {
                try? inputFD.close()
            }
        }

        try await OutputStaging.stageAndPublish(to: destination, overwrite: job.overwriteExisting) {
            staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            writer.shouldOptimizeForNetworkUse = job.optimizeForNetworkUse && !job.fragmentedMP4
            if job.fragmentedMP4 {
                writer.movieFragmentInterval = CMTime(seconds: 2.0, preferredTimescale: 600)
            }
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            let pbAttrs = MediaWriterConfig.buildPixelBufferAttributes(
                width: outDims.width, height: outDims.height, allowIOSurface: true)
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

                var mutableInput = try MediaWriterConfig.buildMutablePixelBuffer(
                    width: inDims.width, height: inDims.height)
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
                    processor.apply(
                        from: inputReadOnly, to: mutablePB, timeSeconds: pts.seconds, frameIndex: frameIndex)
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

        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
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
                    gifFrames.append(
                        processor.processBGRA(
                            pb, timeSeconds: t.isFinite ? t : 0.0, frameIndex: gifFrames.count))
                }
            }
            if maxFrames == Int.max {
                try AssetReaderGuard.verifyCompleted(reader, context: "GIF export")
            } else if reader.status == .failed {
                throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed during GIF export.")
            }
            let fps = job.outputFrameRate ?? (nominalFPS > 0 ? Double(nominalFPS) : 15.0)
            let data = try ImageFormatPipeline.encodeAnimatedGIF(framesBGRA: gifFrames, fps: fps)
            try await writeDataStaged(data, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        var frameIndex = 1
        while let sample = try await provider.next() {
            if frameIndex > maxFrames { break }
            let t = sample.presentationTimeStamp.seconds
            let renderedData: Data? = try sample.withUnsafeSampleBuffer { cmBuf in
                guard let pb = CMSampleBufferGetImageBuffer(cmBuf) else { return nil }
                let bgra = processor.processBGRA(
                    pb, timeSeconds: t.isFinite ? t : 0.0, frameIndex: frameIndex - 1)
                let ext =
                    isSequence
                    ? URL(filePath: job.outputPath).pathExtension.lowercased()
                    : formatExtension
                return try processor.encodeImage(from: bgra, formatExtension: ext)
            }

            guard let data = renderedData else { continue }
            let targetPath =
                isSequence ? formatSequencePath(pattern: job.outputPath, index: frameIndex) : job.outputPath
            try await writeDataStaged(data, to: targetPath, overwrite: job.overwriteExisting)
            frameIndex += 1
        }
        if maxFrames == Int.max {
            try AssetReaderGuard.verifyCompleted(reader, context: "image export")
        } else if reader.status == .failed {
            throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed during image export.")
        }
    }

    // MARK: - Null Sink

    private static func runNullSink(job: TranscodeJob) async throws {
        if job.inputFormat == "rawvideo" {
            let fd: FileDescriptor =
                (job.inputPath == "-" || job.inputPath == "pipe:0")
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
                let (sr, ch, dur): (Int, Int, Double) =
                    switch src {
                    case .sine(_, let r, let c, let d), .anullsrc(let r, let c, let d),
                        .anoisesrc(_, let r, let c, let d), .aevalsrc(_, let r, let c, let d),
                        .sinc(let r, let c, let d), .hilbert(let r, let c, let d),
                        .afdelaysrc(_, _, let r, let c, let d), .afirsrc(_, _, let r, let c, let d),
                        .afireqsrc(_, let r, let c, let d):
                        (r, c, d)
                    default: (44_100, 1, 5.0)
                    }
                let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(sr), channels: ch)
                let total = Int(((job.durationSeconds ?? dur) * Double(sr)).rounded())
                var cursor = 0
                while cursor < total {
                    let count = min(8192, total - cursor)
                    var samples = LavfiGenerator.generateAudioFloatSamples(
                        source: src, startSampleFrame: cursor, frameCount: count)
                    if !dsp.isIdentity { dsp.process(&samples) }
                    cursor += count
                }
                _ = dsp.flush()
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
            let settings: [String: any Sendable]? =
                switch track.mediaType {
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
                    while (try await providerBox.value.next()) != nil {}
                }
            }
        }
        try AssetReaderGuard.verifyCompleted(reader, context: "null sink")
    }

    // MARK: - Pixel & Audio Buffer Helpers

    private static func allocateOutputPixelBuffer(
        pool: CVMutablePixelBuffer.Pool?,
        width: Int,
        height: Int
    ) throws -> CVMutablePixelBuffer {
        if let pool, let pooled = try? pool.makeMutablePixelBuffer() {
            return pooled
        }
        return try MediaWriterConfig.buildMutablePixelBuffer(width: width, height: height)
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
        let encodeRate =
            (codecName.lowercased() == "opus") ? AudioPipeline.snapOpusSampleRate(sampleRate) : sampleRate
        let encodeSettings = try AudioPipeline.audioOutputSettings(
            codecName: codecName, sampleRate: encodeRate, channels: channels, bitrate: job.audioBitrate
        )

        try await OutputStaging.stageAndPublish(to: destination, overwrite: job.overwriteExisting) {
            staged in
            let writer = try AVAssetWriter(outputURL: staged, fileType: fileType)
            MediaWriterConfig.applyMetadata(job.metadata, to: writer)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: encodeSettings)
            let receiver = writer.inputReceiver(for: input)
            try writer.start()
            writer.startSession(atSourceTime: .zero)

            var asbd = AudioStreamBasicDescription(
                mSampleRate: Double(encodeRate),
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
                    let actualFrames = chunk.count / max(1, channels)
                    guard actualFrames > 0 else { break }
                    if let sampleBuf = makeFloatPCMSampleBuffer(
                        samples: chunk, frameCount: actualFrames, startFrame: writtenFrames,
                        sampleRate: encodeRate, channels: channels, formatDescription: desc
                    ) {
                        try await receiver.append(sampleBuf)
                    }
                    writtenFrames += actualFrames
                }
            }
            receiver.finish()
            await writer.finishWriting()
            if writer.status == .failed {
                throw writer.error
                    ?? FFmpegError.mediaFailure("AVAssetWriter failed while encoding audio container.")
            }
        }
    }

    public static func makeFloatPCMSampleBuffer(
        samples: [Float],
        frameCount: Int,
        startFrame: Int,
        sampleRate: Int,
        channels: Int,
        formatDescription: CMAudioFormatDescription
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let byteCount = samples.count * MemoryLayout<Float>.size
        guard byteCount > 0, frameCount > 0 else { return nil }
        var block: CMBlockBuffer?
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block
            ) == noErr, let block
        else { return nil }

        let replaced = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard replaced == noErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue(startFrame), timescale: CMTimeScale(sampleRate))
        guard
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDescription,
                sampleCount: frameCount,
                presentationTimeStamp: pts,
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            ) == noErr, let sampleBuffer
        else { return nil }
        return CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
    }

    private static func defaultAudioCodec(for fileType: AVFileType) -> String {
        switch fileType {
        case .wav, .aiff: "pcm_s16le"
        case .caf: "alac"
        default: "aac"
        }
    }

    private static func runDigestFormatMuxer(job: TranscodeJob, format: String) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
        defer { scope.cleanup() }
        var normJob = job
        normJob.inputs = scope.inputs

        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-digest-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rawFile = tempDir.appending(component: "stream.raw")
        var rawJob = normJob
        rawJob.outputPath = rawFile.path(percentEncoded: false)
        rawJob.overwriteExisting = true

        let isAudioOnly: Bool
        if normJob.inputFormat == "lavfi", let src = try? LavfiSourceKind.parse(normJob.inputPath) {
            isAudioOnly = !src.isVideo
        } else if let inFmt = normJob.inputFormat, AudioSampleFormat(ffmpegFormat: inFmt) != nil {
            isAudioOnly = true
        } else {
            let ext = URL(filePath: normJob.inputPath).pathExtension.lowercased()
            isAudioOnly =
                ["wav", "aif", "aiff", "caf", "mp3", "m4a", "flac", "ogg", "opus", "tta", "wv", "g722"].contains(ext)
                || normJob.disableVideo
        }

        if isAudioOnly {
            rawJob.outputFormat = "s16le"
            try await AudioPipeline.decodeToRawPCM(job: rawJob)
        } else {
            rawJob.outputFormat = "rawvideo"
            if rawJob.outputPixelFormat == nil { rawJob.outputPixelFormat = .rgba }
            try await run(job: rawJob)
        }

        let data = try Data(contentsOf: rawFile)
        let outputText: String
        switch format {
        case "md5":
            outputText = AdditionalFormats.computeHash(data, algorithm: "md5") + "\n"
        case "hash":
            outputText = AdditionalFormats.computeHash(data, algorithm: "sha256") + "\n"
        case "crc":
            outputText = UniversalContainersAndSubtitles.formatCRCLine(data) + "\n"
        default:  // framecrc
            let chunkSize = max(1, min(data.count, 4096))
            var lines = ["#tb 0: 1/25"]
            var off = 0
            var idx = 0
            while off < data.count {
                let end = min(data.count, off + chunkSize)
                let slice = Data(data[off..<end])
                lines.append(
                    UniversalContainersAndSubtitles.formatFrameCRCLine(
                        streamIndex: 0, dts: Int64(idx), pts: Int64(idx), duration: 1, data: slice))
                off = end
                idx += 1
            }
            outputText = lines.joined(separator: "\n") + "\n"
        }
        try await writeDataStaged(Data(outputText.utf8), to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runFFMetadataExport(job: TranscodeJob) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
        defer { scope.cleanup() }
        var probeOpts = ProbeOptions(path: scope.inputs[0].path)
        probeOpts.showFormat = true
        probeOpts.showChapters = true
        let probe = try await MediaProbe.inspect(options: probeOpts)
        var tags = probe.format?.tags ?? [:]
        for (k, v) in job.metadata { tags[k] = v }
        let chapters: [UniversalContainersAndSubtitles.FFMetadataChapter] =
            (probe.chapters ?? []).map { ch in
                let startMs = Int64(((ch.start_time.flatMap(Double.init) ?? 0.0) * 1000.0).rounded())
                let endMs = Int64(((ch.end_time.flatMap(Double.init) ?? 0.0) * 1000.0).rounded())
                return .init(
                    timebase: "1/1000",
                    start: startMs,
                    end: endMs,
                    tags: ch.tags ?? [:]
                )
            }
        let doc = UniversalContainersAndSubtitles.FFMetadataDocument(tags: tags, chapters: chapters)
        let text = UniversalContainersAndSubtitles.serializeFFMetadata(doc)
        try await writeDataStaged(Data(text.utf8), to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runY4MMuxer(job: TranscodeJob) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
        defer { scope.cleanup() }
        var normJob = job
        normJob.inputs = scope.inputs

        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-y4m-out-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rawFile = tempDir.appending(component: "frames.yuv")
        var rawJob = normJob
        rawJob.outputPath = rawFile.path(percentEncoded: false)
        rawJob.outputFormat = "rawvideo"
        rawJob.outputPixelFormat = .yuv420p
        rawJob.overwriteExisting = true
        try await run(job: rawJob)

        let dims: VideoDimensions
        if let outDims = normJob.outputDimensions {
            dims = outDims
        } else if let inDims = normJob.inputs.first?.dimensions {
            let filters = try VideoFilter.parseChain(normJob.videoFilterGraph)
            dims = VideoFilterProcessor(filters: filters).outputDimensions(for: inDims)
        } else if normJob.inputFormat == "lavfi", let src = try? LavfiSourceKind.parse(normJob.inputPath) {
            let baseDims: VideoDimensions =
                switch src {
                case .color(_, let d, _, _), .testsrc(let d, _, _), .testsrc2(let d, _, _),
                    .smptebars(let d, _, _), .rgbtestsrc(let d, _, _), .pattern(_, let d, _, _),
                    .coreimagesrc(_, let d, _, _):
                    d
                default: try VideoDimensions(width: 320, height: 240)
                }
            let filters = try VideoFilter.parseChain(normJob.videoFilterGraph)
            dims = VideoFilterProcessor(filters: filters).outputDimensions(for: baseDims)
        } else {
            let probe = try await MediaProbe.inspect(path: normJob.inputPath)
            let w = Int(probe.streams?.first(where: { $0.codec_type == "video" })?.width ?? 320)
            let h = Int(probe.streams?.first(where: { $0.codec_type == "video" })?.height ?? 240)
            dims = try VideoDimensions(width: w, height: h)
        }

        let fps = Int((normJob.outputFrameRate ?? normJob.inputFrameRate ?? 25.0).rounded())
        let header = AdditionalFormats.Y4MHeader(width: dims.width, height: dims.height, fpsNum: max(1, fps), fpsDen: 1)
        let rawBytes = try Data(contentsOf: rawFile)
        let frameSize = header.frameByteCount
        var frames: [Data] = []
        var off = 0
        while off + frameSize <= rawBytes.count {
            frames.append(Data(rawBytes[off..<(off + frameSize)]))
            off += frameSize
        }
        let y4m = AdditionalFormats.encodeY4M(header: header, frames: frames)
        try await writeDataStaged(y4m, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runFLACMuxer(job: TranscodeJob) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
        defer { scope.cleanup() }
        var normJob = job
        normJob.inputs = scope.inputs

        let targetRate = normJob.sampleRate ?? 44_100
        let targetChannels = min(2, max(1, normJob.channels ?? 1))
        var samples = try await AudioPipeline.decodeInputToFloatSamples(
            input: normJob.inputs[0], sampleRate: targetRate, channels: targetChannels)
        let filters = try AudioFilter.parseChain(normJob.audioFilterGraph)
        let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(targetRate), channels: targetChannels)
        if !dsp.isIdentity {
            dsp.process(&samples)
            samples.append(contentsOf: dsp.flush())
        }
        let pcm16 = samples.map { s -> Int16 in
            Int16(clamping: Int((max(-1.0, min(1.0, s)) * 32767.0).rounded()))
        }
        let flacData = try V13CodecsAndFormats.encodeFLACStream(
            samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        try await writeDataStaged(flacData, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runTTAMuxer(job: TranscodeJob) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs, stageTTAAsWAV: false)
        defer { scope.cleanup() }
        var normJob = job
        normJob.inputs = scope.inputs

        let filters = try AudioFilter.parseChain(normJob.audioFilterGraph)
        let hasNoDSP = filters.isEmpty
        let input = normJob.inputs[0]
        let inExt = (input.format ?? URL(filePath: input.path).pathExtension).lowercased()

        // 1. Direct bit-exact path for raw PCM inputs (u8, s16le, s24le)
        if hasNoDSP, let rawFmtStr = input.format, let rawFmt = AudioSampleFormat(ffmpegFormat: rawFmtStr),
            rawFmt == .u8 || rawFmt == .s16le || rawFmt == .s24le
        {
            let rawData = try Data(contentsOf: URL(filePath: input.path))
            let sr = normJob.sampleRate ?? 44_100
            let ch = normJob.channels ?? 1
            let ttaData = try TTACodec.encodeRawPCM(
                rawData, sampleRate: sr, channels: ch, bitsPerSample: rawFmt.bitDepth)
            try await writeDataStaged(ttaData, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        // 2. Direct bit-exact path for uncompressed PCM WAV inputs (8/16/24-bit)
        if hasNoDSP, inExt == "wav",
            let wavPCM = TTACodec.readLosslessPCMFromWAV(url: URL(filePath: input.path))
        {
            let sameRate = normJob.sampleRate == nil || normJob.sampleRate == wavPCM.sampleRate
            let sameChannels = normJob.channels == nil || normJob.channels == wavPCM.channels
            if sameRate && sameChannels {
                let ttaData = try TTACodec.encode(
                    samples: wavPCM.samples,
                    sampleRate: wavPCM.sampleRate,
                    channels: wavPCM.channels,
                    bitsPerSample: wavPCM.bitsPerSample
                )
                try await writeDataStaged(ttaData, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
        }

        // 3. Direct bit-exact path for TTA -> TTA re-encode
        if hasNoDSP, inExt == "tta" {
            let srcBytes = try Data(contentsOf: URL(filePath: input.path))
            let decoded = try TTACodec.decode(srcBytes)
            if (normJob.sampleRate == nil || normJob.sampleRate == decoded.header.sampleRate)
                && (normJob.channels == nil || normJob.channels == decoded.header.channels)
            {
                let ttaData = try TTACodec.encode(
                    samples: decoded.samples,
                    sampleRate: decoded.header.sampleRate,
                    channels: decoded.header.channels,
                    bitsPerSample: decoded.header.bitsPerSample
                )
                try await writeDataStaged(ttaData, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
        }

        // 4. General audio pipeline (lavfi, compressed inputs, resampling, or DSP filters)
        let targetRate = normJob.sampleRate ?? 44_100
        let targetChannels = max(1, normJob.channels ?? 1)
        var samples = try await AudioPipeline.decodeInputToFloatSamples(
            input: input, sampleRate: targetRate, channels: targetChannels)
        let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(targetRate), channels: targetChannels)
        if !dsp.isIdentity {
            dsp.process(&samples)
            samples.append(contentsOf: dsp.flush())
        }
        let pcm16 = samples.map { s -> Int16 in
            Int16(clamping: Int((max(-1.0, min(1.0, s)) * 32767.0).rounded()))
        }
        let ttaData = try TTACodec.encode(
            samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        try await writeDataStaged(ttaData, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runWavPackMuxer(job: TranscodeJob) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs, stageTTAAsWAV: false)
        defer { scope.cleanup() }
        var normJob = job
        normJob.inputs = scope.inputs

        let filters = try AudioFilter.parseChain(normJob.audioFilterGraph)
        let hasNoDSP = filters.isEmpty
        let input = normJob.inputs[0]
        let inExt = (input.format ?? URL(filePath: input.path).pathExtension).lowercased()

        // 1. Direct bit-exact path for raw PCM inputs (u8, s16le, s24le)
        if hasNoDSP, let rawFmtStr = input.format, let rawFmt = AudioSampleFormat(ffmpegFormat: rawFmtStr),
            rawFmt == .u8 || rawFmt == .s16le || rawFmt == .s24le
        {
            let rawData = try Data(contentsOf: URL(filePath: input.path))
            let sr = normJob.sampleRate ?? 44_100
            let ch = normJob.channels ?? 1
            let wvData = try WavPackCodec.encodeRawPCM(
                rawData, sampleRate: sr, channels: ch, bitsPerSample: rawFmt.bitDepth)
            try await writeDataStaged(wvData, to: job.outputPath, overwrite: job.overwriteExisting)
            return
        }

        // 2. Direct bit-exact path for uncompressed PCM WAV inputs (8/16/24-bit)
        if hasNoDSP, inExt == "wav",
            let wavPCM = TTACodec.readLosslessPCMFromWAV(url: URL(filePath: input.path))
        {
            let sameRate = normJob.sampleRate == nil || normJob.sampleRate == wavPCM.sampleRate
            let sameChannels = normJob.channels == nil || normJob.channels == wavPCM.channels
            if sameRate && sameChannels {
                let wvData = try WavPackCodec.encode(
                    samples: wavPCM.samples,
                    sampleRate: wavPCM.sampleRate,
                    channels: wavPCM.channels,
                    bitsPerSample: wavPCM.bitsPerSample
                )
                try await writeDataStaged(wvData, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
        }

        // 3. Direct bit-exact path for WavPack -> WavPack re-encode
        if hasNoDSP, inExt == "wv" || inExt == "wavpack" {
            let srcBytes = try Data(contentsOf: URL(filePath: input.path))
            let decoded = try WavPackCodec.decode(srcBytes)
            if (normJob.sampleRate == nil || normJob.sampleRate == decoded.info.sampleRate)
                && (normJob.channels == nil || normJob.channels == decoded.info.channels)
            {
                let wvData = try WavPackCodec.encode(
                    samples: decoded.samples,
                    sampleRate: decoded.info.sampleRate,
                    channels: decoded.info.channels,
                    bitsPerSample: decoded.info.bitsPerSample
                )
                try await writeDataStaged(wvData, to: job.outputPath, overwrite: job.overwriteExisting)
                return
            }
        }

        // 4. General audio pipeline
        let targetRate = normJob.sampleRate ?? 44_100
        let targetChannels = max(1, normJob.channels ?? 1)
        var samples = try await AudioPipeline.decodeInputToFloatSamples(
            input: input, sampleRate: targetRate, channels: targetChannels)
        let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(targetRate), channels: targetChannels)
        if !dsp.isIdentity {
            dsp.process(&samples)
            samples.append(contentsOf: dsp.flush())
        }
        let pcm16 = samples.map { s -> Int16 in
            Int16(clamping: Int((max(-1.0, min(1.0, s)) * 32767.0).rounded()))
        }
        let wvData = try WavPackCodec.encode(
            samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        try await writeDataStaged(wvData, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runHuffYUVMuxer(job: TranscodeJob) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-hfyu-enc-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawFile = dir.appending(component: "frames.bgra")
        var rawJob = job
        rawJob.videoCodec = nil
        rawJob.audioCodec = nil
        rawJob.disableAudio = true
        rawJob.outputFormat = "rawvideo"
        rawJob.outputPixelFormat = .bgra
        rawJob.outputPath = rawFile.path(percentEncoded: false)
        rawJob.overwriteExisting = true
        try await run(job: rawJob)

        let rawBytes = Array(try Data(contentsOf: rawFile))
        let fps = job.outputFrameRate ?? job.inputs.first?.frameRate ?? 25.0

        // Determine frame dimensions from probe, input spec, or video filter chain
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters)
        let width: Int
        let height: Int
        if let dims = job.inputs.first?.dimensions {
            let outDims = processor.outputDimensions(for: dims)
            width = outDims.width
            height = outDims.height
        } else if job.inputFormat == "lavfi", let src = try? LavfiSourceKind.parse(job.inputPath) {
            let srcDims: VideoDimensions? =
                switch src {
                case .testsrc(let d, _, _), .testsrc2(let d, _, _), .smptebars(let d, _, _),
                    .rgbtestsrc(let d, _, _), .color(_, let d, _, _), .pattern(_, let d, _, _),
                    .coreimagesrc(_, let d, _, _):
                    d
                default:
                    nil
                }
            guard let dims = srcDims else {
                throw FFmpegError.mediaFailure("HuffYUV requires a video source.")
            }
            let outDims = processor.outputDimensions(for: dims)
            width = outDims.width
            height = outDims.height
        } else if let probe = try? await MediaProbe.inspect(path: job.inputPath),
            let vs = probe.streams?.first(where: { $0.codec_type == "video" }),
            let w = vs.width, let h = vs.height
        {
            let dims = try VideoDimensions(width: Int(w), height: Int(h))
            let outDims = processor.outputDimensions(for: dims)
            width = outDims.width
            height = outDims.height
        } else {
            throw FFmpegError.mediaFailure("Cannot determine video dimensions for HuffYUV export.")
        }

        let frameSize = width * height * 4
        guard frameSize > 0, rawBytes.count >= frameSize else {
            throw FFmpegError.incompletePixelData
        }
        let frameCount = rawBytes.count / frameSize
        let wantAlpha = (job.outputPixelFormat == .bgra || job.outputPixelFormat == .rgba)
        var framesBGRA: [[UInt8]] = []
        framesBGRA.reserveCapacity(frameCount)
        for i in 0..<frameCount {
            let base = i * frameSize
            framesBGRA.append(Array(rawBytes[base..<(base + frameSize)]))
        }
        let aviData = try HuffYUVCodec.encodeAVI(
            width: width,
            height: height,
            fps: fps,
            bpp: wantAlpha ? 32 : 24,
            framesBGRA: framesBGRA
        )
        try await writeDataStaged(aviData, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runV17AudioContainerMuxer(job: TranscodeJob, format: String) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
        defer { scope.cleanup() }
        var normJob = job
        normJob.inputs = scope.inputs
        guard let input = normJob.inputs.first else {
            throw FFmpegError.invalidArguments("Missing input for \(format) muxer")
        }
        let targetRate = (format == "ilbc") ? 8_000 : (normJob.sampleRate ?? 44_100)
        let targetChannels = (format == "ilbc") ? 1 : max(1, normJob.channels ?? 1)
        var samples = try await AudioPipeline.decodeInputToFloatSamples(
            input: input, sampleRate: targetRate, channels: targetChannels)
        let filters = try AudioFilter.parseChain(normJob.audioFilterGraph)
        let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(targetRate), channels: targetChannels)
        if !dsp.isIdentity {
            dsp.process(&samples)
            samples.append(contentsOf: dsp.flush())
        }
        let encoded: Data
        if format == "ilbc" {
            encoded = try V17AppleFrameworkCodecs.encodeILBCFile(samples: samples, modeMs: 20)
        } else {
            let pcm16 = samples.map { Int16(clamping: Int((max(-1.0, min(1.0, $0)) * 32767.0).rounded())) }
            switch format {
            case "w64":
                encoded = V17RawESAndAudioContainers.encodeW64(
                    samples: pcm16, sampleRate: targetRate, channels: targetChannels)
            case "sox":
                encoded = V17RawESAndAudioContainers.encodeSoX(
                    samples: pcm16, sampleRate: targetRate, channels: targetChannels)
            case "ircam":
                encoded = V17RawESAndAudioContainers.encodeIRCAM(
                    samples: pcm16, sampleRate: targetRate, channels: targetChannels)
            default:  // voc
                encoded = V17RawESAndAudioContainers.encodeVOC(
                    samples: pcm16, sampleRate: targetRate, channels: targetChannels)
            }
        }
        try await writeDataStaged(encoded, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runV18UtilityMuxer(job: TranscodeJob, format: String) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-v18util-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pcmURL = dir.appending(component: "payload.s16le")
        var pcmJob = job
        pcmJob.outputPath = pcmURL.path(percentEncoded: false)
        pcmJob.outputFormat = "s16le"
        pcmJob.overwriteExisting = true
        let sr = job.sampleRate ?? 44_100
        let text: String
        if (try? await run(job: pcmJob)) != nil, let payload = try? Data(contentsOf: pcmURL), !payload.isEmpty {
            if format == "streamhash" {
                text = V18FormatsAndContainers.formatStreamHash(
                    streamData: payload, timebaseDen: sr, mediaType: "audio", codecID: "pcm_s16le")
            } else if format == "mkvtimestamp_v2" {
                let frameBytes = max(2, sr / 50 * 2)
                let count = max(1, (payload.count + frameBytes - 1) / frameBytes)
                text = V18FormatsAndContainers.formatMKVTimestampV2(
                    ptsMilliseconds: (0..<count).map { Int64($0 * 20) })
            } else {
                text = V18FormatsAndContainers.formatFrameChecksums(
                    frames: [(pts: 0, duration: Int64(payload.count / 2), data: payload)],
                    timebaseDen: sr, mediaType: "audio", codecID: "pcm_s16le", hashMode: format)
            }
        } else {
            let raw = (try? Data(contentsOf: URL(filePath: job.inputPath))) ?? Data()
            if format == "streamhash" {
                text = V18FormatsAndContainers.formatStreamHash(
                    streamData: raw, timebaseDen: 25, mediaType: "video", codecID: "rawvideo")
            } else if format == "mkvtimestamp_v2" {
                text = V18FormatsAndContainers.formatMKVTimestampV2(ptsMilliseconds: [0])
            } else {
                text = V18FormatsAndContainers.formatFrameChecksums(
                    frames: [(pts: 0, duration: 1, data: raw)],
                    timebaseDen: 25, mediaType: "video", codecID: "rawvideo", hashMode: format)
            }
        }
        try await writeDataStaged(Data(text.utf8), to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runV18AudioContainerMuxer(job: TranscodeJob, format: String) async throws {
        let scope = try await NormalizedJobScope.prepare(inputs: job.inputs)
        defer { scope.cleanup() }
        var normJob = job
        normJob.inputs = scope.inputs
        guard let input = normJob.inputs.first else {
            throw FFmpegError.invalidArguments("Missing input for \(format) muxer")
        }
        let targetRate =
            (format == "alp") ? 22_050 : ((format == "daud") ? 96_000 : (normJob.sampleRate ?? 8_000))
        let targetChannels = (format == "daud") ? 6 : max(1, normJob.channels ?? 1)
        var samples = try await AudioPipeline.decodeInputToFloatSamples(
            input: input, sampleRate: targetRate, channels: targetChannels)
        let filters = try AudioFilter.parseChain(normJob.audioFilterGraph)
        let dsp = AudioDSPProcessor(filters: filters, sampleRate: Double(targetRate), channels: targetChannels)
        if !dsp.isIdentity {
            dsp.process(&samples)
            samples.append(contentsOf: dsp.flush())
        }
        let pcm16 = samples.map { Int16(clamping: Int((max(-1.0, min(1.0, $0)) * 32767.0).rounded())) }
        let encoded: Data
        switch format {
        case "adx":
            encoded = V18FormatsAndContainers.encodeADX(
                samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        case "ast":
            encoded = V18FormatsAndContainers.encodeAST(
                samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        case "rso":
            encoded = V18FormatsAndContainers.encodeRSO(samples: pcm16, sampleRate: targetRate)
        case "kvag":
            encoded = V18FormatsAndContainers.encodeKVAG(
                samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        case "alp":
            encoded = V18FormatsAndContainers.encodeALP(
                samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        case "apm":
            encoded = V18FormatsAndContainers.encodeAPM(
                samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        case "argo_asf":
            encoded = V18FormatsAndContainers.encodeArgoASF(
                samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        case "wsaud":
            encoded = V18FormatsAndContainers.encodeWSAUD(
                samples: pcm16, sampleRate: targetRate, channels: targetChannels)
        default:
            let pcm24 = samples.map { Int32(clamping: Int((max(-1.0, min(1.0, $0)) * 8_388_607.0).rounded())) }
            encoded = V18FormatsAndContainers.encodeDAUD(samples24: pcm24)
        }
        try await writeDataStaged(encoded, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func runRawAnnexBMuxer(job: TranscodeJob, isHEVC: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-annexb-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tempMP4 = dir.appending(component: "staged.mp4")
        var stageJob = job
        stageJob.outputPath = tempMP4.path(percentEncoded: false)
        stageJob.outputFormat = "mp4"
        stageJob.disableAudio = true
        if stageJob.videoCodec == nil || stageJob.videoCodec == "copy" {
            let inExt = URL(filePath: job.inputPath).pathExtension.lowercased()
            if !["mp4", "mov", "m4v"].contains(inExt) {
                stageJob.videoCodec = isHEVC ? "hevc" : "h264"
            }
        }
        stageJob.overwriteExisting = true
        try await run(job: stageJob)

        let outURL = URL(filePath: job.outputPath)
        try await V17RawESAndAudioContainers.muxRawAnnexBFromAsset(
            inputURL: tempMP4, outputURL: outURL, isHEVC: isHEVC, overwrite: job.overwriteExisting ?? false)
    }

    private static func exportRawVideoToImage(job: TranscodeJob, formatExtension: String) async throws {
        guard let dims = job.inputs.first?.dimensions else {
            throw FFmpegError.invalidArguments("Rawvideo input requires -s WxH dimensions")
        }
        let srcFmt = job.inputs.first?.pixelFormat ?? .rgba
        let rawData = try Data(contentsOf: URL(filePath: job.inputPath))
        let frameSize = srcFmt.frameByteCount(width: dims.width, height: dims.height)
        guard rawData.count >= frameSize else {
            throw FFmpegError.incompletePixelData
        }
        let filters = try VideoFilter.parseChain(job.videoFilterGraph)
        let processor = VideoFilterProcessor(filters: filters, explicitOutputSize: job.outputDimensions)
        let srcBytes = Array(rawData.prefix(frameSize))
        var rgbaBytes = [UInt8](repeating: 0, count: dims.width * dims.height * 4)
        try RawPixelPipeline.convertFrame(
            src: srcBytes.span, srcFormat: srcFmt, srcDims: dims,
            dst: &rgbaBytes, dstFormat: .rgba, dstDims: dims)
        let bgra = VideoFilterProcessor.makeBGRAFromPackedRGBA(rgbaBytes, width: dims.width, height: dims.height)
        let processed = processor.processBuffer(bgra, timeSeconds: 0, frameIndex: 0)
        let encoded = try processor.encodeImage(from: processed, formatExtension: formatExtension)
        try await writeDataStaged(encoded, to: job.outputPath, overwrite: job.overwriteExisting)
    }

    private static func writeDataStaged(_ data: Data, to path: String, overwrite: Bool?) async throws {
        guard
            let dest = try OutputStaging.prepareDestination(
                path: path, overwrite: overwrite, allowPipe: true)
        else {
            FileHandle.standardOutput.write(data)
            return
        }
        try await OutputStaging.stageAndPublish(to: dest, overwrite: overwrite) { staged in
            try data.write(to: staged, options: .atomic)
        }
    }

    private static func readExactly(from fd: FileDescriptor, into buffer: inout [UInt8])
        throws(FFmpegError) -> Int
    {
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

extension VideoFilter {
    fileprivate var needsPixelProcessing: Bool {
        switch self {
        case .null, .fps, .setpts:
            return false
        default:
            return true
        }
    }
}

extension VideoFilterProcessor {
    fileprivate var needsBGRAPixelProcessing: Bool {
        explicitOutputSize != nil || filters.contains(where: \.needsPixelProcessing)
    }
}
