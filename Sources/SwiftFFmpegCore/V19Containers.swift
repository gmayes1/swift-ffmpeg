import Foundation

public enum V19Containers {

    private static func u16LE(_ b: [UInt8], _ o: Int) -> UInt16 { V18FormatsAndContainers.u16LE(b, o) }
    private static func u16BE(_ b: [UInt8], _ o: Int) -> UInt16 { V18FormatsAndContainers.u16BE(b, o) }
    private static func u32LE(_ b: [UInt8], _ o: Int) -> UInt32 { V18FormatsAndContainers.u32LE(b, o) }
    private static func u32BE(_ b: [UInt8], _ o: Int) -> UInt32 { V18FormatsAndContainers.u32BE(b, o) }


    public static func decodeVAG(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 48, String(decoding: b[0..<4], as: UTF8.self) == "VAGp" else {
            throw FFmpegError.mediaFailure("Invalid VAGp header")
        }
        let sr = max(8000, Int(u32BE(b, 16)))
        let pcm = V18Codecs.decodeADPCMPSX(Data(b[48...]))
        return .init(samples: pcm, sampleRate: sr, channels: 1)
    }

    public static func decodeSVAG(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 0x800, String(decoding: b[0..<4], as: UTF8.self) == "Svag" else {
            throw FFmpegError.mediaFailure("Invalid Svag header")
        }
        let sr = max(8000, Int(u32LE(b, 8)))
        let ch = max(1, Int(u32LE(b, 12)))
        let pcm = V18Codecs.decodeADPCMPSX(Data(b[0x800...]))
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func decodePS2AudioContainer(_ data: Data, format: String) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 32 else { throw FFmpegError.mediaFailure("Truncated \(format) audio container") }
        let magic = String(decoding: b[0..<4], as: UTF8.self)
        var sr = 44_100
        var ch = 1
        var payloadOff = 32
        switch format {
        case "ads":
            guard magic == "SShd" else { throw FFmpegError.mediaFailure("Invalid ADS SShd magic") }
            sr = max(8000, Int(u32LE(b, 12)))
            ch = max(1, Int(u32LE(b, 16)))
            payloadOff = min(b.count, 40)
        case "vpk":
            guard magic == "VPK " else { throw FFmpegError.mediaFailure("Invalid VPK magic") }
            sr = max(8000, Int(u32LE(b, 12)))
            ch = max(1, Int(u32LE(b, 20)))
            payloadOff = min(b.count, 0x800)
        case "xvag":
            guard magic == "XVAG" else { throw FFmpegError.mediaFailure("Invalid XVAG magic") }
            payloadOff = min(b.count, Int(u32BE(b, 4)))
            sr = max(8000, Int(u32BE(b, 40)))
            ch = max(1, Int(u32BE(b, 32)))
        case "msf":
            guard magic.hasPrefix("MSF") else { throw FFmpegError.mediaFailure("Invalid MSF magic") }
            ch = max(1, Int(u32BE(b, 8)))
            sr = max(8000, Int(u32BE(b, 16)))
            payloadOff = min(b.count, 64)
        case "rsd":
            guard magic.hasPrefix("RSD") else { throw FFmpegError.mediaFailure("Invalid RSD magic") }
            ch = max(1, Int(u32LE(b, 8)))
            sr = max(8000, Int(u32LE(b, 16)))
            payloadOff = min(b.count, 0x800)
        default:
            payloadOff = min(b.count, 32)
        }
        let pcm = V18Codecs.decodeADPCMPSX(Data(b[payloadOff...]))
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }


    public static func decodeAPC(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 32, String(decoding: b[0..<8], as: UTF8.self) == "CRYO_APC" else {
            throw FFmpegError.mediaFailure("Invalid CRYO_APC magic")
        }
        let sr = max(8000, Int(u32LE(b, 16)))
        let ch = u32LE(b, 28) != 0 ? 2 : 1
        let pcm = V18Codecs.decodeADPCMIMAHighNibble(Data(b[32...]), channels: ch)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func decodeDERF(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 12, String(decoding: b[0..<4], as: UTF8.self) == "DERF" else {
            throw FFmpegError.mediaFailure("Invalid DERF magic")
        }
        let ch = max(1, Int(u32LE(b, 4)))
        let pcm = V12CodecsAndFormats.decodeDerfDPCM(Data(b[12...]))
        return .init(samples: pcm, sampleRate: 22_050, channels: ch)
    }

    public static func decodeWADY(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 48, String(decoding: b[0..<4], as: UTF8.self) == "WADY" else {
            throw FFmpegError.mediaFailure("Invalid WADY magic")
        }
        let ch = max(1, Int(u16LE(b, 6)))
        let sr = max(8000, Int(u32LE(b, 8)))
        let pcm = V19AudioCodecs.decodeWadyDPCM(Data(b[48...]))
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func decodeSOL(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 16 else { throw FFmpegError.mediaFailure("Truncated SOL file") }
        let hasSOL = (b[2] == 0x53 && b[3] == 0x4F && b[4] == 0x4C) || (b[0] == 0x53 && b[1] == 0x4F && b[2] == 0x4C)
        guard hasSOL else { throw FFmpegError.mediaFailure("Invalid SOL magic") }
        let sr = max(8000, Int(u16LE(b, 6)))
        let pcm = V09Codecs.decodeSolDPCM(Data(b[12...])).map { Int16((Int($0) - 128) << 8) }
        return .init(samples: pcm, sampleRate: sr, channels: 1)
    }

    public static func decodeWVE(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 32, String(decoding: b[0..<15], as: UTF8.self) == "ALawSoundFile**" else {
            throw FFmpegError.mediaFailure("Invalid Psion WVE header")
        }
        let pcm = b[32...].map { PureSwiftAudioCodecs.decodeALawSample($0) }
        return .init(samples: pcm, sampleRate: 8000, channels: 1)
    }

    public static func decodeXA(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 24, b[0] == 0x58, b[1] == 0x41 else {
            throw FFmpegError.mediaFailure("Invalid Maxis XA header")
        }
        let ch = max(1, Int(u16LE(b, 10)))
        let sr = max(8000, Int(u32LE(b, 12)))
        let pcm = V19AudioCodecs.decodeADPCMEA(Data(b[24...]), channels: ch)
        return .init(samples: pcm, sampleRate: sr, channels: ch)
    }

    public static func decodeSBGScript(_ text: String, durationSeconds: Double = 0.25) throws -> V17RawESAndAudioContainers.DecodedAudio {
        var freqs: [(Double, Double)] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            for tok in line.split(separator: " ") {
                let s = String(tok)
                if let slash = s.firstIndex(of: "/"),
                    let baseF = Double(s[..<slash].split(separator: "+").first ?? ""),
                    let amp = Double(s[s.index(after: slash)...])
                {
                    freqs.append((baseF, min(1.0, amp / 100.0)))
                }
            }
        }
        if freqs.isEmpty { freqs = [(200.0, 0.4), (204.0, 0.4)] }
        let sr = 44_100
        let count = max(256, Int((durationSeconds * Double(sr)).rounded()))
        let pcm = V19AudioCodecs.synthesizeWaveSynth(frequenciesHz: freqs, sampleRate: sr, frameCount: count)
        return .init(samples: pcm, sampleRate: sr, channels: 1)
    }

    public static func decodeSDS(_ data: Data) throws -> V17RawESAndAudioContainers.DecodedAudio {
        let b = [UInt8](data)
        guard b.count >= 21, b[0] == 0xF0, b[1] == 0x7E, b[3] == 0x01 else {
            throw FFmpegError.mediaFailure("Invalid MIDI SDS SysEx header")
        }
        let periodNs = Int(b[7]) | (Int(b[8]) << 7) | (Int(b[9]) << 14)
        let sr = periodNs > 0 ? max(8000, min(96_000, 1_000_000_000 / periodNs)) : 44_100
        var pcm: [Int16] = []
        var off = 21
        while off + 127 <= b.count {
            if b[off] == 0xF0 && b[off + 1] == 0x7E && b[off + 3] == 0x02 {
                var i = off + 5
                while i + 2 < off + 125 {
                    let s14 = (Int(b[i] & 0x7F) << 7) | Int(b[i + 1] & 0x7F)
                    pcm.append(Int16((s14 - 8192) << 2))
                    i += 2
                }
                off += 127
            } else {
                off += 1
            }
        }
        return .init(samples: pcm, sampleRate: sr, channels: 1)
    }


    public static let nutFileID = Data("nut/multimedia container\0".utf8)
    public static let nutMainStartCode: UInt64 = 0x7A56_1F5F_04AD_0000 | 0x4E4D
    public static let nutStreamStartCode: UInt64 = 0x1140_5BF2_F9DB_0000 | 0x4E53

    private static func appendNUTVLC(_ d: inout Data, _ val: UInt64) {
        var bytes: [UInt8] = [UInt8(val & 0x7F)]
        var v = val >> 7
        while v > 0 {
            bytes.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        for b in bytes.reversed() { d.append(b) }
    }

    private static func readNUTVLC(_ b: [UInt8], _ off: inout Int) -> UInt64 {
        var val: UInt64 = 0
        while off < b.count {
            let byte = b[off]; off += 1
            val = (val << 7) | UInt64(byte & 0x7F)
            if (byte & 0x80) == 0 { break }
        }
        return val
    }

    public static func encodeNUT(packets: [Data], codecFourCC: String = "raw ") -> Data {
        var out = Data()
        out.append(nutFileID)
        var mainBody = Data()
        appendNUTVLC(&mainBody, 3)
        appendNUTVLC(&mainBody, 1)
        appendNUTVLC(&mainBody, 32_768)
        appendNUTVLC(&mainBody, 1)
        appendNUTVLC(&mainBody, 1)
        appendNUTVLC(&mainBody, 25)
        V18FormatsAndContainers.appendBE(&out, nutMainStartCode)
        appendNUTVLC(&out, UInt64(mainBody.count))
        out.append(mainBody)
        var stBody = Data()
        appendNUTVLC(&stBody, 0)
        appendNUTVLC(&stBody, 0)
        let fourccBytes = Array(codecFourCC.utf8.prefix(4))
        appendNUTVLC(&stBody, UInt64(fourccBytes.count))
        stBody.append(contentsOf: fourccBytes)
        V18FormatsAndContainers.appendBE(&out, nutStreamStartCode)
        appendNUTVLC(&out, UInt64(stBody.count))
        out.append(stBody)
        for p in packets {
            out.append(0x01)
            appendNUTVLC(&out, UInt64(p.count))
            out.append(p)
        }
        return out
    }

    public static func demuxNUT(_ data: Data) throws -> [Data] {
        let b = [UInt8](data)
        guard b.count >= nutFileID.count, Data(b[0..<nutFileID.count]) == nutFileID else {
            throw FFmpegError.mediaFailure("Invalid NUT file_id_string")
        }
        var off = nutFileID.count
        var packets: [Data] = []
        while off < b.count {
            if off + 8 <= b.count {
                let sc = V18FormatsAndContainers.u64BE(b, off)
                if sc == nutMainStartCode || sc == nutStreamStartCode {
                    off += 8
                    let sz = Int(readNUTVLC(b, &off))
                    off += sz
                    continue
                }
            }
            let fc = b[off]; off += 1
            if fc == 0x01 {
                let sz = Int(readNUTVLC(b, &off))
                guard off + sz <= b.count else { break }
                packets.append(Data(b[off..<(off + sz)]))
                off += sz
            } else {
                break
            }
        }
        return packets
    }


    public static func encodeSWF(width: Int, height: Int, fps: Int = 25, avm2: Bool = false, payloadTags: [(code: UInt16, data: Data)] = []) -> Data {
        var body = Data()
        let wTwips = min(16_383, width * 20)
        let hTwips = min(16_383, height * 20)
        var bitBuf: UInt64 = 0; var bitCnt = 0
        func put(_ v: UInt64, _ n: Int) {
            bitBuf = (bitBuf << n) | (v & ((UInt64(1) << n) - 1))
            bitCnt += n
            while bitCnt >= 8 { bitCnt -= 8; body.append(UInt8((bitBuf >> bitCnt) & 0xFF)) }
        }
        put(15, 5); put(0, 15); put(UInt64(wTwips), 15); put(0, 15); put(UInt64(hTwips), 15)
        if bitCnt > 0 { body.append(UInt8((bitBuf << (8 - bitCnt)) & 0xFF)) }
        V18FormatsAndContainers.appendLE(&body, UInt16(fps << 8))
        V18FormatsAndContainers.appendLE(&body, UInt16(max(1, payloadTags.count)))
        if avm2 {
            V18FormatsAndContainers.appendLE(&body, UInt16((69 << 6) | 4))
            body.append(contentsOf: [0x08, 0x00, 0x00, 0x00])
        }
        for (code, d) in payloadTags {
            if d.count < 63 {
                V18FormatsAndContainers.appendLE(&body, UInt16((code << 6) | UInt16(d.count)))
            } else {
                V18FormatsAndContainers.appendLE(&body, UInt16((code << 6) | 0x3F))
                V18FormatsAndContainers.appendLE(&body, UInt32(d.count))
            }
            body.append(d)
        }
        V18FormatsAndContainers.appendLE(&body, UInt16(1 << 6))
        V18FormatsAndContainers.appendLE(&body, UInt16(0))
        var out = Data("FWS".utf8)
        out.append(avm2 ? 9 : 6)
        V18FormatsAndContainers.appendLE(&out, UInt32(8 + body.count))
        out.append(body)
        return out
    }

    public static func demuxSWF(_ data: Data) throws -> (version: Int, tags: [(code: UInt16, data: Data)]) {
        let b = [UInt8](data)
        guard b.count >= 12, b[0] == 0x46, b[1] == 0x57, b[2] == 0x53 else {
            throw FFmpegError.mediaFailure("Invalid uncompressed SWF FWS magic")
        }
        let ver = Int(b[3])
        let nbits = Int(b[8] >> 3)
        let rectBytes = (5 + nbits * 4 + 7) / 8
        var off = 8 + rectBytes + 4
        var tags: [(UInt16, Data)] = []
        while off + 2 <= b.count {
            let hdr = u16LE(b, off); off += 2
            let code = hdr >> 6
            var len = Int(hdr & 0x3F)
            if len == 0x3F {
                guard off + 4 <= b.count else { break }
                len = Int(u32LE(b, off)); off += 4
            }
            guard off + len <= b.count else { break }
            if code == 0 { break }
            tags.append((code, Data(b[off..<(off + len)])))
            off += len
        }
        return (ver, tags)
    }

    public static func encodeRealMedia(packets: [Data]) -> Data {
        var out = Data()
        out.append(contentsOf: ".RMF".utf8)
        V18FormatsAndContainers.appendBE(&out, UInt32(18))
        V18FormatsAndContainers.appendBE(&out, UInt16(0))
        V18FormatsAndContainers.appendBE(&out, UInt32(0))
        V18FormatsAndContainers.appendBE(&out, UInt32(2))
        var body = Data()
        V18FormatsAndContainers.appendBE(&body, UInt16(0))
        V18FormatsAndContainers.appendBE(&body, UInt32(packets.count))
        V18FormatsAndContainers.appendBE(&body, UInt32(0))
        for (idx, p) in packets.enumerated() {
            V18FormatsAndContainers.appendBE(&body, UInt16(0))
            V18FormatsAndContainers.appendBE(&body, UInt16(12 + p.count))
            V18FormatsAndContainers.appendBE(&body, UInt16(0))
            V18FormatsAndContainers.appendBE(&body, UInt32(idx * 40))
            body.append(contentsOf: [0x00, 0x02])
            body.append(p)
        }
        out.append(contentsOf: "DATA".utf8)
        V18FormatsAndContainers.appendBE(&out, UInt32(8 + body.count))
        out.append(body)
        return out
    }

    public static func demuxRealMedia(_ data: Data) throws -> [Data] {
        let b = [UInt8](data)
        guard b.count >= 18, String(decoding: b[0..<4], as: UTF8.self) == ".RMF" else {
            throw FFmpegError.mediaFailure("Invalid RealMedia .RMF magic")
        }
        var off = 0
        var packets: [Data] = []
        while off + 8 <= b.count {
            let tag = String(decoding: b[off..<(off + 4)], as: UTF8.self)
            let sz = Int(u32BE(b, off + 4))
            guard sz >= 8, off + sz <= b.count else { break }
            if tag == "DATA" && sz >= 18 {
                let nPkts = Int(u32BE(b, off + 10))
                var p = off + 18
                for _ in 0..<nPkts {
                    guard p + 12 <= off + sz else { break }
                    let pktLen = Int(u16BE(b, p + 2))
                    guard pktLen >= 12, p + pktLen <= off + sz else { break }
                    packets.append(Data(b[(p + 12)..<(p + pktLen)]))
                    p += pktLen
                }
            }
            off += sz
        }
        return packets
    }

    public static func encodeLOASFrames(_ payloads: [Data]) -> Data {
        var out = Data()
        for p in payloads {
            let len = min(8191, p.count)
            out.append(0x56)
            out.append(UInt8(0xE0 | ((len >> 8) & 0x1F)))
            out.append(UInt8(len & 0xFF))
            out.append(p.prefix(len))
        }
        return out
    }

    public static func decodeLOASFrames(_ data: Data) throws -> [Data] {
        let b = [UInt8](data)
        var out: [Data] = []
        var off = 0
        while off + 3 <= b.count {
            if b[off] == 0x56 && (b[off + 1] & 0xE0) == 0xE0 {
                let len = (Int(b[off + 1] & 0x1F) << 8) | Int(b[off + 2])
                guard off + 3 + len <= b.count else { break }
                out.append(Data(b[(off + 3)..<(off + 3 + len)]))
                off += 3 + len
            } else {
                off += 1
            }
        }
        guard !out.isEmpty else { throw FFmpegError.mediaFailure("No LOAS 0x2B7 sync frames found") }
        return out
    }

    public static func encodeGXF(mediaPackets: [Data]) -> Data {
        func appendGXFPacket(type: UInt8, body: Data, into d: inout Data) {
            let totalLen = 16 + body.count
            d.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x01, type])
            V18FormatsAndContainers.appendBE(&d, UInt32(totalLen))
            d.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0xE1, 0xE2])
            d.append(body)
        }
        var out = Data()
        appendGXFPacket(type: 0xBC, body: Data([0xE0, 0x00, 0x00, 0x00]), into: &out)
        for p in mediaPackets { appendGXFPacket(type: 0xBF, body: p, into: &out) }
        appendGXFPacket(type: 0xFB, body: Data(), into: &out)
        return out
    }

    public static func demuxGXF(_ data: Data) throws -> [Data] {
        let b = [UInt8](data)
        guard b.count >= 16, b[0] == 0, b[1] == 0, b[2] == 0, b[3] == 0, b[4] == 1 else {
            throw FFmpegError.mediaFailure("Invalid GXF packet leader")
        }
        var out: [Data] = []
        var off = 0
        while off + 16 <= b.count {
            guard b[off] == 0, b[off + 1] == 0, b[off + 2] == 0, b[off + 3] == 0, b[off + 4] == 1,
                b[off + 14] == 0xE1, b[off + 15] == 0xE2
            else { break }
            let type = b[off + 5]
            let len = Int(u32BE(b, off + 6))
            guard len >= 16, off + len <= b.count else { break }
            if type == 0xBF { out.append(Data(b[(off + 16)..<(off + len)])) }
            off += len
        }
        return out
    }

    public static let wtvRootGUID: [UInt8] = [
        0xB7, 0xD8, 0x00, 0x20, 0x37, 0x49, 0xDA, 0x11, 0xA6, 0x4E, 0x00, 0x07, 0xE9, 0x5E, 0xAD, 0x8D,
    ]
    public static let wtvDataGUID: [UInt8] = [
        0x95, 0xC3, 0xD2, 0xC2, 0x7E, 0x9A, 0xDA, 0x11, 0x8B, 0xF7, 0x00, 0x07, 0xE9, 0x5E, 0xAD, 0x8D,
    ]

    public static func encodeWTV(packets: [Data]) -> Data {
        var out = Data()
        out.append(contentsOf: wtvRootGUID)
        out.append(Data(count: 16))
        for p in packets {
            out.append(contentsOf: wtvDataGUID)
            V18FormatsAndContainers.appendLE(&out, UInt32(32 + p.count))
            V18FormatsAndContainers.appendLE(&out, UInt32(0))
            out.append(Data(count: 8))
            out.append(p)
        }
        return out
    }

    public static func demuxWTV(_ data: Data) throws -> [Data] {
        let b = [UInt8](data)
        guard b.count >= 32, Array(b[0..<16]) == wtvRootGUID else {
            throw FFmpegError.mediaFailure("Invalid WTV root GUID")
        }
        var out: [Data] = []
        var off = 32
        while off + 32 <= b.count {
            let guid = Array(b[off..<(off + 16)])
            let sz = Int(u32LE(b, off + 16))
            guard sz >= 32, off + sz <= b.count else { break }
            if guid == wtvDataGUID { out.append(Data(b[(off + 32)..<(off + sz)])) }
            off += sz
        }
        return out
    }

    public static func buildSDP(
        sessionName: String = "SwiftFFmpeg",
        address: String = "127.0.0.1",
        port: Int = 5004,
        mediaType: String = "video",
        payloadType: Int = 96,
        rtpmap: String = "H264/90000"
    ) -> String {
        [
            "v=0",
            "o=- 0 0 IN IP4 \(address)",
            "s=\(sessionName)",
            "c=IN IP4 \(address)",
            "t=0 0",
            "m=\(mediaType) \(port) RTP/AVP \(payloadType)",
            "a=rtpmap:\(payloadType) \(rtpmap)",
        ].joined(separator: "\r\n") + "\r\n"
    }

    public static func parseSDP(_ text: String) throws -> (sessionName: String, mediaLines: [(media: String, port: Int, payloadType: Int)]) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").map(String.init)
        guard lines.contains(where: { $0.hasPrefix("v=0") }) else {
            throw FFmpegError.mediaFailure("Invalid SDP: missing v=0")
        }
        var name = ""
        var media: [(String, Int, Int)] = []
        for l in lines {
            if l.hasPrefix("s=") { name = String(l.dropFirst(2)) }
            else if l.hasPrefix("m=") {
                let parts = l.dropFirst(2).split(separator: " ")
                if parts.count >= 4, let port = Int(parts[1]), let pt = Int(parts[3]) {
                    media.append((String(parts[0]), port, pt))
                }
            }
        }
        return (name, media)
    }

    public static func encodeSAPPacket(sdp: String, msgIDHash: UInt16 = 0x5346) -> Data {
        var out = Data([0x20, 0x00])
        V18FormatsAndContainers.appendBE(&out, msgIDHash)
        out.append(contentsOf: [127, 0, 0, 1])
        out.append(contentsOf: "application/sdp\0".utf8)
        out.append(contentsOf: sdp.utf8)
        return out
    }
}
