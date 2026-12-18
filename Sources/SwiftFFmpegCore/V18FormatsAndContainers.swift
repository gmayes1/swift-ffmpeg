import AVFoundation
import Accelerate
import CryptoKit
import Foundation

public enum V18FormatsAndContainers {


    static func u16LE(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }
    static func u16BE(_ b: [UInt8], _ o: Int) -> UInt16 {
        (UInt16(b[o]) << 8) | UInt16(b[o + 1])
    }
    static func u32LE(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }
    static func u32BE(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }
    static func u64LE(_ b: [UInt8], _ o: Int) -> UInt64 {
        UInt64(u32LE(b, o)) | (UInt64(u32LE(b, o + 4)) << 32)
    }
    static func u64BE(_ b: [UInt8], _ o: Int) -> UInt64 {
        (UInt64(u32BE(b, o)) << 32) | UInt64(u32BE(b, o + 4))
    }
    static func appendLE<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }
    static func appendBE<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
    }


    public static func formatFrameChecksums(
        frames: [(pts: Int64, duration: Int64, data: Data)],
        timebaseNum: Int = 1,
        timebaseDen: Int = 25,
        mediaType: String = "video",
        codecID: String = "rawvideo",
        hashMode: String
    ) -> String {
        let isMD5 = (hashMode == "framemd5")
        let isCRC = (hashMode == "uncodedframecrc")
        let hashLabel = isMD5 ? "MD5" : (isCRC ? "adler32" : "SHA256")
        var lines: [String] = [
            "#format: frame checksums",
            "#version: 2",
            "#hash: \(hashLabel)",
            "#software: SwiftFFmpeg-\(Capabilities.version)",
            "#tb 0: \(timebaseNum)/\(timebaseDen)",
            "#media_type 0: \(mediaType)",
            "#codec_id 0: \(codecID)",
            "#stream#, dts,        pts, duration,     size, hash",
        ]
        for f in frames {
            let digestStr: String
            if isMD5 {
                digestStr = Insecure.MD5.hash(data: f.data).map { String(format: "%02x", $0) }.joined()
            } else if isCRC {
                let adler = adler32(f.data)
                digestStr = String(format: "0x%08x", adler)
            } else {
                digestStr = SHA256.hash(data: f.data).map { String(format: "%02x", $0) }.joined()
            }
            lines.append(
                String(
                    format: "0, %10lld, %10lld, %8lld, %8d, %@",
                    f.pts, f.pts, f.duration, f.data.count, digestStr))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func formatStreamHash(
        streamData: Data,
        timebaseNum: Int = 1,
        timebaseDen: Int = 44_100,
        mediaType: String = "audio",
        codecID: String = "pcm_s16le"
    ) -> String {
        let digest = SHA256.hash(data: streamData).map { String(format: "%02x", $0) }.joined()
        return [
            "#format: stream checksums",
            "#version: 2",
            "#hash: SHA256",
            "#software: SwiftFFmpeg-\(Capabilities.version)",
            "#tb 0: \(timebaseNum)/\(timebaseDen)",
            "#media_type 0: \(mediaType)",
            "#codec_id 0: \(codecID)",
            "#stream#, size, hash",
            String(format: "0, %11d, %@", streamData.count, digest),
        ].joined(separator: "\n") + "\n"
    }

    public static func formatMKVTimestampV2(ptsMilliseconds: [Int64]) -> String {
        var lines = ["# timecode format v2"]
        for ms in ptsMilliseconds {
            lines.append(String(ms))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func encodeITerm2InlineImage(pngData: Data) -> Data {
        let b64 = pngData.base64EncodedString()
        var seq = "\u{1B}[?2026h\u{1B}7\u{1B}[H"
        seq += "\u{1B}]1337;MultipartFile=inline=1;size=\(pngData.count)\u{07}"
        let chunkSize = 65_536
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let end = b64.index(idx, offsetBy: chunkSize, limitedBy: b64.endIndex) ?? b64.endIndex
            seq += "\u{1B}]1337;FilePart=\(b64[idx..<end])\u{07}"
            idx = end
        }
        seq += "\u{1B}]1337;FileEnd\u{07}\u{1B}8\u{1B}[?2026l\u{1B}[999H\n"
        return Data(seq.utf8)
    }

    public static func adler32(_ data: Data) -> UInt32 {
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for b in data {
            s1 = (s1 + UInt32(b)) % 65_521
            s2 = (s2 + s1) % 65_521
        }
        return (s2 << 16) | s1
    }


    public struct HLSPlaylist: Sendable {
        public let initSegmentURI: String?
        public let segmentURIs: [(uri: String, duration: Double)]
        public let targetDuration: Double
        public let isVOD: Bool
    }

    public static func parseHLSPlaylist(_ text: String) throws -> HLSPlaylist {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: true
        ).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard lines.first?.hasPrefix("#EXTM3U") == true else {
            throw FFmpegError.mediaFailure("Invalid HLS playlist: missing #EXTM3U header")
        }
        var initURI: String?
        var segments: [(String, Double)] = []
        var pendingDur: Double = 0.0
        var targetDur: Double = 2.0
        var isVOD = false
        for line in lines {
            if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                targetDur = Double(line.dropFirst(22)) ?? targetDur
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                isVOD = true
            } else if line.hasPrefix("#EXT-X-MAP:") {
                if let range = line.range(of: "URI=\"") {
                    let rest = line[range.upperBound...]
                    if let endQ = rest.firstIndex(of: "\"") {
                        initURI = String(rest[..<endQ])
                    }
                }
            } else if line.hasPrefix("#EXTINF:") {
                let val = line.dropFirst(8).split(separator: ",").first.map(String.init) ?? "0"
                pendingDur = Double(val) ?? 0.0
            } else if !line.hasPrefix("#") {
                segments.append((line, pendingDur))
                pendingDur = 0.0
            }
        }
        return HLSPlaylist(
            initSegmentURI: initURI,
            segmentURIs: segments,
            targetDuration: targetDur,
            isVOD: isVOD
        )
    }

    public static func assembleLocalHLSSegments(playlistURL: URL) throws -> (data: Data, isFMP4: Bool) {
        let text = try String(contentsOf: playlistURL, encoding: .utf8)
        let pl = try parseHLSPlaylist(text)
        let baseDir = playlistURL.deletingLastPathComponent()
        var out = Data()
        var isFMP4 = false
        if let initURI = pl.initSegmentURI {
            isFMP4 = true
            let u = URL(filePath: initURI, relativeTo: baseDir)
            out.append(try Data(contentsOf: u))
        }
        for (uri, _) in pl.segmentURIs {
            let u = URL(filePath: uri, relativeTo: baseDir)
            if u.pathExtension.lowercased() == "m4s" || u.pathExtension.lowercased() == "mp4" {
                isFMP4 = true
            }
            out.append(try Data(contentsOf: u))
        }
        guard !out.isEmpty else {
            throw FFmpegError.mediaFailure("HLS playlist contains no readable segments")
        }
        return (out, isFMP4)
    }


    public static func buildWebMDASHManifest(
        fileName: String,
        codec: String = "vp9",
        mimeType: String = "video/webm",
        width: Int = 1920,
        height: Int = 1080,
        bandwidth: Int = 1_500_000,
        durationSeconds: Double = 10.0,
        initRange: String = "0-255",
        indexRange: String = "256-511"
    ) -> String {
        let dur = String(format: "PT%.3fS", locale: Locale(identifier: "en_US_POSIX"), max(0.1, durationSeconds))
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="\(dur)" minBufferTime="PT1S" profiles="urn:webm:dash:profile:webm-on-demand:2012">
              <Period id="0" start="PT0S">
                <AdaptationSet id="0" mimeType="\(mimeType)" codecs="\(codec)" subsegmentAlignment="true">
                  <Representation id="0" bandwidth="\(bandwidth)" width="\(width)" height="\(height)">
                    <BaseURL>\(fileName)</BaseURL>
                    <SegmentBase indexRange="\(indexRange)">
                      <Initialization range="\(initRange)"/>
                    </SegmentBase>
                  </Representation>
                </AdaptationSet>
              </Period>
            </MPD>
            """
    }

    public static func buildSmoothStreamingManifest(
        durationTicks: Int64,
        videoBitrate: Int = 1_500_000,
        width: Int = 1280,
        height: Int = 720,
        chunkDurations: [Int64]
    ) -> String {
        var chunks = ""
        for d in chunkDurations {
            chunks += "    <c d=\"\(d)\" />\n"
        }
        return """
            <?xml version="1.0" encoding="utf-8"?>
            <SmoothStreamingMedia MajorVersion="2" MinorVersion="0" Duration="\(durationTicks)">
              <StreamIndex Type="video" Chunks="\(chunkDurations.count)" QualityLevels="1" Url="QualityLevels({bitrate})/Fragments(video={start time})">
                <QualityLevel Index="0" Bitrate="\(videoBitrate)" FourCC="H264" MaxWidth="\(width)" MaxHeight="\(height)" />
            \(chunks)  </StreamIndex>
            </SmoothStreamingMedia>
            """
    }

    public static func buildHDSManifest(
        streamID: String = "stream0",
        durationSeconds: Double,
        bitrateKbps: Int = 1500
    ) -> String {
        let durStr = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0.1, durationSeconds))
        return """
            <?xml version="1.0" encoding="utf-8"?>
            <manifest xmlns="http://ns.adobe.com/f4m/1.0">
              <id>\(streamID)</id>
              <streamType>recorded</streamType>
              <duration>\(durStr)</duration>
              <media url="\(streamID)" bitrate="\(bitrateKbps)" />
            </manifest>
            """
    }


    public static func encodeDAUD(samples24: [Int32]) -> Data {
        let pcmBytes = V13CodecsAndFormats.encodeS24DAUD(samples24)
        var out = Data()
        let chunkMax = 36_000
        var off = 0
        while off < pcmBytes.count {
            let len = min(chunkMax, pcmBytes.count - off)
            appendBE(&out, UInt16(len))
            appendBE(&out, UInt16(0x8010))
            out.append(pcmBytes[off..<(off + len)])
            off += len
        }
        return out
    }

    public static func decodeDAUD(_ data: Data) throws -> [Int32] {
        let b = [UInt8](data)
        var payload = Data()
        var off = 0
        while off + 4 <= b.count {
            let sz = Int(u16BE(b, off))
            let tag = u16BE(b, off + 2)
            guard tag == 0x8010 || tag == 0x8011, off + 4 + sz <= b.count else {
                throw FFmpegError.mediaFailure("Invalid DAUD chunk header at offset \(off)")
            }
            payload.append(contentsOf: b[(off + 4)..<(off + 4 + sz)])
            off += 4 + sz
        }
        return V13CodecsAndFormats.decodeS24DAUD(payload)
    }

    public static func encodeAST(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let ch = max(1, channels)
        let frames = samples.count / ch
        let blockFrames = min(max(1, frames), 10_080)
        let blockBytesPerCh = blockFrames * 2
        var body = Data()
        var fOff = 0
        while fOff < frames {
            let n = min(blockFrames, frames - fOff)
            let bytesPerCh = n * 2
            body.append(contentsOf: "BLCK".utf8)
            appendBE(&body, UInt32(bytesPerCh))
            body.append(Data(count: 24))
            for c in 0..<ch {
                for i in 0..<n {
                    appendBE(&body, samples[(fOff + i) * ch + c])
                }
            }
            fOff += n
        }
        var out = Data()
        out.append(contentsOf: "STRM".utf8)
        appendBE(&out, UInt32(body.count))
        appendBE(&out, UInt16(1))
        appendBE(&out, UInt16(16))
        appendBE(&out, UInt16(ch))
        appendBE(&out, UInt16(0))
        appendBE(&out, UInt32(sampleRate))
        appendBE(&out, UInt32(frames))
        appendBE(&out, UInt32(0))
        appendBE(&out, UInt32(frames))
        appendBE(&out, UInt32(blockBytesPerCh))
        out.append(Data(count: 4))
        out.append(0x7F)
        out.append(Data(count: 23))
        out.append(body)
        return out
    }

    public static func decodeAST(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 64, b[0] == 0x53, b[1] == 0x54, b[2] == 0x52, b[3] == 0x4D else {
            throw FFmpegError.mediaFailure("Invalid AST STRM header")
        }
        let codecID = u16BE(b, 8)
        let ch = max(1, Int(u16BE(b, 12)))
        let sr = Int(u32BE(b, 16))
        guard codecID == 1 else {
            throw FFmpegError.unsupportedCodec("AST codec \(codecID) unsupported (PCM16BE supported)")
        }
        var samples: [Int16] = []
        var off = 64
        while off + 32 <= b.count {
            guard b[off] == 0x42, b[off + 1] == 0x4C, b[off + 2] == 0x43, b[off + 3] == 0x4B else {
                break
            }
            let bytesPerCh = Int(u32BE(b, off + 4))
            off += 32
            let totalBytes = bytesPerCh * ch
            guard off + totalBytes <= b.count else { break }
            let nFrames = bytesPerCh / 2
            var blockOut = [Int16](repeating: 0, count: nFrames * ch)
            for c in 0..<ch {
                let cOff = off + c * bytesPerCh
                for i in 0..<nFrames {
                    blockOut[i * ch + c] = Int16(bitPattern: u16BE(b, cOff + i * 2))
                }
            }
            samples.append(contentsOf: blockOut)
            off += totalBytes
        }
        return .init(samples: samples, sampleRate: sr, channels: ch)
    }

    public static func encodeRSO(samples: [Int16], sampleRate: Int) -> Data {
        let clampedCount = min(samples.count, 65_535)
        var out = Data(capacity: 8 + clampedCount)
        appendBE(&out, UInt16(0x0100))
        appendBE(&out, UInt16(clampedCount))
        appendBE(&out, UInt16(min(65_535, max(2000, sampleRate))))
        appendBE(&out, UInt16(0))
        for i in 0..<clampedCount {
            let u8 = UInt8(clamping: (Int(samples[i]) >> 8) + 128)
            out.append(u8)
        }
        return out
    }

    public static func decodeRSO(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 8 else { throw FFmpegError.mediaFailure("Truncated RSO header") }
        let codec = u16BE(b, 0)
        let size = Int(u16BE(b, 2))
        let sr = Int(u16BE(b, 4))
        guard codec == 0x0100, 8 + size <= b.count else {
            throw FFmpegError.mediaFailure("Invalid or unsupported RSO stream (codec=0x\(String(codec, radix: 16)))")
        }
        var out = [Int16]()
        out.reserveCapacity(size)
        for i in 0..<size {
            out.append(Int16((Int(b[8 + i]) - 128) << 8))
        }
        return .init(samples: out, sampleRate: sr, channels: 1)
    }

    public static func encodeKVAG(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let ch = min(2, max(1, channels))
        let encoded = V18Codecs.encodeADPCMIMASSI(samples, channels: ch)
        var out = Data(capacity: 14 + encoded.count)
        out.append(contentsOf: "KVAG".utf8)
        appendLE(&out, UInt32(encoded.count))
        appendLE(&out, UInt32(sampleRate))
        appendLE(&out, UInt16(ch == 2 ? 1 : 0))
        out.append(encoded)
        return out
    }

    public static func decodeKVAG(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 14, b[0] == 0x4B, b[1] == 0x56, b[2] == 0x41, b[3] == 0x47 else {
            throw FFmpegError.mediaFailure("Invalid KVAG magic")
        }
        let dataSize = Int(u32LE(b, 4))
        let sr = Int(u32LE(b, 8))
        let stereo = u16LE(b, 12) != 0
        let ch = stereo ? 2 : 1
        let payload = Data(b[14..<min(b.count, 14 + dataSize)])
        let pcm = V18Codecs.decodeADPCMIMASSI(payload, channels: ch)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func encodeALP(samples: [Int16], sampleRate: Int = 22_050, channels: Int = 1) -> Data {
        let ch = min(2, max(1, channels))
        let payload = V18Codecs.encodeADPCMIMAALP(samples, channels: ch)
        var out = Data(capacity: 16 + payload.count)
        out.append(contentsOf: "ALP ".utf8)
        appendLE(&out, UInt32(8))
        out.append(contentsOf: "ADPCM\0".utf8)
        appendBE(&out, UInt16(ch))
        out.append(payload)
        return out
    }

    public static func decodeALP(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 16, b[0] == 0x41, b[1] == 0x4C, b[2] == 0x50, b[3] == 0x20 else {
            throw FFmpegError.mediaFailure("Invalid ALP magic")
        }
        let hdrLen = Int(u32LE(b, 4))
        let dataOff = 8 + hdrLen
        guard dataOff <= b.count else { throw FFmpegError.mediaFailure("Truncated ALP header") }
        let ch = max(1, Int(b[15] != 0 ? b[15] : b[14]))
        let sr = (hdrLen == 8) ? 22_050 : (dataOff >= 20 ? Int(u32LE(b, 16)) : 22_050)
        let pcm = V18Codecs.decodeADPCMIMAALP(Data(b[dataOff...]), channels: ch)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func encodeAPM(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let ch = min(2, max(1, channels))
        let payload = V18Codecs.encodeADPCMIMAAPM(samples, channels: ch)
        var out = Data(capacity: 100 + payload.count)
        appendLE(&out, UInt16(0x2000))
        appendLE(&out, UInt16(ch))
        appendLE(&out, UInt32(sampleRate))
        appendLE(&out, UInt32(sampleRate * ch / 2))
        appendLE(&out, UInt16(ch))
        appendLE(&out, UInt16(4))
        appendLE(&out, UInt32(80))
        out.append(contentsOf: "vs12".utf8)
        appendLE(&out, UInt32(100 + payload.count))
        appendLE(&out, UInt32(payload.count))
        appendLE(&out, UInt32(0xFFFF_FFFF))
        out.append(Data(count: 60))
        out.append(contentsOf: "DATA".utf8)
        out.append(payload)
        return out
    }

    public static func decodeAPM(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 100, u16LE(b, 0) == 0x2000,
            b[20] == 0x76, b[21] == 0x73, b[22] == 0x31, b[23] == 0x32
        else {
            throw FFmpegError.mediaFailure("Invalid APM header")
        }
        let ch = max(1, Int(u16LE(b, 2)))
        let sr = Int(u32LE(b, 4))
        let dataOff = 100
        let pcm = V18Codecs.decodeADPCMIMAAPM(Data(b[dataOff...]), channels: ch)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func encodeArgoASF(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let ch = min(2, max(1, channels))
        let frames = samples.count / ch
        let numBlocks = (frames + 31) / 32
        let payload = V18Codecs.encodeADPCMArgo(samples, channels: ch)
        var out = Data(capacity: 44 + payload.count)
        out.append(contentsOf: "ASF\0".utf8)
        appendLE(&out, UInt16(2))
        appendLE(&out, UInt16(1))
        appendLE(&out, UInt32(1))
        appendLE(&out, UInt32(24))
        out.append(contentsOf: "swift   ".utf8)
        appendLE(&out, UInt32(numBlocks))
        appendLE(&out, UInt32(32))
        appendLE(&out, UInt32(0))
        appendLE(&out, UInt16(sampleRate))
        appendLE(&out, UInt16(0xFFFF))
        var flags: UInt32 = (1 << 0) | (1 << 2) | (1 << 3)
        if ch == 2 { flags |= (1 << 1) }
        appendLE(&out, flags)
        out.append(payload)
        return out
    }

    public static func decodeArgoASF(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 44, b[0] == 0x41, b[1] == 0x53, b[2] == 0x46, b[3] == 0x00 else {
            throw FFmpegError.mediaFailure("Invalid Argonaut ASF header")
        }
        let chunkOff = Int(u32LE(b, 12))
        guard chunkOff + 20 <= b.count else { throw FFmpegError.mediaFailure("Truncated Argo ASF chunk header") }
        let sr = Int(u16LE(b, chunkOff + 12))
        let flags = u32LE(b, chunkOff + 16)
        let ch = ((flags & 2) != 0) ? 2 : 1
        let pcm = V18Codecs.decodeADPCMArgo(Data(b[(chunkOff + 20)...]), channels: ch)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func encodeWSAUD(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let ch = min(2, max(1, channels))
        let payload = V18Codecs.encodeADPCMIMAWS(samples, channels: ch)
        var out = Data(capacity: 12 + 8 + payload.count)
        let chunkSize = payload.count
        let outSize = samples.count * 2
        appendLE(&out, UInt16(sampleRate))
        appendLE(&out, UInt32(chunkSize + 8))
        appendLE(&out, UInt32(outSize))
        let flags: UInt8 = (ch == 2 ? 1 : 0) | 2
        out.append(flags)
        out.append(99)
        appendLE(&out, UInt16(min(65_535, chunkSize)))
        appendLE(&out, UInt16(min(65_535, outSize)))
        appendLE(&out, UInt32(0x0000_DEAF))
        out.append(payload)
        return out
    }

    public static func decodeWSAUD(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 12 else { throw FFmpegError.mediaFailure("Truncated WSAUD header") }
        let sr = Int(u16LE(b, 0))
        let flags = b[10]
        let type = b[11]
        let ch = ((flags & 1) != 0) ? 2 : 1
        guard type == 99 || type == 1 else {
            throw FFmpegError.unsupportedCodec("Unsupported WSAUD type \(type)")
        }
        var chunks = Data()
        var off = 12
        while off + 8 <= b.count {
            let sz = Int(u16LE(b, off))
            let magic = u32LE(b, off + 4)
            guard magic == 0x0000_DEAF, off + 8 + sz <= b.count else { break }
            chunks.append(contentsOf: b[(off + 8)..<(off + 8 + sz)])
            off += 8 + sz
        }
        let pcm =
            (type == 99)
            ? V18Codecs.decodeADPCMIMAWS(chunks, channels: ch)
            : V18Codecs.decodeWestwoodSND1(chunks)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func encodeADX(samples: [Int16], sampleRate: Int, channels: Int) -> Data {
        let ch = min(2, max(1, channels))
        let frames = samples.count / ch
        let cutoff = 500
        let payload = V18Codecs.encodeADPCMADX(
            samples, sampleRate: sampleRate, channels: ch, cutoff: cutoff)
        var out = Data(capacity: 36 + payload.count + 18)
        appendBE(&out, UInt16(0x8000))
        appendBE(&out, UInt16(32))
        out.append(3)
        out.append(18)
        out.append(4)
        out.append(UInt8(ch))
        appendBE(&out, UInt32(sampleRate))
        appendBE(&out, UInt32(frames))
        appendBE(&out, UInt16(cutoff))
        out.append(3)
        out.append(0)
        out.append(Data(count: 10))
        out.append(contentsOf: "(c)CRI".utf8)
        out.append(payload)
        appendBE(&out, UInt16(0x8001))
        appendBE(&out, UInt16(14))
        out.append(Data(count: 14))
        return out
    }

    public static func decodeADX(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 36, u16BE(b, 0) == 0x8000 else {
            throw FFmpegError.mediaFailure("Invalid ADX header magic")
        }
        let dataOff = Int(u16BE(b, 2)) + 4
        guard dataOff <= b.count, b[4] == 3, b[5] == 18 else {
            throw FFmpegError.mediaFailure("Unsupported ADX header layout")
        }
        let ch = max(1, Int(b[7]))
        let sr = Int(u32BE(b, 8))
        let totalSamples = Int(u32BE(b, 12))
        let cutoff = Int(u16BE(b, 16))
        let pcm = V18Codecs.decodeADPCMADX(
            Data(b[dataOff...]), sampleRate: sr, channels: ch, cutoff: cutoff, totalFrames: totalSamples)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func decodeDSF(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 92, b[0] == 0x44, b[1] == 0x53, b[2] == 0x44, b[3] == 0x20 else {
            throw FFmpegError.mediaFailure("Invalid DSF header magic")
        }
        guard b[28] == 0x66, b[29] == 0x6D, b[30] == 0x74, b[31] == 0x20 else {
            throw FFmpegError.mediaFailure("Missing DSF fmt chunk")
        }
        let ch = max(1, Int(u32LE(b, 52)))
        let dsdRate = Int(u32LE(b, 56))
        let bps = Int(u32LE(b, 60))
        let blockSizePerCh = max(1, Int(u32LE(b, 72)))
        guard b[80] == 0x64, b[81] == 0x61, b[82] == 0x74, b[83] == 0x61 else {
            throw FFmpegError.mediaFailure("Missing DSF data chunk")
        }
        let dataChunkSize = Int(u64LE(b, 84))
        let payloadEnd = min(b.count, 80 + dataChunkSize)
        let lsbf = (bps == 1)
        let pcm = V18Codecs.decodeDSDPlanarBlocks(
            Data(b[92..<payloadEnd]), channels: ch, blockSizePerChannel: blockSizePerCh, lsbf: lsbf)
        let outRate = max(8000, dsdRate / 8)
        return .init(samples: pcm, sampleRate: outRate, channels: ch)
    }

    public static func decodeEPAF(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 2048 else { throw FFmpegError.mediaFailure("Truncated EPAF file") }
        let isLE = (b[0] == 0x66 && b[1] == 0x61 && b[2] == 0x70 && b[3] == 0x20)
        let isBE = (b[0] == 0x20 && b[1] == 0x70 && b[2] == 0x61 && b[3] == 0x66)
        guard isLE || isBE else { throw FFmpegError.mediaFailure("Invalid EPAF magic") }
        let sr = Int(isLE ? u32LE(b, 8) : u32BE(b, 8))
        let codec = Int(isLE ? u32LE(b, 12) : u32BE(b, 12))
        let ch = max(1, Int(isLE ? u32LE(b, 16) : u32BE(b, 16)))
        guard codec == 0 else {
            throw FFmpegError.unsupportedCodec("Unsupported EPAF codec \(codec)")
        }
        let payload = b[2048...]
        let count = payload.count / 2
        var pcm = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let o = 2048 + i * 2
            pcm[i] = Int16(bitPattern: isLE ? u16LE(b, o) : u16BE(b, o))
        }
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func decodeBRSTMOrBFSTM(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 64 else { throw FFmpegError.mediaFailure("Truncated BRSTM/BFSTM") }
        let magic = String(decoding: b[0..<4], as: UTF8.self)
        guard magic == "RSTM" || magic == "FSTM" else {
            throw FFmpegError.mediaFailure("Invalid BRSTM/BFSTM magic '\(magic)'")
        }
        let isBE = (b[4] == 0xFE && b[5] == 0xFF)
        let r16: (Int) -> UInt16 = { isBE ? u16BE(b, $0) : u16LE(b, $0) }
        let r32: (Int) -> UInt32 = { isBE ? u32BE(b, $0) : u32LE(b, $0) }
        let headOff = Int(r32(magic == "RSTM" ? 16 : 24))
        guard headOff + 40 <= b.count else { throw FFmpegError.mediaFailure("Invalid BRSTM/BFSTM INFO offset") }
        let codec = b[headOff + 8]
        let ch = max(1, Int(b[headOff + 10]))
        let sr = Int(r16(headOff + 12))
        let dataOff = Int(r32(magic == "RSTM" ? 32 : 40))
        guard dataOff + 32 <= b.count else { throw FFmpegError.mediaFailure("Invalid BRSTM/BFSTM DATA offset") }
        let payloadStart = dataOff + 32
        var pcm: [Int16] = []
        if codec == 0 {
            for i in payloadStart..<b.count {
                pcm.append(Int16(Int8(bitPattern: b[i])) << 8)
            }
        } else if codec == 1 {
            var o = payloadStart
            while o + 2 <= b.count {
                pcm.append(Int16(bitPattern: r16(o)))
                o += 2
            }
        } else {
            throw FFmpegError.unsupportedCodec("BRSTM/BFSTM codec \(codec) unsupported (PCM8/PCM16 supported)")
        }
        return .init(samples: pcm, sampleRate: max(8000, sr), channels: ch)
    }


    public static func encodeFITS(bgra: [UInt8], width: Int, height: Int) -> Data {
        func card(_ key: String, _ value: String) -> String {
            let k = key.padding(toLength: 8, withPad: " ", startingAt: 0)
            let v = String(repeating: " ", count: max(0, 20 - value.count)) + value
            return ("\(k)= \(v)").padding(toLength: 80, withPad: " ", startingAt: 0)
        }
        var header = ""
        header += card("SIMPLE", "T")
        header += card("BITPIX", "8")
        header += card("NAXIS", "3")
        header += card("NAXIS1", "\(width)")
        header += card("NAXIS2", "\(height)")
        header += card("NAXIS3", "3")
        header += card("DATAMIN", "0")
        header += card("DATAMAX", "255")
        header += ("CTYPE3  = 'RGB     '").padding(toLength: 80, withPad: " ", startingAt: 0)
        header += "END".padding(toLength: 80, withPad: " ", startingAt: 0)
        let padHeader = (2880 - (header.count % 2880)) % 2880
        header += String(repeating: " ", count: padHeader)

        let n = width * height
        var out = Data(header.utf8)
        out.reserveCapacity(header.count + n * 3 + 2880)
        var rPlane = [UInt8](repeating: 0, count: n)
        var gPlane = [UInt8](repeating: 0, count: n)
        var bPlane = [UInt8](repeating: 0, count: n)
        for y in 0..<height {
            let srcY = height - 1 - y
            for x in 0..<width {
                let dstI = y * width + x
                let srcP = (srcY * width + x) * 4
                bPlane[dstI] = bgra[srcP + 0]
                gPlane[dstI] = bgra[srcP + 1]
                rPlane[dstI] = bgra[srcP + 2]
            }
        }
        out.append(contentsOf: rPlane)
        out.append(contentsOf: gPlane)
        out.append(contentsOf: bPlane)
        let rem = (n * 3) % 2880
        if rem != 0 { out.append(Data(count: 2880 - rem)) }
        return out
    }

    public static func decodeFITS(_ data: Data) throws -> (bgra: [UInt8], width: Int, height: Int) {
        let b = [UInt8](data)
        guard b.count >= 2880 else { throw FFmpegError.mediaFailure("Truncated FITS header") }
        var bitpix = 8
        var naxis = 2
        var naxis1 = 0
        var naxis2 = 0
        var naxis3 = 1
        var bzero = 0.0
        var bscale = 1.0
        var headerBlocks = 1
        var foundEnd = false
        var pos = 0
        while pos + 80 <= b.count {
            let line = String(decoding: b[pos..<(pos + 80)], as: UTF8.self)
            let key = line.prefix(8).trimmingCharacters(in: .whitespaces)
            if key == "END" {
                headerBlocks = (pos / 2880) + 1
                foundEnd = true
                break
            }
            if line.dropFirst(8).hasPrefix("= ") {
                let rawVal = line.dropFirst(10).split(separator: "/").first?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                switch key {
                case "BITPIX": bitpix = Int(rawVal) ?? bitpix
                case "NAXIS": naxis = Int(rawVal) ?? naxis
                case "NAXIS1": naxis1 = Int(rawVal) ?? naxis1
                case "NAXIS2": naxis2 = Int(rawVal) ?? naxis2
                case "NAXIS3": naxis3 = Int(rawVal) ?? naxis3
                case "BZERO": bzero = Double(rawVal) ?? bzero
                case "BSCALE": bscale = Double(rawVal) ?? bscale
                default: break
                }
            }
            pos += 80
        }
        guard foundEnd, naxis1 > 0, naxis2 > 0 else {
            throw FFmpegError.mediaFailure("Invalid FITS header")
        }
        let dataStart = headerBlocks * 2880
        let bps = abs(bitpix) / 8
        let planeCount = (naxis >= 3) ? max(1, naxis3) : 1
        let n = naxis1 * naxis2
        guard dataStart + n * planeCount * bps <= b.count else {
            throw FFmpegError.mediaFailure("Truncated FITS pixel data")
        }

        func readSample(_ off: Int) -> UInt8 {
            let v: Double
            switch bitpix {
            case 8: v = Double(b[off]) * bscale + bzero
            case 16:
                let s = Int16(bitPattern: u16BE(b, off))
                v = (Double(s) * bscale + bzero) / 256.0
            case -32:
                let f = Float(bitPattern: u32BE(b, off))
                v = Double(f) * 255.0
            default:
                v = Double(b[off])
            }
            return UInt8(clamping: Int(v.rounded()))
        }

        var bgra = [UInt8](repeating: 255, count: n * 4)
        if planeCount >= 3 {
            let rBase = dataStart
            let gBase = dataStart + n * bps
            let bBase = dataStart + 2 * n * bps
            let aBase = (planeCount >= 4) ? (dataStart + 3 * n * bps) : -1
            for y in 0..<naxis2 {
                let dstY = naxis2 - 1 - y
                for x in 0..<naxis1 {
                    let i = y * naxis1 + x
                    let d = (dstY * naxis1 + x) * 4
                    bgra[d + 0] = readSample(bBase + i * bps)
                    bgra[d + 1] = readSample(gBase + i * bps)
                    bgra[d + 2] = readSample(rBase + i * bps)
                    bgra[d + 3] = (aBase >= 0) ? readSample(aBase + i * bps) : 255
                }
            }
        } else {
            for y in 0..<naxis2 {
                let dstY = naxis2 - 1 - y
                for x in 0..<naxis1 {
                    let i = y * naxis1 + x
                    let d = (dstY * naxis1 + x) * 4
                    let g = readSample(dataStart + i * bps)
                    bgra[d + 0] = g
                    bgra[d + 1] = g
                    bgra[d + 2] = g
                    bgra[d + 3] = 255
                }
            }
        }
        return (bgra, naxis1, naxis2)
    }

    public static func encodeFilmstrip(framesBGRA: [[UInt8]], width: Int, height: Int, fps: Int = 25) -> Data {
        var out = Data(capacity: framesBGRA.count * width * height * 4 + 36)
        for frame in framesBGRA {
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            for i in 0..<(width * height) {
                rgba[i * 4 + 0] = frame[i * 4 + 2]
                rgba[i * 4 + 1] = frame[i * 4 + 1]
                rgba[i * 4 + 2] = frame[i * 4 + 0]
                rgba[i * 4 + 3] = frame[i * 4 + 3]
            }
            out.append(contentsOf: rgba)
        }
        out.append(contentsOf: "Rand".utf8)
        appendBE(&out, UInt32(framesBGRA.count))
        appendBE(&out, UInt16(0))
        appendBE(&out, UInt16(0))
        appendBE(&out, UInt16(width))
        appendBE(&out, UInt16(height))
        appendBE(&out, UInt16(0))
        appendBE(&out, UInt16(max(1, fps)))
        out.append(Data(count: 16))
        return out
    }

    public static func decodeFilmstrip(_ data: Data) throws -> (framesBGRA: [[UInt8]], width: Int, height: Int, fps: Int) {
        let b = [UInt8](data)
        guard b.count >= 36 else { throw FFmpegError.mediaFailure("Truncated Filmstrip") }
        let t = b.count - 36
        guard b[t] == 0x52, b[t + 1] == 0x61, b[t + 2] == 0x6E, b[t + 3] == 0x64 else {
            throw FFmpegError.mediaFailure("Invalid Filmstrip Rand trailer")
        }
        let nFrames = Int(u32BE(b, t + 4))
        let w = Int(u16BE(b, t + 12))
        let h = Int(u16BE(b, t + 14))
        let fps = max(1, Int(u16BE(b, t + 18)))
        let frameSize = w * h * 4
        guard w > 0, h > 0, nFrames * frameSize <= t else {
            throw FFmpegError.mediaFailure("Invalid Filmstrip geometry")
        }
        var frames: [[UInt8]] = []
        frames.reserveCapacity(nFrames)
        for f in 0..<nFrames {
            let base = f * frameSize
            var bgra = [UInt8](repeating: 0, count: frameSize)
            for i in 0..<(w * h) {
                bgra[i * 4 + 0] = b[base + i * 4 + 2]
                bgra[i * 4 + 1] = b[base + i * 4 + 1]
                bgra[i * 4 + 2] = b[base + i * 4 + 0]
                bgra[i * 4 + 3] = b[base + i * 4 + 3]
            }
            frames.append(bgra)
        }
        return (frames, w, h, fps)
    }

    public static func decodeSER(_ data: Data) throws -> (framesBGRA: [[UInt8]], width: Int, height: Int) {
        let b = [UInt8](data)
        guard b.count >= 178, String(decoding: b[0..<14], as: UTF8.self) == "LUCAM-RECORDER" else {
            throw FFmpegError.mediaFailure("Invalid SER LUCAM-RECORDER header")
        }
        let colorID = Int(u32LE(b, 18))
        let w = Int(u32LE(b, 26))
        let h = Int(u32LE(b, 30))
        let depth = Int(u32LE(b, 34))
        let frameCount = Int(u32LE(b, 38))
        let bytesPerPlane = (depth > 8) ? 2 : 1
        let planes = (colorID == 100 || colorID == 101) ? 3 : 1
        let frameBytes = w * h * planes * bytesPerPlane
        guard w > 0, h > 0, frameCount > 0, 178 + frameCount * frameBytes <= b.count else {
            throw FFmpegError.mediaFailure("Truncated SER video frames")
        }
        var frames: [[UInt8]] = []
        frames.reserveCapacity(frameCount)
        for f in 0..<frameCount {
            let base = 178 + f * frameBytes
            var bgra = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) {
                if planes == 3 {
                    let o = base + i * 3 * bytesPerPlane
                    let c0 = bytesPerPlane == 2 ? b[o + 1] : b[o]
                    let c1 = bytesPerPlane == 2 ? b[o + 3] : b[o + 1]
                    let c2 = bytesPerPlane == 2 ? b[o + 5] : b[o + 2]
                    if colorID == 101 {
                        bgra[i * 4 + 0] = c0; bgra[i * 4 + 1] = c1; bgra[i * 4 + 2] = c2
                    } else {
                        bgra[i * 4 + 0] = c2; bgra[i * 4 + 1] = c1; bgra[i * 4 + 2] = c0
                    }
                } else {
                    let o = base + i * bytesPerPlane
                    let g = bytesPerPlane == 2 ? b[o + 1] : b[o]
                    bgra[i * 4 + 0] = g; bgra[i * 4 + 1] = g; bgra[i * 4 + 2] = g
                }
            }
            frames.append(bgra)
        }
        return (frames, w, h)
    }

    public static func encodeSMJPEG(jpegFrames: [Data], width: Int, height: Int, fps: Double = 25.0) -> Data {
        var out = Data()
        out.append(contentsOf: [0x00, 0x0A, 0x53, 0x4D, 0x4A, 0x50, 0x45, 0x47])
        appendBE(&out, UInt32(0))
        let durMs = UInt32((Double(jpegFrames.count) / max(1.0, fps) * 1000.0).rounded())
        appendBE(&out, durMs)
        out.append(contentsOf: "_VID".utf8)
        appendBE(&out, UInt32(12))
        appendBE(&out, UInt32(jpegFrames.count))
        appendBE(&out, UInt16(width))
        appendBE(&out, UInt16(height))
        out.append(contentsOf: "JFIF".utf8)
        out.append(contentsOf: "HEND".utf8)
        for (i, jpg) in jpegFrames.enumerated() {
            out.append(contentsOf: "vidD".utf8)
            let tsMs = UInt32((Double(i) / max(1.0, fps) * 1000.0).rounded())
            appendBE(&out, tsMs)
            appendBE(&out, UInt32(jpg.count))
            out.append(jpg)
        }
        out.append(contentsOf: "DONE".utf8)
        return out
    }

    public static func decodeSMJPEG(_ data: Data) throws -> (jpegFrames: [Data], width: Int, height: Int) {
        let b = [UInt8](data)
        guard b.count >= 16, b[0] == 0x00, b[1] == 0x0A,
            String(decoding: b[2..<8], as: UTF8.self) == "SMJPEG"
        else {
            throw FFmpegError.mediaFailure("Invalid SMJPEG magic")
        }
        var w = 0
        var h = 0
        var off = 16
        var frames: [Data] = []
        while off + 4 <= b.count {
            let tag = String(decoding: b[off..<(off + 4)], as: UTF8.self)
            off += 4
            if tag == "HEND" {
                continue
            } else if tag == "DONE" {
                break
            } else if tag == "_VID" && off + 16 <= b.count {
                let sz = Int(u32BE(b, off))
                w = Int(u16BE(b, off + 8))
                h = Int(u16BE(b, off + 10))
                off += 4 + sz
            } else if (tag == "_TXT" || tag == "_SND") && off + 4 <= b.count {
                let sz = Int(u32BE(b, off))
                off += 4 + sz
            } else if tag == "vidD" && off + 8 <= b.count {
                let sz = Int(u32BE(b, off + 4))
                off += 8
                guard off + sz <= b.count else { break }
                frames.append(Data(b[off..<(off + sz)]))
                off += sz
            } else if tag == "sndD" && off + 8 <= b.count {
                let sz = Int(u32BE(b, off + 4))
                off += 8 + sz
            } else {
                break
            }
        }
        return (frames, w, h)
    }

    public static let ktxMagic: [UInt8] = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x31, 0x31, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]

    public static func encodeKTX(bgra: [UInt8], width: Int, height: Int) -> Data {
        var out = Data(capacity: 68 + width * height * 4)
        out.append(contentsOf: ktxMagic)
        appendLE(&out, UInt32(0x0403_0201))
        appendLE(&out, UInt32(0x1401))
        appendLE(&out, UInt32(1))
        appendLE(&out, UInt32(0x1908))
        appendLE(&out, UInt32(0x8058))
        appendLE(&out, UInt32(0x1908))
        appendLE(&out, UInt32(width))
        appendLE(&out, UInt32(height))
        appendLE(&out, UInt32(0))
        appendLE(&out, UInt32(0))
        appendLE(&out, UInt32(1))
        appendLE(&out, UInt32(1))
        appendLE(&out, UInt32(0))
        appendLE(&out, UInt32(width * height * 4))
        for i in 0..<(width * height) {
            out.append(bgra[i * 4 + 2])
            out.append(bgra[i * 4 + 1])
            out.append(bgra[i * 4 + 0])
            out.append(bgra[i * 4 + 3])
        }
        return out
    }

    public static func decodeKTX(_ data: Data) throws -> (bgra: [UInt8], width: Int, height: Int) {
        let b = [UInt8](data)
        guard b.count >= 68, Array(b[0..<12]) == ktxMagic else {
            throw FFmpegError.mediaFailure("Invalid KTX 1.0 magic")
        }
        let w = Int(u32LE(b, 36))
        let h = Int(u32LE(b, 40))
        let kvBytes = Int(u32LE(b, 60))
        let imgOff = 64 + kvBytes
        guard imgOff + 4 <= b.count else { throw FFmpegError.mediaFailure("Truncated KTX image size") }
        let imgBytes = Int(u32LE(b, imgOff))
        let start = imgOff + 4
        guard w > 0, h > 0, start + min(imgBytes, w * h * 4) <= b.count else {
            throw FFmpegError.mediaFailure("Truncated KTX pixel payload")
        }
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            bgra[i * 4 + 0] = b[start + i * 4 + 2]
            bgra[i * 4 + 1] = b[start + i * 4 + 1]
            bgra[i * 4 + 2] = b[start + i * 4 + 0]
            bgra[i * 4 + 3] = b[start + i * 4 + 3]
        }
        return (bgra, w, h)
    }


    public static func encodeSPDIFBurst(payload: Data, dataType: UInt16 = 0x0001, burstBytes: Int = 6144) -> Data {
        let target = max(burstBytes, ((payload.count + 8 + 3) & ~3))
        var out = Data(capacity: target)
        appendLE(&out, UInt16(0xF872))
        appendLE(&out, UInt16(0x4E1F))
        appendLE(&out, dataType)
        appendLE(&out, UInt16(min(65_535, payload.count * 8)))
        let b = [UInt8](payload)
        var i = 0
        while i + 1 < b.count {
            out.append(b[i + 1])
            out.append(b[i])
            i += 2
        }
        if i < b.count {
            out.append(0)
            out.append(b[i])
        }
        if out.count < target {
            out.append(Data(count: target - out.count))
        }
        return out
    }

    public static func decodeSPDIFBursts(_ data: Data) throws -> [(dataType: UInt16, payload: Data)] {
        let b = [UInt8](data)
        var bursts: [(UInt16, Data)] = []
        var off = 0
        while off + 8 <= b.count {
            if b[off] == 0x72 && b[off + 1] == 0xF8 && b[off + 2] == 0x1F && b[off + 3] == 0x4E {
                let pc = u16LE(b, off + 4)
                let pdBits = Int(u16LE(b, off + 6))
                let byteLen = (pdBits + 7) / 8
                let start = off + 8
                guard start + byteLen <= b.count else { break }
                var unswapped = Data(capacity: byteLen)
                var i = 0
                while i + 1 < byteLen {
                    unswapped.append(b[start + i + 1])
                    unswapped.append(b[start + i])
                    i += 2
                }
                if i < byteLen { unswapped.append(b[start + i]) }
                bursts.append((pc, unswapped))
                off = start + max(byteLen, 1)
            } else {
                off += 2
            }
        }
        return bursts
    }

    public static func decodeSMPTE337M(_ data: Data) throws -> [(dataType: UInt16, payload: Data)] {
        let bursts = try decodeSPDIFBursts(data)
        if !bursts.isEmpty { return bursts }
        let b = [UInt8](data)
        var out: [(UInt16, Data)] = []
        var off = 0
        while off + 8 <= b.count {
            if b[off] == 0xF8 && b[off + 1] == 0x72 && b[off + 2] == 0x4E && b[off + 3] == 0x1F {
                let pc = u16BE(b, off + 4)
                let byteLen = (Int(u16BE(b, off + 6)) + 7) / 8
                guard off + 8 + byteLen <= b.count else { break }
                out.append((pc, Data(b[(off + 8)..<(off + 8 + byteLen)])))
                off += 8 + max(1, byteLen)
            } else {
                off += 2
            }
        }
        return out
    }


    public static func muxMPEGPS(
        videoPackets: [(pts90k: Int64, data: Data)],
        audioPackets: [(pts90k: Int64, data: Data)]
    ) -> Data {
        var out = Data()
        func appendPackHeader(scr90k: Int64) {
            out.append(contentsOf: [0x00, 0x00, 0x01, 0xBA])
            let s = UInt64(max(0, scr90k))
            let b0 = UInt8(0x44 | (((s >> 30) & 0x07) << 3) | ((s >> 28) & 0x03))
            let b1 = UInt8((s >> 20) & 0xFF)
            let b2 = UInt8((((s >> 15) & 0x1F) << 3) | 0x04 | ((s >> 13) & 0x03))
            let b3 = UInt8((s >> 5) & 0xFF)
            let b4 = UInt8(((s & 0x1F) << 3) | 0x04)
            let b5: UInt8 = 0x01
            out.append(contentsOf: [b0, b1, b2, b3, b4, b5, 0x01, 0x89, 0xC3, 0xF8])
        }
        func appendPES(streamID: UInt8, pts90k: Int64, payload: Data) {
            var off = 0
            let maxChunk = 60_000
            while off < payload.count {
                let len = min(maxChunk, payload.count - off)
                let slice = payload[off..<(off + len)]
                out.append(contentsOf: [0x00, 0x00, 0x01, streamID])
                let pesLen = 8 + len
                appendBE(&out, UInt16(pesLen))
                out.append(contentsOf: [0x80, 0x80, 0x05])
                let p = UInt64(max(0, pts90k))
                out.append(UInt8(0x21 | (((p >> 30) & 0x07) << 1)))
                out.append(UInt8((p >> 22) & 0xFF))
                out.append(UInt8(0x01 | (((p >> 15) & 0x7F) << 1)))
                out.append(UInt8((p >> 7) & 0xFF))
                out.append(UInt8(0x01 | ((p & 0x7F) << 1)))
                out.append(slice)
                off += len
            }
        }
        for vp in videoPackets {
            appendPackHeader(scr90k: vp.pts90k)
            appendPES(streamID: 0xE0, pts90k: vp.pts90k, payload: vp.data)
        }
        for ap in audioPackets {
            appendPackHeader(scr90k: ap.pts90k)
            appendPES(streamID: 0xC0, pts90k: ap.pts90k, payload: ap.data)
        }
        out.append(contentsOf: [0x00, 0x00, 0x01, 0xB9])
        return out
    }

    public static func demuxMPEGPS(_ data: Data) throws -> (videoES: Data, audioES: Data) {
        let b = [UInt8](data)
        guard b.count >= 4, b[0] == 0x00, b[1] == 0x00, b[2] == 0x01, b[3] == 0xBA else {
            throw FFmpegError.mediaFailure("Invalid MPEG-PS pack start code")
        }
        var videoES = Data()
        var audioES = Data()
        var i = 0
        while i + 6 <= b.count {
            if b[i] == 0x00 && b[i + 1] == 0x00 && b[i + 2] == 0x01 {
                let code = b[i + 3]
                if code == 0xBA {
                    i += (i + 4 < b.count && (b[i + 4] & 0xC0) == 0x40) ? 14 : 12
                    continue
                } else if code == 0xB9 {
                    break
                } else if (0xC0...0xEF).contains(code) {
                    let pesLen = Int(u16BE(b, i + 4))
                    guard i + 6 + pesLen <= b.count, pesLen >= 3 else { break }
                    let hdrLen = Int(b[i + 8])
                    let payloadStart = i + 9 + hdrLen
                    let payloadEnd = i + 6 + pesLen
                    if payloadStart <= payloadEnd {
                        let slice = b[payloadStart..<payloadEnd]
                        if (0xE0...0xEF).contains(code) { videoES.append(contentsOf: slice) }
                        else { audioES.append(contentsOf: slice) }
                    }
                    i = payloadEnd
                    continue
                }
            }
            i += 1
        }
        return (videoES, audioES)
    }

    public static let mxfHeaderPartitionKey: [UInt8] = [
        0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01, 0x02, 0x04, 0x00,
    ]
    public static let mxfEssenceElementKey: [UInt8] = [
        0x06, 0x0E, 0x2B, 0x34, 0x01, 0x02, 0x01, 0x01, 0x0D, 0x01, 0x03, 0x01, 0x15, 0x01, 0x05, 0x00,
    ]
    public static let mxfFooterPartitionKey: [UInt8] = [
        0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01, 0x04, 0x04, 0x00,
    ]

    public static func encodeMXF(essenceFrames: [Data], operationalPattern: UInt8 = 0x01) -> Data {
        func appendBER4(_ d: inout Data, _ len: Int) {
            d.append(0x83)
            d.append(UInt8((len >> 16) & 0xFF))
            d.append(UInt8((len >> 8) & 0xFF))
            d.append(UInt8(len & 0xFF))
        }
        var out = Data()
        out.append(contentsOf: mxfHeaderPartitionKey)
        appendBER4(&out, 88)
        appendBE(&out, UInt16(1))
        appendBE(&out, UInt16(3))
        appendBE(&out, UInt32(1))
        appendBE(&out, UInt64(0))
        appendBE(&out, UInt64(0))
        appendBE(&out, UInt64(0))
        appendBE(&out, UInt64(0))
        appendBE(&out, UInt64(0))
        appendBE(&out, UInt32(0))
        appendBE(&out, UInt64(0))
        appendBE(&out, UInt32(1))
        out.append(contentsOf: [
            0x06, 0x0E, 0x2B, 0x34, 0x04, 0x01, 0x01, 0x01,
            0x0D, 0x01, 0x02, 0x01, operationalPattern, 0x01, 0x01, 0x00,
        ])
        appendBE(&out, UInt32(0))
        appendBE(&out, UInt32(16))
        for frame in essenceFrames {
            out.append(contentsOf: mxfEssenceElementKey)
            appendBER4(&out, frame.count)
            out.append(frame)
        }
        out.append(contentsOf: mxfFooterPartitionKey)
        appendBER4(&out, 88)
        out.append(Data(count: 88))
        return out
    }

    public static func demuxMXF(_ data: Data) throws -> [Data] {
        let b = [UInt8](data)
        guard b.count >= 20, b[0] == 0x06, b[1] == 0x0E, b[2] == 0x2B, b[3] == 0x34 else {
            throw FFmpegError.mediaFailure("Invalid MXF SMPTE KLV header")
        }
        var frames: [Data] = []
        var off = 0
        while off + 17 <= b.count {
            guard b[off] == 0x06 && b[off + 1] == 0x0E && b[off + 2] == 0x2B && b[off + 3] == 0x34 else {
                off += 1
                continue
            }
            let key = Array(b[off..<(off + 16)])
            off += 16
            let first = b[off]
            off += 1
            let len: Int
            if (first & 0x80) == 0 {
                len = Int(first)
            } else {
                let nBytes = Int(first & 0x7F)
                guard nBytes > 0, nBytes <= 8, off + nBytes <= b.count else { break }
                var v = 0
                for k in 0..<nBytes { v = (v << 8) | Int(b[off + k]) }
                off += nBytes
                len = v
            }
            guard off + len <= b.count else { break }
            if key[4] == 0x01 && key[5] == 0x02 && key[12] >= 0x15 {
                frames.append(Data(b[off..<(off + len)]))
            }
            off += len
        }
        return frames
    }

    public static let asfHeaderGUID: [UInt8] = [
        0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
    ]
    public static let asfDataGUID: [UInt8] = [
        0x36, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
    ]

    public static func encodeASF(packets: [Data]) -> Data {
        var out = Data()
        out.append(contentsOf: asfHeaderGUID)
        appendLE(&out, UInt64(30))
        appendLE(&out, UInt32(0))
        out.append(contentsOf: [0x01, 0x02])
        var payload = Data()
        for p in packets {
            appendLE(&payload, UInt32(p.count))
            payload.append(p)
        }
        out.append(contentsOf: asfDataGUID)
        appendLE(&out, UInt64(50 + payload.count))
        out.append(Data(count: 16))
        appendLE(&out, UInt64(packets.count))
        appendLE(&out, UInt16(0x0101))
        out.append(payload)
        return out
    }

    public static func demuxASF(_ data: Data) throws -> [Data] {
        let b = [UInt8](data)
        guard b.count >= 30, Array(b[0..<16]) == asfHeaderGUID else {
            throw FFmpegError.mediaFailure("Invalid ASF Header GUID")
        }
        let headerSize = Int(u64LE(b, 16))
        guard headerSize >= 30, headerSize + 50 <= b.count,
            Array(b[headerSize..<(headerSize + 16)]) == asfDataGUID
        else {
            return []
        }
        let pktCount = Int(u64LE(b, headerSize + 40))
        var off = headerSize + 50
        var out: [Data] = []
        for _ in 0..<pktCount {
            guard off + 4 <= b.count else { break }
            let sz = Int(u32LE(b, off))
            off += 4
            guard off + sz <= b.count else { break }
            out.append(Data(b[off..<(off + sz)]))
            off += sz
        }
        return out
    }


    public static func encodeRCWT(packets: [(ptsMs: Int64, ccTriplets: [UInt8])]) -> Data {
        var out = Data()
        out.append(contentsOf: [0xCC, 0xCC, 0xED, 0x00, 0x00, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00])
        for p in packets {
            appendLE(&out, UInt64(max(0, p.ptsMs)))
            let nTriplets = p.ccTriplets.count / 3
            appendLE(&out, UInt16(nTriplets))
            out.append(contentsOf: p.ccTriplets.prefix(nTriplets * 3))
        }
        return out
    }

    public static func decodeRCWT(_ data: Data) throws -> [(ptsMs: Int64, ccTriplets: [UInt8])] {
        let b = [UInt8](data)
        guard b.count >= 11, b[0] == 0xCC, b[1] == 0xCC, b[2] == 0xED else {
            throw FFmpegError.mediaFailure("Invalid RCWT header")
        }
        var off = 11
        var out: [(Int64, [UInt8])] = []
        while off + 10 <= b.count {
            let pts = Int64(bitPattern: u64LE(b, off))
            let count = Int(u16LE(b, off + 8))
            off += 10
            let bytes = count * 3
            guard off + bytes <= b.count else { break }
            out.append((pts, Array(b[off..<(off + bytes)])))
            off += bytes
        }
        return out
    }

    public static func encodeAMRContainer(frames: [Data], wideband: Bool = false) -> Data {
        var out = Data((wideband ? "#!AMR-WB\n" : "#!AMR\n").utf8)
        for f in frames { out.append(f) }
        return out
    }

    public static func encodeAC3Stream(frames: [Data]) -> Data {
        var out = Data()
        for f in frames { out.append(f) }
        return out
    }

    public static func encodeMP3Stream(frames: [Data], includeID3v2: Bool = false) -> Data {
        var out = Data()
        if includeID3v2 {
            out.append(contentsOf: [0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        }
        for f in frames { out.append(f) }
        return out
    }

    public static func encodeWebPLossless(bgra: [UInt8], width: Int, height: Int) throws -> Data {
        guard width > 0, height > 0, width <= 16_384, height <= 16_384, bgra.count >= width * height * 4 else {
            throw FFmpegError.invalidArguments("Invalid WebP dimensions or pixel buffer")
        }
        var bitBuf: UInt64 = 0
        var bitCount = 0
        var vp8l = Data()
        func writeBits(_ val: UInt64, _ n: Int) {
            bitBuf |= (val & ((UInt64(1) << n) - 1)) << bitCount
            bitCount += n
            while bitCount >= 8 {
                vp8l.append(UInt8(bitBuf & 0xFF))
                bitBuf >>= 8
                bitCount -= 8
            }
        }
        func flushBits() {
            if bitCount > 0 {
                vp8l.append(UInt8(bitBuf & 0xFF))
                bitBuf = 0
                bitCount = 0
            }
        }

        vp8l.append(0x2F)
        let hasAlpha = stride(from: 3, to: width * height * 4, by: 4).contains { bgra[$0] != 255 }
        writeBits(UInt64(width - 1), 14)
        writeBits(UInt64(height - 1), 14)
        writeBits(hasAlpha ? 1 : 0, 1)
        writeBits(0, 3)

        writeBits(0, 1)
        writeBits(0, 1)
        writeBits(0, 1)

        func writeFlat8BitCodeTable(alphabetSize: Int) {
            writeBits(0, 1)
            writeBits(8, 4)
            let clLens: [UInt64] = [0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1]
            for cl in clLens { writeBits(cl, 3) }
            writeBits(0, 1)
            for _ in 0..<256 { writeBits(1, 1) }
            for _ in 0..<(alphabetSize - 256) { writeBits(0, 1) }
        }

        func writeSingleSymbolTable(_ sym: UInt8) {
            writeBits(1, 1)
            writeBits(0, 1)
            writeBits(1, 1)
            writeBits(UInt64(sym), 8)
        }

        let rev8: [UInt64] = (0..<256).map { v in
            var x = UInt64(v)
            var r: UInt64 = 0
            for _ in 0..<8 {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            return r
        }

        writeFlat8BitCodeTable(alphabetSize: 280)
        writeFlat8BitCodeTable(alphabetSize: 256)
        writeFlat8BitCodeTable(alphabetSize: 256)
        if hasAlpha {
            writeFlat8BitCodeTable(alphabetSize: 256)
        } else {
            writeSingleSymbolTable(255)
        }
        writeSingleSymbolTable(0)

        let nPix = width * height
        for i in 0..<nPix {
            let b = Int(bgra[i * 4 + 0])
            let g = Int(bgra[i * 4 + 1])
            let r = Int(bgra[i * 4 + 2])
            let a = Int(bgra[i * 4 + 3])
            writeBits(rev8[g], 8)
            writeBits(rev8[r], 8)
            writeBits(rev8[b], 8)
            if hasAlpha {
                writeBits(rev8[a], 8)
            }
        }
        flushBits()

        let paddedPayloadLen = vp8l.count + (vp8l.count & 1)
        var riff = Data(capacity: 20 + paddedPayloadLen)
        riff.append(contentsOf: "RIFF".utf8)
        appendLE(&riff, UInt32(4 + 8 + paddedPayloadLen))
        riff.append(contentsOf: "WEBP".utf8)
        riff.append(contentsOf: "VP8L".utf8)
        appendLE(&riff, UInt32(vp8l.count))
        riff.append(vp8l)
        if (vp8l.count & 1) != 0 { riff.append(0) }
        return riff
    }
}
