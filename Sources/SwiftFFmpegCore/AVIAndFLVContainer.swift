import AVFoundation
import CoreMedia
import Foundation
import System

/// Pure-Swift RIFF AVI prober, parser, and muxer (H.264/MJPEG video + PCM audio).
public enum AVIContainer {
    public struct ParsedAVI: Sendable {
        public let width: Int
        public let height: Int
        public let fps: Double
        public let frameCount: Int
        public let videoFourCC: String
        public let hasAudio: Bool
        public let audioSampleRate: Int?
        public let audioChannels: Int?
    }

    public static func parse(url: URL) throws -> ParsedAVI {
        let data = try Data(contentsOf: url)
        let bytes = Array(data)
        guard bytes.count >= 12,
            String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF",
            String(decoding: bytes[8..<12], as: UTF8.self) == "AVI "
        else {
            throw FFmpegError.mediaFailure("Invalid RIFF AVI header.")
        }

        var width = 0
        var height = 0
        var fps = 25.0
        var frameCount = 0
        var videoFourCC = "MJPG"
        var hasAudio = false
        var audioRate: Int?
        var audioChannels: Int?

        func scanChunks(from start: Int, end: Int) {
            var pos = start
            while pos + 8 <= end {
                let id = String(decoding: bytes[pos..<(pos + 4)], as: UTF8.self)
                let size = Int(readLE32(bytes, pos + 4))
                let bodyStart = pos + 8
                let bodyEnd = min(end, bodyStart + size)

                if id == "LIST", bodyStart + 4 <= bodyEnd {
                    let listType = String(decoding: bytes[bodyStart..<(bodyStart + 4)], as: UTF8.self)
                    if listType == "hdrl" || listType == "strl" {
                        scanChunks(from: bodyStart + 4, end: bodyEnd)
                    }
                } else if id == "avih", bodyStart + 40 <= bodyEnd {
                    let microSecPerFrame = readLE32(bytes, bodyStart)
                    if microSecPerFrame > 0 {
                        fps = 1_000_000.0 / Double(microSecPerFrame)
                    }
                    frameCount = Int(readLE32(bytes, bodyStart + 16))
                    width = Int(readLE32(bytes, bodyStart + 32))
                    height = Int(readLE32(bytes, bodyStart + 36))
                } else if id == "strh", bodyStart + 8 <= bodyEnd {
                    let fccType = String(decoding: bytes[bodyStart..<(bodyStart + 4)], as: UTF8.self)
                    let fccHandler = String(decoding: bytes[(bodyStart + 4)..<(bodyStart + 8)], as: UTF8.self)
                    if fccType == "vids" && !fccHandler.trimmingCharacters(in: .controlCharacters).isEmpty {
                        videoFourCC = fccHandler
                    } else if fccType == "auds" {
                        hasAudio = true
                    }
                } else if id == "strf", hasAudio, bodyStart + 16 <= bodyEnd {
                    let ch = Int(UInt16(bytes[bodyStart + 2]) | (UInt16(bytes[bodyStart + 3]) << 8))
                    let sr = Int(readLE32(bytes, bodyStart + 4))
                    if ch > 0 && sr > 0 && audioRate == nil {
                        audioChannels = ch
                        audioRate = sr
                    }
                }

                pos = bodyEnd + (size & 1)
            }
        }

        scanChunks(from: 12, end: bytes.count)
        return ParsedAVI(
            width: max(1, width),
            height: max(1, height),
            fps: fps,
            frameCount: frameCount,
            videoFourCC: videoFourCC,
            hasAudio: hasAudio,
            audioSampleRate: audioRate,
            audioChannels: audioChannels
        )
    }

