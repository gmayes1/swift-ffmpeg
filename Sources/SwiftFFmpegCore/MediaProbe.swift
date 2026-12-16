import AVFoundation
import CoreMedia
import Foundation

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

    public let streams: [Stream]?
    public let format: Format?

    public static func inspect(options: ProbeOptions) async throws -> MediaProbe {
        let full = try await inspect(path: options.path)
        let filteredStreams: [Stream]?
        if options.showStreams {
            let all = full.streams ?? []
            if let spec = options.selectStreams {
                filteredStreams = select(streams: all, specifier: spec)
            } else {
                filteredStreams = all
            }
        } else {
            filteredStreams = nil
        }

        return MediaProbe(
            streams: filteredStreams,
            format: options.showFormat ? full.format : nil
        )
    }

    public static func inspect(path: String) async throws -> MediaProbe {
        let url: URL
        var fileSize: Int?
        if path.hasPrefix("http://") || path.hasPrefix("https://"), let remote = URL(string: path) {
            url = remote
        } else {
            url = URL(filePath: path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                throw FFmpegError.inputNotFound(path)
            }
            fileSize = values.fileSize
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

        let formatInfo = containerFormatInfo(for: url.pathExtension)
        let formatTags = await extractTags(from: commonMetadata)

        return MediaProbe(
            streams: streams,
            format: Format(
                filename: path,
                nb_streams: streams.count,
                format_name: formatInfo.name,
                format_long_name: formatInfo.longName,
                start_time: "0.000000",
                duration: seconds(duration),
                size: fileSize.map(String.init),
                bit_rate: bitRateString,
                tags: formatTags.isEmpty ? nil : formatTags
            )
        )
    }

    public func render(format: ProbeOutputFormat) throws -> String {
        switch format {
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(self)
            return String(decoding: data, as: UTF8.self) + "\n"
        case .compact, .default:
            var lines: [String] = []
            if let streams {
                for stream in streams {
                    let sep = format == .compact ? "|" : "\n"
                    var fields = [
                        "index=\(stream.index)",
                        "id=\(stream.id)",
                        "codec_name=\(stream.codec_name ?? "unknown")",
                        "codec_type=\(stream.codec_type)",
                    ]
                    if let w = stream.width, let h = stream.height {
                        fields.append("width=\(w)")
                        fields.append("height=\(h)")
                    }
                    if let sr = stream.sample_rate { fields.append("sample_rate=\(sr)") }
                    if let ch = stream.channels { fields.append("channels=\(ch)") }
                    if let dur = stream.duration { fields.append("duration=\(dur)") }
                    if format == .compact {
                        lines.append("stream|" + fields.joined(separator: sep))
                    } else {
                        lines.append("[STREAM]")
                        lines.append(fields.joined(separator: sep))
                        lines.append("[/STREAM]")
                    }
                }
            }
            if let fmt = self.format {
                let fields = [
                    "filename=\(fmt.filename)",
                    "nb_streams=\(fmt.nb_streams)",
                    "format_name=\(fmt.format_name)",
                    "duration=\(fmt.duration ?? "N/A")",
                    "size=\(fmt.size ?? "N/A")",
                    "bit_rate=\(fmt.bit_rate ?? "N/A")",
                ]
                if format == .compact {
                    lines.append("format|" + fields.joined(separator: "|"))
                } else {
                    lines.append("[FORMAT]")
                    lines.append(fields.joined(separator: "\n"))
                    lines.append("[/FORMAT]")
                }
            }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    // MARK: - Helpers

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
