import AVFoundation
import CoreMedia
import Foundation
import ImageIO

public struct MediaProbe: Encodable, Sendable {
    public struct Format: Encodable, Sendable {
        public let filename: String
        public let nb_streams: Int
        public let format_name: String
        public let format_long_name: String
        public let start_time: String?
        public let duration: String?
        public let size: String?
        public let bit_rate: String?
        public let tags: [String: String]?
    }

    public struct Stream: Encodable, Sendable {
        public let index: Int
        public let id: String
        public let codec_name: String?
        public let codec_long_name: String?
        public let codec_type: String
        public let codec_tag_string: String?
        public let media_subtype: String?
        public let width: Int32?
        public let height: Int32?
        public let pix_fmt: String?
        public let r_frame_rate: String?
        public let avg_frame_rate: String?
        public let start_time: String?
        public let duration: String?
        public let bit_rate: String?
        public let sample_fmt: String?
        public let sample_rate: String?
        public let channels: UInt32?
        public let bits_per_sample: UInt32?
        public let tags: [String: String]?
    }

    public struct Chapter: Encodable, Sendable {
        public let id: Int
        public let start_time: String?
        public let end_time: String?
        public let tags: [String: String]?
    }

    public let streams: [Stream]?
    public let format: Format?
    public let chapters: [Chapter]?

    public static func inspect(options: ProbeOptions) async throws -> MediaProbe {
        let full: MediaProbe
        if options.path == "-" || options.path == "pipe:0" {
            let spooled = try PipeInputSpooler.spoolStandardInput(formatHint: nil)
            defer { spooled.cleanup() }
            full = try await inspect(path: spooled.url.path(percentEncoded: false), displayPath: options.path)
        } else {
            full = try await inspect(path: options.path, displayPath: options.path)
        }

        let filteredStreams: [Stream]?
        if options.showStreams {
            let all = full.streams ?? []
            filteredStreams = options.selectStreams.map { select(streams: all, specifier: $0) } ?? all
        } else {
            filteredStreams = nil
        }

        return MediaProbe(
            streams: filteredStreams,
            format: options.showFormat ? full.format : nil,
            chapters: options.showChapters ? (full.chapters ?? []) : nil
        )
    }

    public static func inspect(path: String) async throws -> MediaProbe {
        try await inspect(path: path, displayPath: path)
    }