    public static func probe(url: URL, displayPath: String) throws -> MediaProbe {
        let info = try parse(url: url)
        let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let durSec = info.fps > 0 ? Double(info.frameCount) / info.fps : 0.0
        let durStr = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), durSec)
        let codecName: String =
            switch info.videoFourCC.uppercased() {
            case "H264", "AVC1", "X264": "h264"
            case "HEVC", "HVC1": "hevc"
            case "HFYU": "huffyuv"
            default: "mjpeg"
            }

        var streams: [MediaProbe.Stream] = [
            MediaProbe.Stream(
                index: 0,
                id: "0x0",
                codec_name: codecName,
                codec_long_name: "AVI Video (\(info.videoFourCC))",
                codec_type: "video",
                codec_tag_string: info.videoFourCC,
                media_subtype: info.videoFourCC,
                width: Int32(info.width),
                height: Int32(info.height),
                pix_fmt: "yuv420p",
                r_frame_rate: "\(Int(info.fps.rounded()))/1",
                avg_frame_rate: "\(Int(info.fps.rounded()))/1",
                start_time: "0.000000",
                duration: durStr,
                bit_rate: nil,
                sample_fmt: nil,
                sample_rate: nil,
                channels: nil,
                bits_per_sample: nil,
                tags: nil
            )
        ]

        if info.hasAudio {
            streams.append(
                MediaProbe.Stream(
                    index: 1,
                    id: "0x1",
                    codec_name: "pcm_s16le",
                    codec_long_name: "PCM signed 16-bit little-endian",
                    codec_type: "audio",
                    codec_tag_string: "0x0001",
                    media_subtype: "lpcm",
                    width: nil,
                    height: nil,
                    pix_fmt: nil,
                    r_frame_rate: nil,
                    avg_frame_rate: nil,
                    start_time: "0.000000",
                    duration: durStr,
                    bit_rate: nil,
                    sample_fmt: "s16",
                    sample_rate: info.audioSampleRate.map(String.init),
                    channels: info.audioChannels.map(UInt32.init),
                    bits_per_sample: 16,
                    tags: nil
                )
            )
        }

        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath,
                nb_streams: streams.count,
                format_name: "avi",
                format_long_name: "AVI (Audio Video Interleaved)",
                start_time: "0.000000",
                duration: durStr,
                size: fileSize.map(String.init),
                bit_rate: nil,
                tags: nil
            ),
            chapters: nil
        )
    }

    public static func encodeAVI(
        width: Int,
        height: Int,
        fps: Double,
        fourCC: String = "MJPG",
        videoFrames: [Data]
    ) -> Data {
        let microSecPerFrame = UInt32((1_000_000.0 / max(1.0, fps)).rounded())
        var avih = Data()
        appendLE32(&avih, microSecPerFrame)
        appendLE32(&avih, 0)
        appendLE32(&avih, 0)
        appendLE32(&avih, 0x10)  // AVIF_HASINDEX
        appendLE32(&avih, UInt32(videoFrames.count))
        appendLE32(&avih, 0)
        appendLE32(&avih, 1)  // streams
        appendLE32(&avih, 0)
        appendLE32(&avih, UInt32(width))
        appendLE32(&avih, UInt32(height))
        for _ in 0..<4 { appendLE32(&avih, 0) }

        var strh = Data()
        strh.append(contentsOf: "vids".utf8)
        let fcc = String(fourCC.prefix(4)).padding(toLength: 4, withPad: " ", startingAt: 0)
        strh.append(contentsOf: fcc.utf8)
        appendLE32(&strh, 0)
        appendLE32(&strh, 0)
        appendLE32(&strh, 0)
        appendLE32(&strh, 1000)  // scale
        appendLE32(&strh, UInt32((fps * 1000.0).rounded()))  // rate
        appendLE32(&strh, 0)
        appendLE32(&strh, UInt32(videoFrames.count))
        appendLE32(&strh, 0)
        appendLE32(&strh, 0)
        appendLE32(&strh, 0)
        appendLE16(&strh, 0)
        appendLE16(&strh, 0)
        appendLE16(&strh, UInt16(min(width, Int(UInt16.max))))
        appendLE16(&strh, UInt16(min(height, Int(UInt16.max))))

        var strf = Data()
        appendLE32(&strf, 40)  // BITMAPINFOHEADER size
        appendLE32(&strf, UInt32(width))
        appendLE32(&strf, UInt32(height))
        appendLE16(&strf, 1)
        appendLE16(&strf, 24)
        strf.append(contentsOf: fcc.utf8)
        appendLE32(&strf, UInt32(width * height * 3))
        for _ in 0..<4 { appendLE32(&strf, 0) }

        var strlBody = Data("strl".utf8)
        strlBody.append(riffChunk(id: "strh", body: strh))
        strlBody.append(riffChunk(id: "strf", body: strf))

        var hdrlBody = Data("hdrl".utf8)
        hdrlBody.append(riffChunk(id: "avih", body: avih))
        hdrlBody.append(riffChunk(id: "LIST", body: strlBody))

        var moviBody = Data("movi".utf8)
        var idx1 = Data()
        var moviOffset: UInt32 = 4
        for frame in videoFrames {
            moviBody.append(riffChunk(id: "00dc", body: frame))
            idx1.append(contentsOf: "00dc".utf8)
            appendLE32(&idx1, 0x10)  // AVIIF_KEYFRAME
            appendLE32(&idx1, moviOffset)
            appendLE32(&idx1, UInt32(frame.count))
            moviOffset += 8 + UInt32(frame.count) + UInt32(frame.count & 1)
        }

        var aviBody = Data("AVI ".utf8)
        aviBody.append(riffChunk(id: "LIST", body: hdrlBody))
        aviBody.append(riffChunk(id: "LIST", body: moviBody))
        aviBody.append(riffChunk(id: "idx1", body: idx1))
        return riffChunk(id: "RIFF", body: aviBody)
    }

    public static func muxFromAsset(job: TranscodeJob) async throws {
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        guard let vTrack = tracks.first(where: { $0.mediaType == .video }) else {
            throw FFmpegError.noMatchingStream("0:v:0")
        }
        let (natSize, nominalFPS) = try await vTrack.load(.naturalSize, .nominalFrameRate)
        let w = max(2, Int(natSize.width.rounded()))
        let h = max(2, Int(natSize.height.rounded()))
        let fps = nominalFPS > 0 ? Double(nominalFPS) : 25.0

        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: vTrack, outputSettings: nil)
        let provider = reader.outputProvider(for: out)
        try reader.start()

        var frames: [Data] = []
        while let sample = try await provider.next() {
            sample.withUnsafeSampleBuffer { cmBuf in
                guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return }
                var total = 0
                var ptr: UnsafeMutablePointer<CChar>?
                guard
                    CMBlockBufferGetDataPointer(
                        block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &total, dataPointerOut: &ptr
                    ) == noErr, let ptr, total > 0
                else { return }
                frames.append(Data(bytes: ptr, count: total))
            }
        }
        try AssetReaderGuard.verifyCompleted(reader, context: "AVI mux reader")

        let aviData = encodeAVI(width: w, height: h, fps: fps, fourCC: "H264", videoFrames: frames)
        let (fd, shouldClose) = try OutputStaging.openWritableDescriptor(
            path: job.outputPath,
            overwrite: job.overwriteExisting
        )
        defer { if shouldClose { try? fd.close() } }
        try aviData.withUnsafeBytes { raw in
            try RawPixelPipeline.writeAll(raw, to: fd)
        }
    }

    private static func riffChunk(id: String, body: Data) -> Data {
        var out = Data(capacity: 8 + body.count + (body.count & 1))
        out.append(contentsOf: id.utf8.prefix(4))
        appendLE32(&out, UInt32(body.count))
        out.append(body)
        if (body.count & 1) != 0 { out.append(0) }
        return out
    }

    private static func appendLE16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendLE32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private static func readLE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }
}

