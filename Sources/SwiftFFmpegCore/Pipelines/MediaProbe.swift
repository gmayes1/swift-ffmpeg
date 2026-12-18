import AVFoundation
import CoreMedia
import Foundation
import ImageIO

public struct MediaProbe: Encodable, Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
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

        public init(
            filename: String,
            nb_streams: Int,
            format_name: String,
            format_long_name: String,
            start_time: String?,
            duration: String?,
            size: String?,
            bit_rate: String?,
            tags: [String: String]?
        ) {
            self.filename = filename
            self.nb_streams = nb_streams
            self.format_name = format_name
            self.format_long_name = format_long_name
            self.start_time = start_time
            self.duration = duration
            self.size = size
            self.bit_rate = bit_rate
            self.tags = tags
        }
    }

    // swift-format-ignore: AlwaysUseLowerCamelCase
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
        public let nb_read_frames: String?
        public let nb_read_packets: String?
        public let tags: [String: String]?

        public init(
            index: Int,
            id: String,
            codec_name: String?,
            codec_long_name: String?,
            codec_type: String,
            codec_tag_string: String?,
            media_subtype: String?,
            width: Int32?,
            height: Int32?,
            pix_fmt: String?,
            r_frame_rate: String?,
            avg_frame_rate: String?,
            start_time: String?,
            duration: String?,
            bit_rate: String?,
            sample_fmt: String?,
            sample_rate: String?,
            channels: UInt32?,
            bits_per_sample: UInt32?,
            nb_read_frames: String? = nil,
            nb_read_packets: String? = nil,
            tags: [String: String]? = nil
        ) {
            self.index = index
            self.id = id
            self.codec_name = codec_name
            self.codec_long_name = codec_long_name
            self.codec_type = codec_type
            self.codec_tag_string = codec_tag_string
            self.media_subtype = media_subtype
            self.width = width
            self.height = height
            self.pix_fmt = pix_fmt
            self.r_frame_rate = r_frame_rate
            self.avg_frame_rate = avg_frame_rate
            self.start_time = start_time
            self.duration = duration
            self.bit_rate = bit_rate
            self.sample_fmt = sample_fmt
            self.sample_rate = sample_rate
            self.channels = channels
            self.bits_per_sample = bits_per_sample
            self.nb_read_frames = nb_read_frames
            self.nb_read_packets = nb_read_packets
            self.tags = tags
        }
    }

    // swift-format-ignore: AlwaysUseLowerCamelCase
    public struct Chapter: Encodable, Sendable {
        public let id: Int
        public let start_time: String?
        public let end_time: String?
        public let tags: [String: String]?
    }

    // swift-format-ignore: AlwaysUseLowerCamelCase
    public struct Packet: Encodable, Sendable {
        public let codec_type: String
        public let stream_index: Int
        public let pts: Int64?
        public let pts_time: String?
        public let dts: Int64?
        public let dts_time: String?
        public let duration_time: String?
        public let size: String
        public let flags: String
    }

    // swift-format-ignore: AlwaysUseLowerCamelCase
    public struct Frame: Encodable, Sendable {
        public let media_type: String
        public let stream_index: Int
        public let key_frame: Int
        public let pkt_pts_time: String?
        public let pkt_duration_time: String?
        public let width: Int32?
        public let height: Int32?
        public let nb_samples: Int?
    }

    public let streams: [Stream]?
    public let format: Format?
    public let chapters: [Chapter]?
    public let packets: [Packet]?
    public let frames: [Frame]?

    public init(
        streams: [Stream]? = nil,
        format: Format? = nil,
        chapters: [Chapter]? = nil,
        packets: [Packet]? = nil,
        frames: [Frame]? = nil
    ) {
        self.streams = streams
        self.format = format
        self.chapters = chapters
        self.packets = packets
        self.frames = frames
    }

    public static func inspect(options: ProbeOptions) async throws -> MediaProbe {
        var resolvedPath = options.path
        var spooled: PipeInputSpooler.SpooledFile?
        defer { spooled?.cleanup() }

        if options.path == "-" || options.path == "pipe:0" {
            let s = try PipeInputSpooler.spoolStandardInput(formatHint: nil)
            spooled = s
            resolvedPath = s.url.path(percentEncoded: false)
        }

        let needsPacketOrFrameInspection =
            options.showPackets || options.showFrames || options.countPackets || options.countFrames
        let full = try await inspectResolved(
            path: resolvedPath,
            displayPath: options.path,
            collectPackets: options.showPackets || options.countPackets,
            collectFrames: options.showFrames || options.countFrames,
            readIntervals: options.readIntervals,
            selectStreams: options.selectStreams,
            needsDeepRead: needsPacketOrFrameInspection
        )

        var filteredStreams: [Stream]?
        if options.showStreams {
            let all = full.streams ?? []
            filteredStreams = options.selectStreams.map { select(streams: all, specifier: $0) } ?? all
        } else {
            filteredStreams = nil
        }

        let allowedIndices = Set(
            (options.selectStreams.map { select(streams: full.streams ?? [], specifier: $0) }
                ?? (full.streams ?? [])).map(\.index))
        let filteredPackets: [Packet]? =
            options.showPackets
            ? (full.packets ?? []).filter {
                options.selectStreams == nil || allowedIndices.contains($0.stream_index)
            }
            : nil
        let filteredFrames: [Frame]? =
            options.showFrames
            ? (full.frames ?? []).filter {
                options.selectStreams == nil || allowedIndices.contains($0.stream_index)
            }
            : nil

        return MediaProbe(
            streams: filteredStreams,
            format: options.showFormat ? full.format : nil,
            chapters: options.showChapters ? (full.chapters ?? []) : nil,
            packets: filteredPackets,
            frames: filteredFrames
        )
    }

    public static func inspect(path: String) async throws -> MediaProbe {
        try await inspectResolved(
            path: path,
            displayPath: path,
            collectPackets: false,
            collectFrames: false,
            readIntervals: nil,
            selectStreams: nil,
            needsDeepRead: false
        )
    }

    private static func inspectResolved(
        path rawPath: String,
        displayPath: String,
        collectPackets: Bool,
        collectFrames: Bool,
        readIntervals: String?,
        selectStreams: String?,
        needsDeepRead: Bool
    ) async throws -> MediaProbe {
        let resolvedProto = try await ProtocolIO.resolveInput(rawPath)
        defer { resolvedProto?.cleanup() }
        let path = resolvedProto?.path ?? rawPath

        let url: URL
        var fileSize: Int?
        var sniffedExt: String?

        if path.hasPrefix("http://") || path.hasPrefix("https://"), let remote = URL(string: path) {
            url = remote
        } else {
            url = RemuxPipeline.makeAssetURL(from: path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                throw FFmpegError.inputNotFound(displayPath)
            }
            fileSize = values.fileSize
            if url.pathExtension.isEmpty, let fh = try? FileHandle(forReadingFrom: url) {
                defer { try? fh.close() }
                if let header = try? fh.read(upToCount: 64) {
                    sniffedExt = PipeInputSpooler.sniffExtension(header: header)
                }
            }
        }

        let ext = (url.pathExtension.isEmpty ? (sniffedExt ?? "") : url.pathExtension).lowercased()

        if [
            "gif", "bmp", "ppm", "pgm", "pam", "png", "jpg", "jpeg", "webp", "tiff", "tif", "heic",
            "jp2", "j2k", "exr", "apng", "jxl", "psd", "dds", "astc", "ico", "pict", "pct",
        ].contains(ext),
            let imageProbe = inspectImage(
                url: url, displayPath: displayPath, fileSize: fileSize, ext: ext)
        {
            return imageProbe
        }
        if ["ras", "sun", "sunrast", "xwd", "xpm", "dpx", "pgmyuv"].contains(ext),
            let img = try? ImageFormatPipeline.decodeImageFramesBGRA(url: url).first
        {
            let codecName =
                switch ext {
                case "ras", "sun", "sunrast": "sunrast"
                default: ext
                }
            return MediaProbe(
                streams: [
                    Stream(
                        index: 0, id: "0x0", codec_name: codecName, codec_long_name: codecName.uppercased(),
                        codec_type: "video", codec_tag_string: "[0][0][0][0]", media_subtype: nil,
                        width: Int32(img.width), height: Int32(img.height), pix_fmt: "rgba",
                        r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
                        duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
                        channels: nil, bits_per_sample: nil)
                ],
                format: Format(
                    filename: displayPath, nb_streams: 1, format_name: "\(codecName)_pipe",
                    format_long_name: "piped \(codecName) sequence", start_time: "0.000000",
                    duration: nil, size: fileSize.map(String.init), bit_rate: nil, tags: nil)
            )
        }
        if SubtitlePipeline.subtitleExtensions.contains(ext),
            let subProbe = try? inspectSubtitleFile(
                url: url, displayPath: displayPath, fileSize: fileSize, ext: ext)
        {
            return subProbe
        }

        if ["mkv", "webm"].contains(ext) {
            var base = try MatroskaContainer.probe(url: url, displayPath: displayPath)
            if needsDeepRead {
                let parsed = try MatroskaContainer.parse(url: url, includePackets: true)
                let intervals = parseReadIntervals(readIntervals)
                var mkvPackets: [Packet] = []
                var pktCounts: [Int: Int] = [:]
                for p in parsed.packets {
                    let sIdx = max(0, Int(p.trackNumber) - 1)
                    let tSec = Double(p.ptsMillis) / 1000.0
                    if !matchesIntervals(timeSeconds: tSec, intervals: intervals) { continue }
                    pktCounts[sIdx, default: 0] += 1
                    if collectPackets {
                        let codecTypeStr =
                            (base.streams?.first(where: { $0.index == sIdx })?.codec_type) ?? "unknown"
                        mkvPackets.append(
                            Packet(
                                codec_type: codecTypeStr,
                                stream_index: sIdx,
                                pts: Int64(p.ptsMillis),
                                pts_time: decimal(tSec, places: 6),
                                dts: Int64(p.ptsMillis),
                                dts_time: decimal(tSec, places: 6),
                                duration_time: p.durationMillis.map { decimal(Double($0) / 1000.0, places: 6) },
                                size: "\(p.payload.count)",
                                flags: p.isKeyframe ? "K__" : "___"
                            ))
                    }
                }
                let updatedStreams = base.streams?.map { s in
                    Stream(
                        index: s.index, id: s.id, codec_name: s.codec_name, codec_long_name: s.codec_long_name,
                        codec_type: s.codec_type, codec_tag_string: s.codec_tag_string,
                        media_subtype: s.media_subtype,
                        width: s.width, height: s.height, pix_fmt: s.pix_fmt,
                        r_frame_rate: s.r_frame_rate, avg_frame_rate: s.avg_frame_rate,
                        start_time: s.start_time, duration: s.duration, bit_rate: s.bit_rate,
                        sample_fmt: s.sample_fmt, sample_rate: s.sample_rate, channels: s.channels,
                        bits_per_sample: s.bits_per_sample,
                        nb_read_frames: collectFrames ? "\(pktCounts[s.index] ?? 0)" : nil,
                        nb_read_packets: collectPackets ? "\(pktCounts[s.index] ?? 0)" : nil,
                        tags: s.tags
                    )
                }
                base = MediaProbe(
                    streams: updatedStreams,
                    format: base.format,
                    chapters: base.chapters,
                    packets: collectPackets ? mkvPackets : nil,
                    frames: nil
                )
            }
            return base
        }

        if ["ts", "m2ts"].contains(ext) {
            return try MpegTSContainer.probe(url: url, displayPath: displayPath)
        }
        if ["ogg", "opus"].contains(ext) {
            return try OggContainer.probe(url: url, displayPath: displayPath)
        }
        if ext == "avi" {
            return try AVIContainer.probe(url: url, displayPath: displayPath)
        }
        if ext == "flv" {
            return try FLVContainer.probe(url: url, displayPath: displayPath)
        }
        if ext == "mpd" {
            return try ExtendedContainers.probeDASH(url: url, displayPath: displayPath)
        }
        if ["mpg", "mpeg", "vob"].contains(ext) {
            return try ExtendedContainers.probeMPEGPS(url: url, displayPath: displayPath)
        }
        if ext == "mxf" {
            return try ExtendedContainers.probeMXF(url: url, displayPath: displayPath)
        }
        if ["asf", "wmv", "wma"].contains(ext) {
            return try ExtendedContainers.probeASF(url: url, displayPath: displayPath)
        }
        if ext == "ivf" {
            return try SoftwareCodecs.probeIVF(url: url, displayPath: displayPath)
        }
        if ext == "y4m" {
            return try AdditionalFormats.probeY4M(url: url)
        }
        if ext == "au" {
            return try AdditionalFormats.probeAU(url: url)
        }
        if ext == "w64" {
            return try AdditionalFormats.probeW64(url: url)
        }
        if ext == "nut" {
            return try AdditionalFormats.probeNUT(url: url)
        }
        if ext == "h264" || ext == "264" {
            return try AdditionalFormats.probeAnnexB(url: url, isHEVC: false)
        }
        if ext == "hevc" || ext == "h265" || ext == "265" {
            return try AdditionalFormats.probeAnnexB(url: url, isHEVC: true)
        }
        if ext == "aac" {
            return try AdditionalFormats.probeADTS(url: url)
        }
        if ext == "qoi" {
            return try V08Formats.probeQOI(url: url)
        }
        if ext == "tga" {
            return try V08Formats.probeTGA(url: url)
        }
        if ext == "voc" {
            return try V08Formats.probeVOC(url: url)
        }
        if ["sox", "ircam", "nist", "avr", "pvf", "ilbc", "amr", "amrnb", "amrwb", "ac3", "eac3", "mp1", "mp2"]
            .contains(ext),
            let raw = try? Data(contentsOf: url)
        {
            let probed: (sr: Int, ch: Int, codecName: String)?
            switch ext {
            case "sox":
                probed = (try? V17RawESAndAudioContainers.decodeSoX(raw)).map {
                    ($0.sampleRate, $0.channels, "pcm_s32le")
                }
            case "ircam":
                probed = (try? V17RawESAndAudioContainers.decodeIRCAM(raw)).map {
                    ($0.sampleRate, $0.channels, "pcm_s16le")
                }
            case "nist":
                probed = (try? V17RawESAndAudioContainers.decodeNIST(raw)).map {
                    ($0.sampleRate, $0.channels, "pcm_s16le")
                }
            case "avr":
                probed = (try? V17RawESAndAudioContainers.decodeAVR(raw)).map {
                    ($0.sampleRate, $0.channels, "pcm_s16be")
                }
            case "pvf":
                probed = (try? V17RawESAndAudioContainers.decodePVF(raw)).map {
                    ($0.sampleRate, $0.channels, "pcm_s16be")
                }
            case "ilbc":
                probed =
                    (raw.starts(with: Data("#!iLBC20\n".utf8)) || raw.starts(with: Data("#!iLBC30\n".utf8)))
                    ? (8000, 1, "ilbc") : nil
            case "amr", "amrnb":
                probed = raw.starts(with: Data("#!AMR\n".utf8)) ? (8000, 1, "amr_nb") : nil
            case "amrwb":
                probed = raw.starts(with: Data("#!AMR-WB\n".utf8)) ? (16000, 1, "amr_wb") : nil
            case "ac3", "eac3":
                let p = V17RawESAndAudioContainers.splitAC3OrEAC3Frames(raw)
                probed = p.frames.isEmpty ? nil : (p.sampleRate, p.channels, p.isEAC3 ? "eac3" : "ac3")
            default:
                probed = (try? V17AppleFrameworkCodecs.decodeMPEGAudioLayer1Or2(raw)).map {
                    ($0.sampleRate, $0.channels, $0.layer == 1 ? "mp1" : "mp2")
                }
            }
            if let probed {
                return MediaProbe(
                    streams: [
                        Stream(
                            index: 0, id: "0x0", codec_name: probed.codecName,
                            codec_long_name: probed.codecName.uppercased(),
                            codec_type: "audio", codec_tag_string: "[0][0][0][0]", media_subtype: nil,
                            width: nil, height: nil, pix_fmt: nil, r_frame_rate: nil, avg_frame_rate: nil,
                            start_time: "0.000000", duration: nil, bit_rate: nil, sample_fmt: "s16",
                            sample_rate: String(probed.sr), channels: UInt32(max(1, probed.ch)), bits_per_sample: 16)
                    ],
                    format: Format(
                        filename: displayPath, nb_streams: 1, format_name: ext,
                        format_long_name: ext.uppercased(), start_time: "0.000000",
                        duration: nil, size: fileSize.map(String.init), bit_rate: nil, tags: nil)
                )
            }
        }
        if ext == "ff" || ext == "farbfeld" {
            return try V09Formats.probeFarbfeld(url: url)
        }
        if ext == "pbm" {
            return try V09Formats.probePBM(url: url)
        }
        if ext == "sgi" {
            return try V09Formats.probeSGI(url: url)
        }
        if ext == "pcx" {
            return try V09Formats.probePCX(url: url)
        }
        if ext == "iff" {
            return try V09Formats.probeIFF(url: url)
        }
        if ext == "pfm" {
            return try V10Formats.probePFM(url: url)
        }
        if ext == "psd" {
            return try V10Formats.probePSD(url: url)
        }
        if ext == "dds" {
            return try V10Formats.probeDDS(url: url)
        }
        if ext == "exr" {
            return try V10Formats.probeEXR(url: url)
        }
        if ext == "dpx" {
            return try V10Formats.probeDPX(url: url)
        }
        if ext == "fits" || ext == "fit" {
            return try V10Formats.probeFITS(url: url)
        }
        if ext == "tta", let ttaProbe = try? TTACodec.probe(url: url, displayPath: displayPath) {
            return ttaProbe
        }
        if ext == "wv", let wvProbe = try? WavPackCodec.probe(url: url, displayPath: displayPath) {
            return wvProbe
        }
        if ext == "g722", let g722Probe = try? G722Codec.probe(url: url) {
            return g722Probe
        }
        if ["adx", "ast", "rso", "kvag", "alp", "apm", "argo_asf", "wsaud", "qoa", "dsf", "epaf", "brstm", "bfstm"]
            .contains(ext),
            let raw = try? Data(contentsOf: url)
        {
            let dec: V17RawESAndAudioContainers.DecodedAudio?
            switch ext {
            case "adx": dec = try? V18FormatsAndContainers.decodeADX(raw)
            case "ast": dec = try? V18FormatsAndContainers.decodeAST(raw)
            case "rso": dec = try? V18FormatsAndContainers.decodeRSO(raw)
            case "kvag": dec = try? V18FormatsAndContainers.decodeKVAG(raw)
            case "alp": dec = try? V18FormatsAndContainers.decodeALP(raw)
            case "apm": dec = try? V18FormatsAndContainers.decodeAPM(raw)
            case "argo_asf": dec = try? V18FormatsAndContainers.decodeArgoASF(raw)
            case "wsaud": dec = try? V18FormatsAndContainers.decodeWSAUD(raw)
            case "qoa": dec = try? V18Codecs.decodeQOA(raw)
            case "dsf": dec = try? V18FormatsAndContainers.decodeDSF(raw)
            case "epaf": dec = try? V18FormatsAndContainers.decodeEPAF(raw)
            default: dec = try? V18FormatsAndContainers.decodeBRSTMOrBFSTM(raw)
            }
            if let dec {
                return MediaProbe(
                    streams: [
                        Stream(
                            index: 0, id: "0x0", codec_name: ext, codec_long_name: ext.uppercased(),
                            codec_type: "audio", codec_tag_string: "[0][0][0][0]", media_subtype: nil,
                            width: nil, height: nil, pix_fmt: nil, r_frame_rate: nil, avg_frame_rate: nil,
                            start_time: "0.000000", duration: nil, bit_rate: nil, sample_fmt: "s16",
                            sample_rate: String(dec.sampleRate), channels: UInt32(max(1, dec.channels)),
                            bits_per_sample: 16)
                    ],
                    format: Format(
                        filename: displayPath, nb_streams: 1, format_name: ext,
                        format_long_name: ext.uppercased(), start_time: "0.000000",
                        duration: nil, size: fileSize.map(String.init), bit_rate: nil, tags: nil)
                )
            }
        }
        if ext == "vbn", let raw = try? Data(contentsOf: url), let v = try? V18Codecs.decodeVBN(raw) {
            return MediaProbe(
                streams: [
                    Stream(
                        index: 0, id: "0x0", codec_name: "vbn", codec_long_name: "Vizrt Binary Image",
                        codec_type: "video", codec_tag_string: "vbn", media_subtype: nil,
                        width: Int32(v.width), height: Int32(v.height), pix_fmt: "rgba",
                        r_frame_rate: "25/1", avg_frame_rate: "25/1", start_time: "0.000000",
                        duration: nil, bit_rate: nil, sample_fmt: nil, sample_rate: nil,
                        channels: nil, bits_per_sample: nil)
                ],
                format: Format(
                    filename: displayPath, nb_streams: 1, format_name: "vbn_pipe",
                    format_long_name: "piped vbn sequence", start_time: "0.000000",
                    duration: nil, size: fileSize.map(String.init), bit_rate: nil, tags: nil)
            )
        }
        if ext == "sup", let raw = try? Data(contentsOf: url),
            let bmps = try? V18BitmapSubtitles.decodePGSSup(raw), !bmps.isEmpty
        {
            return MediaProbe(
                streams: [
                    Stream(
                        index: 0, id: "0x0", codec_name: "hdmv_pgs_subtitle",
                        codec_long_name: "HDMV Presentation Graphic Stream subtitles",
                        codec_type: "subtitle", codec_tag_string: "[0][0][0][0]", media_subtype: nil,
                        width: nil, height: nil, pix_fmt: nil, r_frame_rate: nil, avg_frame_rate: nil,
                        start_time: "0.000000", duration: nil, bit_rate: nil, sample_fmt: nil,
                        sample_rate: nil, channels: nil, bits_per_sample: nil)
                ],
                format: Format(
                    filename: displayPath, nb_streams: 1, format_name: "sup",
                    format_long_name: "raw HDMV Presentation Graphic Stream subtitles", start_time: "0.000000",
                    duration: nil, size: fileSize.map(String.init), bit_rate: nil, tags: nil)
            )
        }
        if ["hdr", "phm", "xbm", "wbmp", "alias_pix", "pix", "tga", "targa", "rgb"].contains(ext),
            let imgProbe = try? ImageDecoders.probe(url: url, ext: ext, displayPath: displayPath)
        {
            return imgProbe
        }
        if let sigProbe = try UniversalContainersAndSubtitles.probeBySignature(url: url, ext: ext) {
            return sigProbe
        }

        var tempSymlinkDir: URL?
        defer {
            if let dir = tempSymlinkDir {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        var assetURL = url
        if url.isFileURL && url.pathExtension.isEmpty && !ext.isEmpty {
            let dir = FileManager.default.temporaryDirectory
                .appending(
                    component: "swift-ffmpeg-probe-" + UUID().uuidString, directoryHint: .isDirectory)
            if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false))
                != nil
            {
                let link = dir.appending(component: "input.\(ext)")
                if (try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)) != nil {
                    tempSymlinkDir = dir
                    assetURL = link
                }
            }
        }

        let asset = AVURLAsset(
            url: assetURL,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let (tracks, duration, commonMetadata) = try await asset.load(
            .tracks,
            .duration,
            .commonMetadata
        )

        var packetCounts: [Int: Int] = [:]
        var frameCounts: [Int: Int] = [:]
        var collectedPackets: [Packet] = []
        var collectedFrames: [Frame] = []

        if collectPackets || collectFrames {
            let intervals = parseReadIntervals(readIntervals)
            if collectPackets {
                let (pkts, counts) = try await inspectAVPackets(
                    asset: asset, tracks: tracks, intervals: intervals)
                collectedPackets = pkts
                packetCounts = counts
            }
            if collectFrames {
                let (frms, counts) = try await inspectAVFrames(
                    asset: asset, tracks: tracks, intervals: intervals)
                collectedFrames = frms
                frameCounts = counts
            }
        }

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

            let dimensions =
                mediaType == .video
                ? description.map(CMVideoFormatDescriptionGetDimensions)
                : nil
            let audioASBD =
                mediaType == .audio
                ? description.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                : nil

            let codecDetails = describeCodec(
                mediaType: mediaType,
                fourCC: fourCCString,
                asbd: audioASBD
            )

            let fpsString =
                (mediaType == .video && nominalFPS > 0)
                ? formatFrameRate(Double(nominalFPS))
                : nil

            let streamBitRate = dataRate > 0 ? String(Int(dataRate.rounded())) : nil
            let trackTags = await extractTags(from: trackMetadata)

            streams.append(
                Stream(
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
                    nb_read_frames: collectFrames ? "\(frameCounts[index] ?? 0)" : nil,
                    nb_read_packets: collectPackets ? "\(packetCounts[index] ?? 0)" : nil,
                    tags: trackTags.isEmpty ? nil : trackTags
                ))
        }

        let durationSeconds = duration.seconds
        let bitRateString: String? =
            if let size = fileSize, durationSeconds.isFinite, durationSeconds > 0 {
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
            chapters: chapters.isEmpty ? nil : chapters,
            packets: collectPackets ? collectedPackets : nil,
            frames: collectFrames ? collectedFrames : nil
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
            var root = try JSONSerialization.jsonObject(with: rawData) as? [String: Any]
        else {
            return String(decoding: rawData, as: UTF8.self) + "\n"
        }

        func filterDict(_ dict: [String: Any], section: String) -> [String: Any] {
            if let keys = showEntries[section], !keys.isEmpty {
                return dict.filter { keys.contains($0.key) }
            }
            return dict
        }

        if let fmt = root["format"] as? [String: Any] {
            root["format"] = filterDict(fmt, section: "format")
        }
        if let arr = root["streams"] as? [[String: Any]] {
            root["streams"] = arr.map { filterDict($0, section: "stream") }
        }
        if let chaps = root["chapters"] as? [[String: Any]] {
            root["chapters"] = chaps.map { filterDict($0, section: "chapter") }
        }
        if let pkts = root["packets"] as? [[String: Any]] {
            root["packets"] = pkts.map { filterDict($0, section: "packet") }
        }
        if let frms = root["frames"] as? [[String: Any]] {
            root["frames"] = frms.map { filterDict($0, section: "frame") }
        }

        let filteredData = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: filteredData, as: UTF8.self) + "\n"
    }

    private func renderText(options: ProbeOptions) -> String {
        var lines: [String] = []
        let format = options.outputFormat
        let streamAllow = options.showEntries["stream"]
        let formatAllow = options.showEntries["format"]
        let chapterAllow = options.showEntries["chapter"]
        let packetAllow = options.showEntries["packet"]
        let frameAllow = options.showEntries["frame"]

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

        if let packets {
            for pkt in packets {
                var pairs: [(String, String)] = [
                    ("codec_type", pkt.codec_type),
                    ("stream_index", "\(pkt.stream_index)"),
                ]
                if let pts = pkt.pts { pairs.append(("pts", "\(pts)")) }
                if let ptsTime = pkt.pts_time { pairs.append(("pts_time", ptsTime)) }
                if let dts = pkt.dts { pairs.append(("dts", "\(dts)")) }
                if let dtsTime = pkt.dts_time { pairs.append(("dts_time", dtsTime)) }
                if let dur = pkt.duration_time { pairs.append(("duration_time", dur)) }
                pairs.append(("size", pkt.size))
                pairs.append(("flags", pkt.flags))
                appendFields(pairs, section: "packet", allow: packetAllow)
            }
        }

        if let frames {
            for frm in frames {
                var pairs: [(String, String)] = [
                    ("media_type", frm.media_type),
                    ("stream_index", "\(frm.stream_index)"),
                    ("key_frame", "\(frm.key_frame)"),
                ]
                if let ptsTime = frm.pkt_pts_time { pairs.append(("pkt_pts_time", ptsTime)) }
                if let dur = frm.pkt_duration_time { pairs.append(("pkt_duration_time", dur)) }
                if let w = frm.width { pairs.append(("width", "\(w)")) }
                if let h = frm.height { pairs.append(("height", "\(h)")) }
                if let n = frm.nb_samples { pairs.append(("nb_samples", "\(n)")) }
                appendFields(pairs, section: "frame", allow: frameAllow)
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
                if let cl = stream.codec_long_name { pairs.append(("codec_long_name", cl)) }
                if let ct = stream.codec_tag_string { pairs.append(("codec_tag_string", ct)) }
                if let w = stream.width { pairs.append(("width", "\(w)")) }
                if let h = stream.height { pairs.append(("height", "\(h)")) }
                if let pf = stream.pix_fmt { pairs.append(("pix_fmt", pf)) }
                if let fps = stream.r_frame_rate { pairs.append(("r_frame_rate", fps)) }
                if let afps = stream.avg_frame_rate { pairs.append(("avg_frame_rate", afps)) }
                if let sf = stream.sample_fmt { pairs.append(("sample_fmt", sf)) }
                if let sr = stream.sample_rate { pairs.append(("sample_rate", sr)) }
                if let ch = stream.channels { pairs.append(("channels", "\(ch)")) }
                if let bps = stream.bits_per_sample { pairs.append(("bits_per_sample", "\(bps)")) }
                if let st = stream.start_time { pairs.append(("start_time", st)) }
                if let dur = stream.duration { pairs.append(("duration", dur)) }
                if let br = stream.bit_rate { pairs.append(("bit_rate", br)) }
                if let rf = stream.nb_read_frames { pairs.append(("nb_read_frames", rf)) }
                if let rp = stream.nb_read_packets { pairs.append(("nb_read_packets", rp)) }
                if let tags = stream.tags {
                    for k in tags.keys.sorted() {
                        if let v = tags[k] { pairs.append(("TAG:\(k)", v)) }
                    }
                }
                appendFields(pairs, section: "stream", allow: streamAllow)
            }
        }

        if let chapters {
            for ch in chapters {
                var pairs: [(String, String)] = [("id", "\(ch.id)")]
                if let st = ch.start_time { pairs.append(("start_time", st)) }
                if let et = ch.end_time { pairs.append(("end_time", et)) }
                if let tags = ch.tags {
                    for k in tags.keys.sorted() {
                        if let v = tags[k] { pairs.append(("TAG:\(k)", v)) }
                    }
                }
                appendFields(pairs, section: "chapter", allow: chapterAllow)
            }
        }

        if let fmt = self.format {
            var pairs: [(String, String)] = [
                ("filename", fmt.filename),
                ("nb_streams", "\(fmt.nb_streams)"),
                ("format_name", fmt.format_name),
                ("format_long_name", fmt.format_long_name),
                ("start_time", fmt.start_time ?? "0.000000"),
                ("duration", fmt.duration ?? "N/A"),
                ("size", fmt.size ?? "N/A"),
                ("bit_rate", fmt.bit_rate ?? "N/A"),
            ]
            if let tags = fmt.tags {
                for k in tags.keys.sorted() {
                    if let v = tags[k] { pairs.append(("TAG:\(k)", v)) }
                }
            }
            appendFields(pairs, section: "format", allow: formatAllow)
        }

        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Packet & Frame Inspection

    private struct ReadInterval {
        let start: Double?
        let end: Double?
    }

    private static func parseReadIntervals(_ raw: String?) -> [ReadInterval] {
        guard let raw, !raw.isEmpty else { return [] }
        return raw.split(separator: ",").map { item in
            let parts = item.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).map(
                String.init)
            let start = parts.first.flatMap { $0.isEmpty ? nil : CLIParser.parseTimestamp($0) }
            var end: Double?
            if parts.count == 2 {
                let rhs = parts[1]
                if rhs.hasPrefix("+"), let dur = CLIParser.parseTimestamp(String(rhs.dropFirst())) {
                    end = (start ?? 0.0) + dur
                } else if !rhs.isEmpty, let explicitEnd = CLIParser.parseTimestamp(rhs) {
                    end = explicitEnd
                }
            }
            return ReadInterval(start: start, end: end)
        }
    }

    private static func matchesIntervals(timeSeconds: Double, intervals: [ReadInterval]) -> Bool {
        if intervals.isEmpty { return true }
        return intervals.contains { iv in
            let afterStart = iv.start.map { timeSeconds >= $0 } ?? true
            let beforeEnd = iv.end.map { timeSeconds <= $0 } ?? true
            return afterStart && beforeEnd
        }
    }

    private static func inspectAVPackets(
        asset: AVURLAsset,
        tracks: [AVAssetTrack],
        intervals: [ReadInterval]
    ) async throws -> ([Packet], [Int: Int]) {
        let reader = try AVAssetReader(asset: asset)
        var outputs:
            [(
                Int, String,
                AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            )] = []
        for (idx, track) in tracks.enumerated() {
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            outputs.append((idx, codecType(track.mediaType), reader.outputProvider(for: out)))
        }
        try reader.start()

        var packets: [Packet] = []
        var counts: [Int: Int] = [:]
        for (idx, cType, provider) in outputs {
            while let sample = try await provider.next() {
                let pts = sample.presentationTimeStamp
                let ptsSec = pts.seconds.isFinite ? pts.seconds : 0.0
                if !matchesIntervals(timeSeconds: ptsSec, intervals: intervals) { continue }
                counts[idx, default: 0] += 1

                var sizeBytes = 0
                var dts = pts
                var isSync = true
                sample.withUnsafeSampleBuffer { cmBuf in
                    sizeBytes = CMSampleBufferGetTotalSampleSize(cmBuf)
                    dts = CMSampleBufferGetDecodeTimeStamp(cmBuf)
                    if let arr = CMSampleBufferGetSampleAttachmentsArray(cmBuf, createIfNecessary: false)
                        as? [[CFString: Any]],
                        let first = arr.first,
                        let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool
                    {
                        isSync = !notSync
                    }
                }
                let dur = sample.duration
                packets.append(
                    Packet(
                        codec_type: cType,
                        stream_index: idx,
                        pts: pts.isValid ? pts.value : nil,
                        pts_time: seconds(pts),
                        dts: dts.isValid ? dts.value : nil,
                        dts_time: dts.isValid ? seconds(dts) : seconds(pts),
                        duration_time: dur.isValid ? seconds(dur) : nil,
                        size: "\(sizeBytes)",
                        flags: isSync ? "K__" : "___"
                    ))
            }
        }
        try AssetReaderGuard.verifyCompleted(reader, context: "packet inspection")
        return (packets, counts)
    }

    private static func inspectAVFrames(
        asset: AVURLAsset,
        tracks: [AVAssetTrack],
        intervals: [ReadInterval]
    ) async throws -> ([Frame], [Int: Int]) {
        let reader = try AVAssetReader(asset: asset)
        var outputs:
            [(
                Int, AVMediaType,
                AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            )] = []
        for (idx, track) in tracks.enumerated() {
            let settings: [String: any Sendable]? =
                switch track.mediaType {
                case .video: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                case .audio: [AVFormatIDKey: kAudioFormatLinearPCM]
                default: nil
                }
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            outputs.append((idx, track.mediaType, reader.outputProvider(for: out)))
        }
        try reader.start()

        var frames: [Frame] = []
        var counts: [Int: Int] = [:]
        for (idx, mType, provider) in outputs {
            while let sample = try await provider.next() {
                let pts = sample.presentationTimeStamp
                let ptsSec = pts.seconds.isFinite ? pts.seconds : 0.0
                if !matchesIntervals(timeSeconds: ptsSec, intervals: intervals) { continue }
                counts[idx, default: 0] += 1

                var width: Int32?
                var height: Int32?
                var nbSamples: Int?
                sample.withUnsafeSampleBuffer { cmBuf in
                    if let pb = CMSampleBufferGetImageBuffer(cmBuf) {
                        width = Int32(CVPixelBufferGetWidth(pb))
                        height = Int32(CVPixelBufferGetHeight(pb))
                    } else if mType == .audio {
                        nbSamples = CMSampleBufferGetNumSamples(cmBuf)
                    }
                }
                frames.append(
                    Frame(
                        media_type: codecType(mType),
                        stream_index: idx,
                        key_frame: mType == .video ? 1 : 1,
                        pkt_pts_time: seconds(pts),
                        pkt_duration_time: sample.duration.isValid ? seconds(sample.duration) : nil,
                        width: width,
                        height: height,
                        nb_samples: nbSamples
                    ))
            }
        }
        try AssetReaderGuard.verifyCompleted(reader, context: "frame inspection")
        return (frames, counts)
    }

    // MARK: - Non-AVFoundation Probing

    private static func inspectImage(url: URL, displayPath: String, fileSize: Int?, ext: String)
        -> MediaProbe?
    {
        if ["ppm", "pgm", "pam"].contains(ext),
            let netpbm = try? NetpbmImage.inspectHeader(url: url)
        {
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
            let h = props[kCGImagePropertyPixelHeight] as? Int
        else {
            return nil
        }

        var totalDuration = 0.0
        if ext == "gif" && frameCount > 1 {
            for i in 0..<frameCount {
                let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                let gifDict = p?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let delay =
                    (gifDict?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                    ?? (gifDict?[kCGImagePropertyGIFDelayTime] as? Double)
                    ?? 0.1
                totalDuration += max(0.02, delay)
            }
        }
        let durStr = totalDuration > 0 ? decimal(totalDuration, places: 6) : "0.040000"
        let fps =
            (totalDuration > 0 && frameCount > 1)
            ? formatFrameRate(Double(frameCount) / totalDuration) : "25/1"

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

    private static func inspectSubtitleFile(
        url: URL, displayPath: String, fileSize: Int?, ext: String
    ) throws -> MediaProbe {
        let cues = try SubtitleDocument.parse(url: url)
        let lastEnd = cues.map(\.endSeconds).max() ?? 0.0
        let durStr = decimal(lastEnd, places: 6)
        let codecName: String =
            switch ext {
            case "vtt": "webvtt"
            case "ssa": "ass"
            case "jss": "jacosub"
            case "aqt": "aqtitle"
            case "rt": "realtext"
            case "smi": "sami"
            case "txt": "text"
            default: ext
            }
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
            let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: firstLocale)
        else {
            return []
        }
        var result: [Chapter] = []
        for (idx, group) in groups.enumerated() {
            let start = group.timeRange.start
            let end = group.timeRange.start + group.timeRange.duration
            let tags = await extractTags(from: group.items)
            result.append(
                Chapter(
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
        let targetType: String? =
            switch typeChar {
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
        case "ap4h", "apch", "apcn", "apcs", "apco", "ap4x":
            return ("prores", "Apple ProRes (iCodec Pro)")
        case "av01": return ("av1", "Alliance for Open Media AV1")
        case "mp4v": return ("mpeg4", "MPEG-4 part 2")
        case "jpeg", "mjpa", "mjpb", "dmb1": return ("mjpeg", "Motion JPEG")
        case "png": return ("png", "PNG (Portable Network Graphics) image")
        case "aac", "mp4a": return ("aac", "AAC (Advanced Audio Coding)")
        case "alac": return ("alac", "ALAC (Apple Lossless Audio Codec)")
        case "flac": return ("flac", "FLAC (Free Lossless Audio Codec)")
        case "tta", "tta ": return ("tta", "TTA (True Audio)")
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

    private static func pcmCodecName(asbd: AudioStreamBasicDescription, tag: String?) -> (
        String, String
    ) {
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
        let isSigned = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        switch asbd.mBitsPerChannel {
        case 8: return isSigned ? "s8" : "u8"
        case 24: return "s24"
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

    private static func containerFormatInfo(for pathExtension: String) -> (
        name: String, longName: String
    ) {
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
            return (
                pathExtension.isEmpty ? "unknown" : pathExtension.lowercased(), "Apple AVFoundation Media"
            )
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