    private static func inspect(path: String, displayPath: String) async throws -> MediaProbe {
        let url: URL
        var fileSize: Int?
        if path.hasPrefix("http://") || path.hasPrefix("https://"), let remote = URL(string: path) {
            url = remote
        } else {
            url = URL(filePath: path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                throw FFmpegError.inputNotFound(displayPath)
            }
            fileSize = values.fileSize
        }

        // Check pure-Swift / ImageIO containers first if AVURLAsset cannot open them directly
        let ext = url.pathExtension.lowercased()
        if ["gif", "bmp", "ppm", "pgm", "pam", "png", "jpg", "jpeg", "webp", "tiff", "tif", "heic"].contains(ext),
           let imageProbe = inspectImage(url: url, displayPath: displayPath, fileSize: fileSize, ext: ext) {
            return imageProbe
        }
        if ["srt", "vtt", "ass", "ssa"].contains(ext),
           let subProbe = try? inspectSubtitleFile(url: url, displayPath: displayPath, fileSize: fileSize, ext: ext) {
            return subProbe
        }
        if ["mkv", "webm"].contains(ext) {
            return try MatroskaContainer.probe(url: url, displayPath: displayPath)
        }
        if ["ts", "m2ts"].contains(ext) {
            return try MpegTSContainer.probe(url: url, displayPath: displayPath)
        }

        let asset = AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let (tracks, duration, commonMetadata) = try await asset.load(
            .tracks,
            .duration,
            .commonMetadata
        )

        var streams: [Stream] = []
        streams.reserveCapacity(tracks.count)

        for (index, track) in tracks.enumerated() {
            let (descriptions, timeRange, nominalFPS, dataRate, trackMetadata) = try await track.load(
                .formatDescriptions,
                .timeRange,
                .nominalFrameRate,
                .estimatedDataRate,
                .commonMetadata
            )

            let description = descriptions.first
            let mediaType = track.mediaType
            let subtypeCode = description.map(CMFormatDescriptionGetMediaSubType)
            let fourCCString = subtypeCode.flatMap(fourCC)

            let dimensions = mediaType == .video
                ? description.map(CMVideoFormatDescriptionGetDimensions)
                : nil
            let audioASBD = mediaType == .audio
                ? description.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                : nil

            let codecDetails = describeCodec(
                mediaType: mediaType,
                fourCC: fourCCString,
                asbd: audioASBD
            )

            let fpsString = (mediaType == .video && nominalFPS > 0)
                ? formatFrameRate(Double(nominalFPS))
                : nil

            let streamBitRate = dataRate > 0 ? String(Int(dataRate.rounded())) : nil
            let trackTags = await extractTags(from: trackMetadata)

            streams.append(Stream(
                index: index,
                id: "0x" + String(UInt32(bitPattern: track.trackID), radix: 16),
                codec_name: codecDetails.name,
                codec_long_name: codecDetails.longName,
                codec_type: codecType(mediaType),
                codec_tag_string: fourCCString,
                media_subtype: fourCCString,
                width: dimensions?.width,
                height: dimensions?.height,
                pix_fmt: mediaType == .video ? inferPixelFormat(fourCC: fourCCString) : nil,
                r_frame_rate: fpsString,
                avg_frame_rate: fpsString,
                start_time: seconds(timeRange.start),
                duration: seconds(timeRange.duration),
                bit_rate: streamBitRate,
                sample_fmt: audioASBD.map(inferSampleFormat),
                sample_rate: audioASBD.map { decimal($0.mSampleRate, places: 0) },
                channels: audioASBD?.mChannelsPerFrame,
                bits_per_sample: audioASBD.flatMap { $0.mBitsPerChannel > 0 ? $0.mBitsPerChannel : nil },
                tags: trackTags.isEmpty ? nil : trackTags
            ))
        }

        let durationSeconds = duration.seconds
        let bitRateString: String? = if let size = fileSize, durationSeconds.isFinite, durationSeconds > 0 {
            String(Int((Double(size) * 8.0 / durationSeconds).rounded()))
        } else {
            nil
        }

        let formatInfo = containerFormatInfo(for: ext)
        let formatTags = await extractTags(from: commonMetadata)
        let chapters = await extractChapters(from: asset)

        return MediaProbe(
            streams: streams,
            format: Format(
                filename: displayPath,
                nb_streams: streams.count,
                format_name: formatInfo.name,
                format_long_name: formatInfo.longName,
                start_time: "0.000000",
                duration: seconds(duration),
                size: fileSize.map(String.init),
                bit_rate: bitRateString,
                tags: formatTags.isEmpty ? nil : formatTags
            ),
            chapters: chapters.isEmpty ? nil : chapters
        )
    }

    public func render(options: ProbeOptions) throws -> String {
        switch options.outputFormat {
        case .json:
            return try renderJSON(showEntries: options.showEntries)
        case .compact, .default, .csv:
            return renderText(options: options)
        }
    }

    public func render(format: ProbeOutputFormat) throws -> String {
        try render(options: ProbeOptions(path: self.format?.filename ?? "", outputFormat: format))
    }

    private func renderJSON(showEntries: [String: Set<String>]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let rawData = try encoder.encode(self)
        guard !showEntries.isEmpty,
              var root = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            return String(decoding: rawData, as: UTF8.self) + "\n"
        }