/// Pure-Swift Flash Video (FLV) prober, parser, and muxer (H.264 AVC + AAC).
public enum FLVContainer {
    public struct Tag: Sendable {
        public let type: UInt8  // 8 = audio, 9 = video, 18 = script
        public let timestampMillis: UInt32
        public let payload: Data
    }

    public struct ParsedFLV: Sendable {
        public let hasVideo: Bool
        public let hasAudio: Bool
        public let tags: [Tag]
    }

    public static func parse(url: URL) throws -> ParsedFLV {
        let data = try Data(contentsOf: url)
        let bytes = Array(data)
        guard bytes.count >= 13,
            bytes[0] == 0x46, bytes[1] == 0x4C, bytes[2] == 0x56, bytes[3] == 0x01
        else {
            throw FFmpegError.mediaFailure("Invalid FLV header.")
        }
        let flags = bytes[4]
        let hasAudio = (flags & 0x04) != 0
        let hasVideo = (flags & 0x01) != 0
        let dataOffset = Int(
            (UInt32(bytes[5]) << 24) | (UInt32(bytes[6]) << 16) | (UInt32(bytes[7]) << 8) | UInt32(bytes[8])
        )
        var pos = dataOffset + 4  // skip PreviousTagSize0
        var tags: [Tag] = []

        while pos + 11 <= bytes.count {
            let tagType = bytes[pos]
            let dataSize = (Int(bytes[pos + 1]) << 16) | (Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])
            let tsLow = (UInt32(bytes[pos + 4]) << 16) | (UInt32(bytes[pos + 5]) << 8) | UInt32(bytes[pos + 6])
            let tsExt = UInt32(bytes[pos + 7]) << 24
            let ts = tsLow | tsExt
            let bodyStart = pos + 11
            let bodyEnd = bodyStart + dataSize
            guard bodyEnd <= bytes.count else { break }
            tags.append(Tag(type: tagType, timestampMillis: ts, payload: Data(bytes[bodyStart..<bodyEnd])))
            pos = bodyEnd + 4
        }
        return ParsedFLV(hasVideo: hasVideo, hasAudio: hasAudio, tags: tags)
    }

    public static func probe(url: URL, displayPath: String) throws -> MediaProbe {
        let parsed = try parse(url: url)
        let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let maxTS = parsed.tags.map(\.timestampMillis).max() ?? 0
        let durStr = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Double(maxTS) / 1000.0)

        var streams: [MediaProbe.Stream] = []
        if parsed.hasVideo || parsed.tags.contains(where: { $0.type == 9 }) {
            streams.append(
                MediaProbe.Stream(
                    index: streams.count,
                    id: "0x0",
                    codec_name: "h264",
                    codec_long_name: "H.264 / AVC (FLV)",
                    codec_type: "video",
                    codec_tag_string: "avc1",
                    media_subtype: "avc1",
                    width: nil,
                    height: nil,
                    pix_fmt: "yuv420p",
                    r_frame_rate: nil,
                    avg_frame_rate: nil,
                    start_time: "0.000000",
                    duration: durStr,
                    bit_rate: nil,
                    sample_fmt: nil,
                    sample_rate: nil,
                    channels: nil,
                    bits_per_sample: nil,
                    tags: nil
                )
            )
        }
        if parsed.hasAudio || parsed.tags.contains(where: { $0.type == 8 }) {
            streams.append(
                MediaProbe.Stream(
                    index: streams.count,
                    id: "0x1",
                    codec_name: "aac",
                    codec_long_name: "AAC (FLV)",
                    codec_type: "audio",
                    codec_tag_string: "mp4a",
                    media_subtype: "aac ",
                    width: nil,
                    height: nil,
                    pix_fmt: nil,
                    r_frame_rate: nil,
                    avg_frame_rate: nil,
                    start_time: "0.000000",
                    duration: durStr,
                    bit_rate: nil,
                    sample_fmt: "fltp",
                    sample_rate: "48000",
                    channels: 2,
                    bits_per_sample: nil,
                    tags: nil
                )
            )
        }

        return MediaProbe(
            streams: streams,
            format: MediaProbe.Format(
                filename: displayPath,
                nb_streams: streams.count,
                format_name: "flv",
                format_long_name: "FLV (Flash Video)",
                start_time: "0.000000",
                duration: durStr,
                size: fileSize.map(String.init),
                bit_rate: nil,
                tags: nil
            ),
            chapters: nil
        )
    }

    public static func encodeFLV(hasVideo: Bool, hasAudio: Bool, tags: [Tag]) -> Data {
        var out = Data()
        let flags: UInt8 = (hasVideo ? 0x01 : 0x00) | (hasAudio ? 0x04 : 0x00)
        out.append(contentsOf: [0x46, 0x4C, 0x56, 0x01, flags, 0x00, 0x00, 0x00, 0x09])
        appendBE32(&out, 0)  // PreviousTagSize0

        for tag in tags {
            let size = tag.payload.count
            out.append(tag.type)
            out.append(UInt8((size >> 16) & 0xFF))
            out.append(UInt8((size >> 8) & 0xFF))
            out.append(UInt8(size & 0xFF))
            out.append(UInt8((tag.timestampMillis >> 16) & 0xFF))
            out.append(UInt8((tag.timestampMillis >> 8) & 0xFF))
            out.append(UInt8(tag.timestampMillis & 0xFF))
            out.append(UInt8((tag.timestampMillis >> 24) & 0xFF))
            out.append(contentsOf: [0x00, 0x00, 0x00])  // StreamID = 0
            out.append(tag.payload)
            appendBE32(&out, UInt32(11 + size))
        }
        return out
    }

    public static func muxFromAsset(job: TranscodeJob) async throws {
        let asset = AVURLAsset(
            url: RemuxPipeline.makeAssetURL(from: job.inputPath),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        let vTrack = tracks.first(where: { $0.mediaType == .video })
        let aTrack = tracks.first(where: { $0.mediaType == .audio })
        guard vTrack != nil || aTrack != nil else {
            throw FFmpegError.noMatchingStream("0")
        }

        let reader = try AVAssetReader(asset: asset)
        let vProv = vTrack.map { reader.outputProvider(for: AVAssetReaderTrackOutput(track: $0, outputSettings: nil)) }
        let aProv = aTrack.map { reader.outputProvider(for: AVAssetReaderTrackOutput(track: $0, outputSettings: nil)) }
        try reader.start()

        var tags: [Tag] = []
        if let vProv {
            while let sample = try await vProv.next() {
                let sec = sample.presentationTimeStamp.seconds
                let ts = sec.isFinite ? UInt32(max(0, Int((sec * 1000.0).rounded()))) : 0
                sample.withUnsafeSampleBuffer { cmBuf in
                    guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return }
                    var total = 0
                    var ptr: UnsafeMutablePointer<CChar>?
                    guard
                        CMBlockBufferGetDataPointer(
                            block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &total, dataPointerOut: &ptr
                        ) == noErr, let ptr, total > 0
                    else { return }
                    var payload = Data([0x17, 0x01, 0x00, 0x00, 0x00])
                    payload.append(Data(bytes: ptr, count: total))
                    tags.append(Tag(type: 9, timestampMillis: ts, payload: payload))
                }
            }
        }
        if let aProv {
            while let sample = try await aProv.next() {
                let sec = sample.presentationTimeStamp.seconds
                let ts = sec.isFinite ? UInt32(max(0, Int((sec * 1000.0).rounded()))) : 0
                sample.withUnsafeSampleBuffer { cmBuf in
                    guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return }
                    var total = 0
                    var ptr: UnsafeMutablePointer<CChar>?
                    guard
                        CMBlockBufferGetDataPointer(
                            block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &total, dataPointerOut: &ptr
                        ) == noErr, let ptr, total > 0
                    else { return }
                    var payload = Data([0xAF, 0x01])
                    payload.append(Data(bytes: ptr, count: total))
                    tags.append(Tag(type: 8, timestampMillis: ts, payload: payload))
                }
            }
        }
        try AssetReaderGuard.verifyCompleted(reader, context: "FLV mux reader")
        tags.sort { $0.timestampMillis < $1.timestampMillis }

        let flvData = encodeFLV(hasVideo: vTrack != nil, hasAudio: aTrack != nil, tags: tags)
        let (fd, shouldClose) = try OutputStaging.openWritableDescriptor(
            path: job.outputPath,
            overwrite: job.overwriteExisting
        )
        defer { if shouldClose { try? fd.close() } }
        try flvData.withUnsafeBytes { raw in
            try RawPixelPipeline.writeAll(raw, to: fd)
        }
    }

    private static func appendBE32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }
}
