import Foundation
import Network
import Synchronization

/// Native `Network.framework` streaming transport supporting UDP, TCP, RTP (RFC 3550),
/// RTSP (RFC 2326) signaling/SDP parsing, and HTTP/HLS `.m3u8` playlist pulling.
public enum NetworkStreaming {
    public struct RTPPacket: Sendable, Equatable {
        public let version: UInt8
        public let payloadType: UInt8
        public let marker: Bool
        public let sequenceNumber: UInt16
        public let timestamp: UInt32
        public let ssrc: UInt32
        public let payload: Data

        public init(
            version: UInt8 = 2,
            payloadType: UInt8 = 33,  // MPEG-TS
            marker: Bool = false,
            sequenceNumber: UInt16,
            timestamp: UInt32,
            ssrc: UInt32,
            payload: Data
        ) {
            self.version = version
            self.payloadType = payloadType
            self.marker = marker
            self.sequenceNumber = sequenceNumber
            self.timestamp = timestamp
            self.ssrc = ssrc
            self.payload = payload
        }

        public func encode() -> Data {
            var out = Data(capacity: 12 + payload.count)
            out.append((version & 0x03) << 6)
            out.append((marker ? 0x80 : 0x00) | (payloadType & 0x7F))
            out.append(UInt8((sequenceNumber >> 8) & 0xFF))
            out.append(UInt8(sequenceNumber & 0xFF))
            out.append(UInt8((timestamp >> 24) & 0xFF))
            out.append(UInt8((timestamp >> 16) & 0xFF))
            out.append(UInt8((timestamp >> 8) & 0xFF))
            out.append(UInt8(timestamp & 0xFF))
            out.append(UInt8((ssrc >> 24) & 0xFF))
            out.append(UInt8((ssrc >> 16) & 0xFF))
            out.append(UInt8((ssrc >> 8) & 0xFF))
            out.append(UInt8(ssrc & 0xFF))
            out.append(payload)
            return out
        }

        public static func decode(_ data: Data) throws -> RTPPacket {
            let b = Array(data)
            guard b.count >= 12 else {
                throw FFmpegError.mediaFailure("RTP packet shorter than 12 bytes.")
            }
            let version = (b[0] >> 6) & 0x03
            let csrcCount = Int(b[0] & 0x0F)
            let hasExtension = (b[0] & 0x10) != 0
            let marker = (b[1] & 0x80) != 0
            let pt = b[1] & 0x7F
            let seq = (UInt16(b[2]) << 8) | UInt16(b[3])
            let ts = (UInt32(b[4]) << 24) | (UInt32(b[5]) << 16) | (UInt32(b[6]) << 8) | UInt32(b[7])
            let ssrc = (UInt32(b[8]) << 24) | (UInt32(b[9]) << 16) | (UInt32(b[10]) << 8) | UInt32(b[11])

            var headerLen = 12 + csrcCount * 4
            if hasExtension && headerLen + 4 <= b.count {
                let extWords = Int((UInt16(b[headerLen + 2]) << 8) | UInt16(b[headerLen + 3]))
                headerLen += 4 + extWords * 4
            }
            guard headerLen <= b.count else {
                throw FFmpegError.mediaFailure("Malformed RTP header length.")
            }
            return RTPPacket(
                version: version,
                payloadType: pt,
                marker: marker,
                sequenceNumber: seq,
                timestamp: ts,
                ssrc: ssrc,
                payload: Data(b[headerLen...])
            )
        }
    }

    public struct SDPTrack: Sendable, Equatable {
        public let mediaType: String
        public let port: Int
        public let payloadType: Int
        public let encodingName: String?
        public let clockRate: Int?
        public let controlURL: String?
    }

    public static func parseSDP(_ sdp: String) -> [SDPTrack] {
        var tracks: [SDPTrack] = []
        var curMedia: String?
        var curPort = 0
        var curPT = 0
        var curEnc: String?
        var curRate: Int?
        var curCtrl: String?

        func flush() {
            if let media = curMedia {
                tracks.append(
                    SDPTrack(
                        mediaType: media,
                        port: curPort,
                        payloadType: curPT,
                        encodingName: curEnc,
                        clockRate: curRate,
                        controlURL: curCtrl
                    )
                )
            }
        }

        for rawLine in sdp.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("m=") {
                flush()
                let parts = line.dropFirst(2).split(separator: " ").map(String.init)
                curMedia = parts.first
                curPort = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
                curPT = parts.count > 3 ? (Int(parts[3]) ?? 0) : 0
                curEnc = nil
                curRate = nil
                curCtrl = nil
            } else if line.hasPrefix("a=rtpmap:") {
                let body = line.dropFirst("a=rtpmap:".count)
                let parts = body.split(separator: " ", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    let codecParts = parts[1].split(separator: "/").map(String.init)
                    curEnc = codecParts.first
                    if codecParts.count > 1 { curRate = Int(codecParts[1]) }
                }
            } else if line.hasPrefix("a=control:") {
                curCtrl = String(line.dropFirst("a=control:".count))
            }
        }
        flush()
        return tracks
    }

    public static func buildRTSPRequest(
        method: String,
        url: String,
        cseq: Int,
        session: String? = nil,
        extraHeaders: [String: String] = [:]
    ) -> Data {
        var lines = [
            "\(method) \(url) RTSP/1.0",
            "CSeq: \(cseq)",
            "User-Agent: SwiftFFmpeg/0.5.0",
        ]
        if let session {
            lines.append("Session: \(session)")
        }
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k): \(v)")
        }
        lines.append("")
        lines.append("")
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    public static func parseHLSPlaylist(_ text: String, baseURL: URL) -> [URL] {
        var urls: [URL] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                urls.append(resolved)
            }
        }
        return urls
    }

    /// Sends a payload over UDP or TCP using Apple's `Network.framework`.
    public static func sendDatagram(
        host: String,
        port: UInt16,
        useTCP: Bool,
        payload: Data
    ) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw FFmpegError.invalidArguments("Invalid network port \(port)")
        }
        let params: NWParameters = useTCP ? .tcp : .udp
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let queue = DispatchQueue(label: "swift-ffmpeg.network")

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            let resumed = Mutex<Bool>(false)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(
                        content: payload,
                        completion: .contentProcessed { sendErr in
                            let shouldResume = resumed.withLock { flag -> Bool in
                                if flag { return false }
                                flag = true
                                return true
                            }
                            conn.cancel()
                            if shouldResume {
                                if let sendErr {
                                    cont.resume(throwing: sendErr)
                                } else {
                                    cont.resume()
                                }
                            }
                        }
                    )
                case .failed(let err):
                    let shouldResume = resumed.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    conn.cancel()
                    if shouldResume { cont.resume(throwing: err) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }
}