        if let formatKeys = showEntries["format"], !formatKeys.isEmpty,
           let fmt = root["format"] as? [String: Any] {
            root["format"] = fmt.filter { formatKeys.contains($0.key) }
        }
        if let streamKeys = showEntries["stream"], !streamKeys.isEmpty,
           let arr = root["streams"] as? [[String: Any]] {
            root["streams"] = arr.map { dict in dict.filter { streamKeys.contains($0.key) } }
        }
        let filteredData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: filteredData, as: UTF8.self) + "\n"
    }

    private func renderText(options: ProbeOptions) -> String {
        var lines: [String] = []
        let format = options.outputFormat
        let streamAllow = options.showEntries["stream"]
        let formatAllow = options.showEntries["format"]

        func appendFields(_ pairs: [(String, String)], section: String, allow: Set<String>?) {
            let filtered = pairs.filter { key, _ in
                guard let allow, !allow.isEmpty else { return true }
                return allow.contains(key)
            }
            if format == .compact || format == .csv {
                let sep = format == .csv ? "," : "|"
                let body = filtered.map { options.noKey ? $0.1 : "\($0.0)=\($0.1)" }.joined(separator: sep)
                let prefix = options.noPrintWrappers ? "" : "\(section)\(sep)"
                lines.append(prefix + body)
            } else {
                if !options.noPrintWrappers { lines.append("[\(section.uppercased())]") }
                for (k, v) in filtered {
                    lines.append(options.noKey ? v : "\(k)=\(v)")
                }
                if !options.noPrintWrappers { lines.append("[/\(section.uppercased())]") }
            }
        }

        if let streams {
            for stream in streams {
                var pairs: [(String, String)] = [
                    ("index", "\(stream.index)"),
                    ("id", stream.id),
                    ("codec_name", stream.codec_name ?? "unknown"),
                    ("codec_type", stream.codec_type),
                ]
                if let w = stream.width { pairs.append(("width", "\(w)")) }
                if let h = stream.height { pairs.append(("height", "\(h)")) }
                if let fps = stream.r_frame_rate { pairs.append(("r_frame_rate", fps)) }
                if let sr = stream.sample_rate { pairs.append(("sample_rate", sr)) }
                if let ch = stream.channels { pairs.append(("channels", "\(ch)")) }
                if let dur = stream.duration { pairs.append(("duration", dur)) }
                appendFields(pairs, section: "stream", allow: streamAllow)
            }
        }

        if let fmt = self.format {
            let pairs: [(String, String)] = [
                ("filename", fmt.filename),
                ("nb_streams", "\(fmt.nb_streams)"),
                ("format_name", fmt.format_name),
                ("duration", fmt.duration ?? "N/A"),
                ("size", fmt.size ?? "N/A"),
                ("bit_rate", fmt.bit_rate ?? "N/A"),
            ]
            appendFields(pairs, section: "format", allow: formatAllow)
        }

        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Non-AVFoundation Probing

    private static func inspectImage(url: URL, displayPath: String, fileSize: Int?, ext: String) -> MediaProbe? {
        if ["ppm", "pgm", "pam"].contains(ext),
           let netpbm = try? NetpbmImage.inspectHeader(url: url) {
            let stream = Stream(
                index: 0, id: "0x0",
                codec_name: ext, codec_long_name: "Netpbm \(ext.uppercased())",
                codec_type: "video", codec_tag_string: ext, media_subtype: ext,
                width: Int32(netpbm.width), height: Int32(netpbm.height),
                pix_fmt: netpbm.pixelFormat.rawValue,
                r_frame_rate: "25/1", avg_frame_rate: "25/1",
                start_time: "0.000000", duration: "0.040000",
                bit_rate: nil, sample_fmt: nil, sample_rate: nil,
                channels: nil, bits_per_sample: nil, tags: nil
            )
            return MediaProbe(
                streams: [stream],
                format: Format(
                    filename: displayPath, nb_streams: 1,
                    format_name: "\(ext)_pipe", format_long_name: "piped \(ext) sequence",
                    start_time: "0.000000", duration: "0.040000",
                    size: fileSize.map(String.init), bit_rate: nil, tags: nil
                ),
                chapters: nil
            )
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }

        var totalDuration = 0.0
        if ext == "gif" && frameCount > 1 {
            for i in 0..<frameCount {
                let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                let gifDict = p?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let delay = (gifDict?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                    ?? (gifDict?[kCGImagePropertyGIFDelayTime] as? Double)
                    ?? 0.1
                totalDuration += max(0.02, delay)
            }
        }
        let durStr = totalDuration > 0 ? decimal(totalDuration, places: 6) : "0.040000"
        let fps = (totalDuration > 0 && frameCount > 1) ? formatFrameRate(Double(frameCount) / totalDuration) : "25/1"

        let stream = Stream(
            index: 0, id: "0x0",
            codec_name: ext == "jpg" ? "mjpeg" : ext,
            codec_long_name: "ImageIO \(ext.uppercased())",
            codec_type: "video", codec_tag_string: ext, media_subtype: ext,
            width: Int32(w), height: Int32(h), pix_fmt: "rgba",
            r_frame_rate: fps, avg_frame_rate: fps,
            start_time: "0.000000", duration: durStr,
            bit_rate: nil, sample_fmt: nil, sample_rate: nil,
            channels: nil, bits_per_sample: nil, tags: nil
        )
        return MediaProbe(
            streams: [stream],
            format: Format(
                filename: displayPath, nb_streams: 1,
                format_name: ext, format_long_name: "ImageIO \(ext.uppercased())",
                start_time: "0.000000", duration: durStr,
                size: fileSize.map(String.init), bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }

    private static func inspectSubtitleFile(url: URL, displayPath: String, fileSize: Int?, ext: String) throws -> MediaProbe {
        let cues = try SubtitleDocument.parse(url: url)
        let lastEnd = cues.map(\.endSeconds).max() ?? 0.0
        let durStr = decimal(lastEnd, places: 6)
        let codecName = ext == "vtt" ? "webvtt" : (ext == "ssa" ? "ass" : ext)
        let stream = Stream(
            index: 0, id: "0x0",
            codec_name: codecName, codec_long_name: "Subtitle (\(codecName.uppercased()))",
            codec_type: "subtitle", codec_tag_string: codecName, media_subtype: codecName,
            width: nil, height: nil, pix_fmt: nil, r_frame_rate: nil, avg_frame_rate: nil,
            start_time: "0.000000", duration: durStr, bit_rate: nil,
            sample_fmt: nil, sample_rate: nil, channels: nil, bits_per_sample: nil, tags: nil
        )
        return MediaProbe(
            streams: [stream],
            format: Format(
                filename: displayPath, nb_streams: 1,
                format_name: codecName, format_long_name: "\(codecName.uppercased()) subtitle",
                start_time: "0.000000", duration: durStr,
                size: fileSize.map(String.init), bit_rate: nil, tags: nil
            ),
            chapters: nil
        )
    }

    // MARK: - Helpers

    private static func extractChapters(from asset: AVURLAsset) async -> [Chapter] {
        guard let locales = try? await asset.load(.availableChapterLocales),
              let firstLocale = locales.first,
              let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: firstLocale) else {
            return []
        }
        var result: [Chapter] = []
        for (idx, group) in groups.enumerated() {
            let start = group.timeRange.start
            let end = group.timeRange.start + group.timeRange.duration
            let tags = await extractTags(from: group.items)
            result.append(Chapter(
                id: idx,
                start_time: seconds(start),
                end_time: seconds(end),
                tags: tags.isEmpty ? nil : tags
            ))
        }
        return result
    }

    private static func select(streams: [Stream], specifier: String) -> [Stream] {
        let parts = specifier.split(separator: ":", maxSplits: 1)
        let typeChar = parts.first.map(String.init) ?? ""
        let targetType: String? = switch typeChar {
        case "v": "video"
        case "a": "audio"
        case "s": "subtitle"
        case "d": "data"
        default: nil
        }
        let filtered = targetType.map { t in streams.filter { $0.codec_type == t } } ?? streams
        if parts.count == 2, let idx = Int(parts[1]) {
            return idx < filtered.count ? [filtered[idx]] : []
        }
        if let directIdx = Int(specifier), targetType == nil {
            return directIdx < streams.count ? [streams[directIdx]] : []
        }
        return filtered
    }

    private static func extractTags(from items: [AVMetadataItem]) async -> [String: String] {
        var tags: [String: String] = [:]
        for item in items {
            guard let key = item.commonKey?.rawValue else { continue }
            if let stringVal = try? await item.load(.stringValue), !stringVal.isEmpty {
                tags[key] = stringVal
            }
        }
        return tags
    }

    private static func codecType(_ type: AVMediaType) -> String {
        switch type {
        case .video: "video"
        case .audio: "audio"
        case .subtitle, .text, .closedCaption: "subtitle"
        case .metadata, .timecode: "data"
        default: "unknown"
        }
    }

    private static func fourCC(_ value: FourCharCode) -> String? {
        let be = value.bigEndian
        let bytes: InlineArray<4, UInt8> = [
            UInt8((be >> 0) & 0xff),
            UInt8((be >> 8) & 0xff),
            UInt8((be >> 16) & 0xff),
            UInt8((be >> 24) & 0xff),
        ]
        var ascii = [UInt8]()
        ascii.reserveCapacity(4)
        for i in 0..<4 {
            let b = bytes[i]
            guard (32...126).contains(b) else { return nil }
            ascii.append(b)
        }
        return String(decoding: ascii, as: UTF8.self)
    }

    private static func describeCodec(
        mediaType: AVMediaType,
        fourCC: String?,
        asbd: AudioStreamBasicDescription?
    ) -> (name: String?, longName: String?) {
        let tag = fourCC?.trimmingCharacters(in: .whitespaces).lowercased()
        switch tag {
        case "avc1", "avc3": return ("h264", "H.264 / AVC / MPEG-4 AVC")
        case "hvc1", "hev1": return ("hevc", "H.265 / HEVC (High Efficiency Video Coding)")
        case "ap4h", "apch", "apcn", "apcs", "apco", "ap4x": return ("prores", "Apple ProRes (iCodec Pro)")
        case "av01": return ("av1", "Alliance for Open Media AV1")
        case "mp4v": return ("mpeg4", "MPEG-4 part 2")
        case "jpeg", "mjpa", "mjpb", "dmb1": return ("mjpeg", "Motion JPEG")
        case "png": return ("png", "PNG (Portable Network Graphics) image")
        case "aac", "mp4a": return ("aac", "AAC (Advanced Audio Coding)")
        case "alac": return ("alac", "ALAC (Apple Lossless Audio Codec)")
        case "flac": return ("flac", "FLAC (Free Lossless Audio Codec)")
        case ".mp3", "mp3": return ("mp3", "MP3 (MPEG audio layer 3)")
        case "opus": return ("opus", "Opus")
        case "ac-3": return ("ac3", "ATSC A/52A (AC-3)")
        case "ec-3": return ("eac3", "ATSC A/52B (E-AC-3)")
        case "tx3g", "text": return ("mov_text", "3GPP Timed Text")
        case "lpcm", "sowt", "twos", "fl32", "fl64", "in24", "in32", "raw":
            if let asbd {
                return pcmCodecName(asbd: asbd, tag: tag)
            }
            return ("pcm_s16le", "PCM signed 16-bit little-endian")
        default:
            if mediaType == .audio, let asbd, asbd.mFormatID == kAudioFormatLinearPCM {
                return pcmCodecName(asbd: asbd, tag: tag)
            }
            return (tag, nil)
        }
    }

    private static func pcmCodecName(asbd: AudioStreamBasicDescription, tag: String?) -> (String, String) {
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isBigEndian = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0 || tag == "twos"
        let isSigned = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let endian = isBigEndian ? "be" : "le"

        if isFloat {
            return asbd.mBitsPerChannel == 64
                ? ("pcm_f64\(endian)", "PCM 64-bit floating point \(isBigEndian ? "big" : "little")-endian")
                : ("pcm_f32\(endian)", "PCM 32-bit floating point \(isBigEndian ? "big" : "little")-endian")
        }
        switch asbd.mBitsPerChannel {
        case 8:
            return isSigned
                ? ("pcm_s8", "PCM signed 8-bit")
                : ("pcm_u8", "PCM unsigned 8-bit")
        case 24:
            return ("pcm_s24\(endian)", "PCM signed 24-bit \(isBigEndian ? "big" : "little")-endian")
        case 32:
            return ("pcm_s32\(endian)", "PCM signed 32-bit \(isBigEndian ? "big" : "little")-endian")
        default:
            return ("pcm_s16\(endian)", "PCM signed 16-bit \(isBigEndian ? "big" : "little")-endian")
        }
    }

    private static func inferPixelFormat(fourCC: String?) -> String? {
        switch fourCC?.lowercased() {
        case "avc1", "avc3", "hvc1", "hev1", "av01", "mp4v": "yuv420p"
        case "apch", "apcn", "apcs", "apco": "yuv422p10le"
        case "ap4h", "ap4x": "yuva444p10le"
        case "bgra": "bgra"
        case "rgba": "rgba"
        default: nil
        }
    }

    private static func inferSampleFormat(_ asbd: AudioStreamBasicDescription) -> String {
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        if isFloat {
            return asbd.mBitsPerChannel == 64 ? "dbl" : "flt"
        }
        switch asbd.mBitsPerChannel {
        case 8: return "u8"
        case 32: return "s32"
        default: return "s16"
        }
    }

    private static func formatFrameRate(_ fps: Double) -> String {
        if abs(fps - 23.976) < 0.01 { return "24000/1001" }
        if abs(fps - 29.97) < 0.01 { return "30000/1001" }
        if abs(fps - 59.94) < 0.02 { return "60000/1001" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.001 {
            return "\(Int(rounded))/1"
        }
        return "\(Int((fps * 1000).rounded()))/1000"
    }

    private static func containerFormatInfo(for pathExtension: String) -> (name: String, longName: String) {
        switch pathExtension.lowercased() {
        case "mov", "mp4", "m4a", "m4v", "3gp":
            return ("mov,mp4,m4a,3gp,3g2,mj2", "QuickTime / MOV")
        case "wav":
            return ("wav", "WAV / WAVE (Waveform Audio)")
        case "aif", "aiff":
            return ("aiff", "Audio IFF")
        case "caf":
            return ("caf", "Apple CAF (Core Audio Format)")
        case "flac":
            return ("flac", "raw FLAC")
        case "mp3":
            return ("mp3", "MP2/3 (MPEG audio layer 2/3)")
        default:
            return (pathExtension.isEmpty ? "unknown" : pathExtension.lowercased(), "Apple AVFoundation Media")
        }
    }

    private static func seconds(_ time: CMTime) -> String? {
        let value = time.seconds
        return value.isFinite ? decimal(value, places: 6) : nil
    }

    private static func decimal(_ value: Double, places: Int) -> String {
        String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), places, value)
    }
}
