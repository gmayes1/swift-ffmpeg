import CryptoKit
import Darwin
import Foundation
import Network
import Synchronization

/// Pure-Swift + Darwin/Network.framework implementations of:
/// - `dtls://` (RFC 6347 DTLS 1.2 over Apple Network.framework + wire record codec + RFC 5764 `use_srtp`)
/// - `udplite://` (RFC 3828 UDP-Lite partial checksum coverage codec & datagram socket transport)
/// - `mmsh://` (Microsoft Media Server over HTTP / MS-WMSP `$H`/`$D`/`$E` ASF chunked demuxer)
/// - `mmst://` (Microsoft Media Server over TCP / MS-MMSP binary command handshake & ASF packet demuxer)
/// - `shared:` (FFmpeg 9.1 block-granularity CRC32-verified shared disk cache protocol)
public enum V15StreamingAndCacheProtocols {

    // MARK: - 1. `dtls://` RFC 6347 DTLS 1.2 Record Codec & Network.framework Transport

    public struct DTLSRecord: Sendable, Equatable {
        public static let version12: UInt16 = 0xFEFD
        public static let contentTypeChangeCipherSpec: UInt8 = 20
        public static let contentTypeAlert: UInt8 = 21
        public static let contentTypeHandshake: UInt8 = 22
        public static let contentTypeApplicationData: UInt8 = 23

        public let contentType: UInt8
        public let version: UInt16
        public let epoch: UInt16
        public let sequenceNumber: UInt64  // 48-bit
        public let fragment: Data

        public init(
            contentType: UInt8,
            version: UInt16 = DTLSRecord.version12,
            epoch: UInt16 = 0,
            sequenceNumber: UInt64 = 0,
            fragment: Data
        ) {
            self.contentType = contentType
            self.version = version
            self.epoch = epoch
            self.sequenceNumber = sequenceNumber & 0x0000_FFFF_FFFF_FFFF
            self.fragment = fragment
        }

        public func encode() -> Data {
            var out = Data(capacity: 13 + fragment.count)
            out.append(contentType)
            out.append(UInt8((version >> 8) & 0xFF))
            out.append(UInt8(version & 0xFF))
            out.append(UInt8((epoch >> 8) & 0xFF))
            out.append(UInt8(epoch & 0xFF))
            for shift in stride(from: 40, through: 0, by: -8) {
                out.append(UInt8((sequenceNumber >> shift) & 0xFF))
            }
            let len = UInt16(min(fragment.count, Int(UInt16.max)))
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
            out.append(fragment.prefix(Int(len)))
            return out
        }

        public static func decode(_ data: Data) throws -> DTLSRecord {
            let b = Array(data)
            guard b.count >= 13 else {
                throw FFmpegError.mediaFailure("DTLS record shorter than 13-byte RFC 6347 header")
            }
            let contentType = b[0]
            let version = (UInt16(b[1]) << 8) | UInt16(b[2])
            let epoch = (UInt16(b[3]) << 8) | UInt16(b[4])
            var seq: UInt64 = 0
            for i in 5..<11 { seq = (seq << 8) | UInt64(b[i]) }
            let len = Int((UInt16(b[11]) << 8) | UInt16(b[12]))
            guard b.count >= 13 + len else {
                throw FFmpegError.mediaFailure("Truncated DTLS record fragment (expected \(len), got \(b.count - 13))")
            }
            return DTLSRecord(
                contentType: contentType,
                version: version,
                epoch: epoch,
                sequenceNumber: seq,
                fragment: Data(b[13..<(13 + len)])
            )
        }
    }

    /// Encodes an RFC 5764 DTLS `use_srtp` extension (`0x000E`) for SRTP protection profiles.
    public static func encodeDTLSUseSRTPExtension(profiles: [UInt16] = [0x0001]) -> Data {
        let profilesByteLen = UInt16(profiles.count * 2)
        let extLen = UInt16(2 + Int(profilesByteLen) + 1)  // 2B list len + profiles + 1B empty MKI len
        var out = Data()
        out.append(contentsOf: [0x00, 0x0E])  // extension_type = use_srtp (14)
        out.append(UInt8((extLen >> 8) & 0xFF))
        out.append(UInt8(extLen & 0xFF))
        out.append(UInt8((profilesByteLen >> 8) & 0xFF))
        out.append(UInt8(profilesByteLen & 0xFF))
        for p in profiles {
            out.append(UInt8((p >> 8) & 0xFF))
            out.append(UInt8(p & 0xFF))
        }
        out.append(0x00)  // empty srtp_mki
        return out
    }

    public static func makeDTLSParameters(allowInsecure: Bool = false, mtu: Int? = nil) -> NWParameters {
        let dtls = NWProtocolTLS.Options()
        if allowInsecure {
            sec_protocol_options_set_verify_block(
                dtls.securityProtocolOptions,
                { _, _, complete in complete(true) },
                DispatchQueue.global(qos: .utility)
            )
        }
        let udp = NWProtocolUDP.Options()
        return NWParameters(dtls: dtls, udp: udp)
    }

    public static func runDTLSExchange(
        host: String,
        port: UInt16,
        sendData: Data?,
        readResponse: Bool,
        allowInsecure: Bool = false,
        mtu: Int? = nil
    ) async throws -> Data {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw FFmpegError.invalidArguments("Invalid DTLS port \(port)")
        }
        let params = makeDTLSParameters(allowInsecure: allowInsecure, mtu: mtu)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let queue = DispatchQueue(label: "swift-ffmpeg.dtls.\(UUID().uuidString)")

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = Mutex(false)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let go = resumed.withLock { f -> Bool in
                        if f { return false }
                        f = true
                        return true
                    }
                    if go { cont.resume() }
                case .failed(let err):
                    let go = resumed.withLock { f -> Bool in
                        if f { return false }
                        f = true
                        return true
                    }
                    if go { cont.resume(throwing: err) }
                case .cancelled:
                    let go = resumed.withLock { f -> Bool in
                        if f { return false }
                        f = true
                        return true
                    }
                    if go { cont.resume(throwing: FFmpegError.mediaFailure("DTLS connection cancelled")) }
                default: break
                }
            }
            conn.start(queue: queue)
        }
        defer { conn.cancel() }

        if let sendData, !sendData.isEmpty {
            let chunkSize = max(256, min(mtu ?? 1200, 1400))
            var offset = 0
            while offset < sendData.count {
                let end = min(sendData.count, offset + chunkSize)
                let slice = sendData.subdata(in: offset..<end)
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    conn.send(
                        content: slice,
                        completion: .contentProcessed { err in
                            if let err { cont.resume(throwing: err) } else { cont.resume() }
                        })
                }
                offset = end
            }
        }

        guard readResponse else { return Data() }
        var out = Data()
        while true {
            let (chunk, isComplete) = try await withCheckedThrowingContinuation {
                (cont: CheckedContinuation<(Data?, Bool), Error>) in
                conn.receiveMessage { data, _, complete, err in
                    if let err { cont.resume(throwing: err) } else { cont.resume(returning: (data, complete)) }
                }
            }
            if let chunk, !chunk.isEmpty { out.append(chunk) }
            if isComplete || chunk == nil || chunk?.isEmpty == true { break }
        }
        return out
    }

    public static func readDTLS(uri: String) async throws -> Data {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "dtls", defaultPort: 4433)
        let insecure =
            parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
            || parsed.query["tls_verify"] == "0"
        let mtu = parsed.query["mtu"].flatMap(Int.init)
        return try await runDTLSExchange(
            host: parsed.host, port: parsed.port, sendData: nil, readResponse: true,
            allowInsecure: insecure, mtu: mtu)
    }

    public static func writeDTLS(uri: String, data: Data) async throws {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "dtls", defaultPort: 4433)
        let insecure =
            parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
            || parsed.query["tls_verify"] == "0"
        let mtu = parsed.query["mtu"].flatMap(Int.init)
        _ = try await runDTLSExchange(
            host: parsed.host, port: parsed.port, sendData: data, readResponse: false,
            allowInsecure: insecure, mtu: mtu)
    }

    // MARK: - 2. `udplite://` RFC 3828 Partial-Checksum Codec & Datagram Transport

    public static let ipprotoUDPLite: Int32 = 136
    public static let udpliteSendCSCov: Int32 = 10
    public static let udpliteRecvCSCov: Int32 = 11

    /// Computes the RFC 3828 §3.1 1's-complement UDP-Lite checksum over the IPv4 pseudo-header
    /// (protocol = 136, length = full UDP-Lite packet length) and the covered prefix `[0..<effectiveCoverage]`.
    public static func computeUDPLiteChecksum(
        srcIPv4: [UInt8],
        dstIPv4: [UInt8],
        udpLitePacket: Data,
        coverage: UInt16
    ) throws -> UInt16 {
        guard srcIPv4.count == 4, dstIPv4.count == 4, udpLitePacket.count >= 8 else {
            throw FFmpegError.invalidArguments("Invalid IPv4 addresses or UDP-Lite packet length")
        }
        let totalLen = udpLitePacket.count
        let effCov: Int = (coverage == 0) ? totalLen : Int(coverage)
        guard effCov >= 8 && effCov <= totalLen else {
            throw FFmpegError.invalidArguments(
                "RFC 3828 invalid UDP-Lite checksum coverage \(coverage) for \(totalLen)B")
        }

        var sum: UInt32 = 0
        func add16(_ hi: UInt8, _ lo: UInt8) {
            sum += (UInt32(hi) << 8) | UInt32(lo)
        }

        // IPv4 pseudo-header: src(4) + dst(4) + zero(1) + proto(136) + totalLen(2)
        add16(srcIPv4[0], srcIPv4[1])
        add16(srcIPv4[2], srcIPv4[3])
        add16(dstIPv4[0], dstIPv4[1])
        add16(dstIPv4[2], dstIPv4[3])
        add16(0, UInt8(ipprotoUDPLite))
        sum += UInt32(totalLen & 0xFFFF)

        let bytes = Array(udpLitePacket)
        var i = 0
        while i < effCov {
            // Skip checksum field at bytes 6..7 during computation
            let b0: UInt8 = (i == 6 || i == 7) ? 0 : bytes[i]
            let b1: UInt8
            if i + 1 < effCov {
                b1 = (i + 1 == 6 || i + 1 == 7) ? 0 : bytes[i + 1]
            } else {
                b1 = 0
            }
            add16(b0, b1)
            i += 2
        }

        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        let result = ~UInt16(sum & 0xFFFF)
        return result == 0 ? 0xFFFF : result
    }

    /// Encodes a complete RFC 3828 UDP-Lite packet (8-byte header with valid partial checksum + payload).
    public static func encodeUDPLitePacket(
        srcIPv4: [UInt8],
        dstIPv4: [UInt8],
        srcPort: UInt16,
        dstPort: UInt16,
        coverage: UInt16,
        payload: Data
    ) throws -> Data {
        var packet = FFmpegProtocols.buildUDPLiteHeader(
            srcPort: srcPort, dstPort: dstPort, checksumCoverage: coverage)
        packet.append(payload)
        let csum = try computeUDPLiteChecksum(
            srcIPv4: srcIPv4, dstIPv4: dstIPv4, udpLitePacket: packet, coverage: coverage)
        packet[6] = UInt8((csum >> 8) & 0xFF)
        packet[7] = UInt8(csum & 0xFF)
        return packet
    }

    /// Verifies an RFC 3828 UDP-Lite packet's partial checksum and returns its header fields + payload.
    public static func verifyUDPLitePacket(
        srcIPv4: [UInt8],
        dstIPv4: [UInt8],
        packet: Data
    ) throws -> (srcPort: UInt16, dstPort: UInt16, coverage: UInt16, payload: Data) {
        guard packet.count >= 8 else {
            throw FFmpegError.mediaFailure("UDP-Lite packet shorter than 8-byte header")
        }
        let srcPort = (UInt16(packet[0]) << 8) | UInt16(packet[1])
        let dstPort = (UInt16(packet[2]) << 8) | UInt16(packet[3])
        let coverage = (UInt16(packet[4]) << 8) | UInt16(packet[5])
        let storedCsum = (UInt16(packet[6]) << 8) | UInt16(packet[7])
        let expected = try computeUDPLiteChecksum(
            srcIPv4: srcIPv4, dstIPv4: dstIPv4, udpLitePacket: packet, coverage: coverage)
        guard storedCsum == expected else {
            throw FFmpegError.mediaFailure(
                "UDP-Lite checksum mismatch (got 0x\(String(storedCsum, radix: 16)), expected 0x\(String(expected, radix: 16)))"
            )
        }
        return (srcPort, dstPort, coverage, Data(packet.dropFirst(8)))
    }

    private static func openUDPLiteSocket(family: Int32, coverage: Int32, isOutput: Bool) throws -> Int32 {
        // Attempt native IPPROTO_UDPLITE (136) first; gracefully fall back to SOCK_DGRAM UDP on Darwin XNU
        var fd = Darwin.socket(family, SOCK_DGRAM, ipprotoUDPLite)
        if fd >= 0 {
            if coverage >= 8 {
                var cov = coverage
                let opt = isOutput ? udpliteSendCSCov : udpliteRecvCSCov
                _ = setsockopt(fd, ipprotoUDPLite, opt, &cov, socklen_t(MemoryLayout<Int32>.size))
            }
            return fd
        }
        fd = Darwin.socket(family, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            throw FFmpegError.mediaFailure("udplite socket creation failed (errno \(errno))")
        }
        return fd
    }

    public static func writeUDPLite(uri: String, data: Data) throws {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "udplite", defaultPort: 5004)
        let coverage = Int32(parsed.query["udplite_coverage"].flatMap(Int.init) ?? 0)
        let pktSize = max(1, min(65_507, parsed.query["pkt_size"].flatMap(Int.init) ?? 1472))

        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(parsed.host, String(parsed.port), &hints, &res) == 0, let ai = res else {
            throw FFmpegError.mediaFailure("Failed to resolve udplite destination \(parsed.host):\(parsed.port)")
        }
        defer { freeaddrinfo(ai) }

        let fd = try openUDPLiteSocket(family: ai.pointee.ai_family, coverage: coverage, isOutput: true)
        defer { Darwin.close(fd) }

        if let ttl = parsed.query["ttl"].flatMap(Int32.init) {
            var v = ttl
            _ = setsockopt(fd, IPPROTO_IP, IP_TTL, &v, socklen_t(MemoryLayout<Int32>.size))
        }

        var offset = 0
        while offset < data.count || (data.isEmpty && offset == 0) {
            let end = min(data.count, offset + pktSize)
            let chunk = data.subdata(in: offset..<end)
            let sent = chunk.withUnsafeBytes { raw in
                Darwin.sendto(fd, raw.baseAddress, raw.count, 0, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
            }
            guard sent == chunk.count else {
                throw FFmpegError.mediaFailure("udplite sendto failed (errno \(errno))")
            }
            offset = end
            if data.isEmpty { break }
        }
    }

    public static func readUDPLite(uri: String) throws -> Data {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "udplite", defaultPort: 5004)
        let coverage = Int32(parsed.query["udplite_coverage"].flatMap(Int.init) ?? 0)
        let timeoutUs = parsed.query["timeout"].flatMap(Int.init) ?? 1_500_000
        let bindPort =
            parsed.query["localport"].flatMap(UInt16.init)
            ?? parsed.query["local_port"].flatMap(UInt16.init)
            ?? parsed.port

        let fd = try openUDPLiteSocket(family: AF_INET, coverage: coverage, isOutput: false)
        defer { Darwin.close(fd) }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: max(0, timeoutUs / 1_000_000), tv_usec: Int32(max(10_000, timeoutUs % 1_000_000)))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = bindPort.bigEndian
        let bindHost = parsed.query["localaddr"] ?? parsed.host
        if bindHost == "0.0.0.0" || bindHost == "*" {
            addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        } else {
            _ = inet_pton(AF_INET, bindHost, &addr.sin_addr)
        }
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0 else {
            throw FFmpegError.mediaFailure("udplite bind failed on \(bindHost):\(bindPort) (errno \(errno))")
        }

        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = buf.withUnsafeMutableBytes { raw in
                Darwin.recv(fd, raw.baseAddress, raw.count, 0)
            }
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    // MARK: - 3. `mmsh://` Microsoft Media Server over HTTP (MS-WMSP)

    public static let asfHeaderObjectGUID: [UInt8] = [
        0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
    ]
    public static let asfDataObjectGUID: [UInt8] = [
        0x36, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
    ]

    public enum MMSHChunkType: UInt16, Sendable {
        case asfHeader = 0x4824  // "$H"
        case asfData = 0x4424  // "$D"
        case endOfStream = 0x4524  // "$E"
        case streamChange = 0x4324  // "$C"
        case metadata = 0x4D24  // "$M"
    }

    /// Encodes a 12-byte MS-WMSP chunk header + payload (`$H`, `$D`, `$E`, `$C`, `$M`).
    public static func encodeMMSHChunk(type: MMSHChunkType, sequence: UInt32, payload: Data) -> Data {
        let chunkLen = UInt16(8 + payload.count)
        var out = Data(capacity: 12 + payload.count)
        var tLE = type.rawValue.littleEndian
        var lenLE = chunkLen.littleEndian
        var seqLE = sequence.littleEndian
        var flagsLE = UInt16(0).littleEndian
        withUnsafeBytes(of: &tLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &seqLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &flagsLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    /// Wraps an ASF Header Object and an array of ASF Data Packets into a valid ASF container byte stream.
    public static func assembleASFContainer(headerObject: Data, dataPackets: [Data]) -> Data {
        var out = Data(headerObject)
        if !dataPackets.isEmpty {
            let totalDataBytes = dataPackets.reduce(0) { $0 + $1.count }
            // Check if headerObject already contains the 50-byte ASF Data Object header
            let dataGUID = Data(asfDataObjectGUID)
            if headerObject.range(of: dataGUID) == nil {
                var dataHdr = Data(capacity: 50)
                dataHdr.append(dataGUID)
                var objSize = UInt64(50 + totalDataBytes).littleEndian
                withUnsafeBytes(of: &objSize) { dataHdr.append(contentsOf: $0) }
                dataHdr.append(Data(repeating: 0, count: 16))  // File ID GUID
                var pktCount = UInt64(dataPackets.count).littleEndian
                withUnsafeBytes(of: &pktCount) { dataHdr.append(contentsOf: $0) }
                dataHdr.append(contentsOf: [0x01, 0x01])  // Reserved
                out.append(dataHdr)
            }
            for pkt in dataPackets {
                out.append(pkt)
            }
        }
        return out
    }

    /// Parses an MS-WMSP chunk stream (`$H`, `$D`, `$E`, `$C`, `$M`) into reassembled ASF bytes.
    public static func parseMMSHChunks(_ body: Data) throws -> (header: Data, dataPackets: [Data], ended: Bool) {
        let bytes = Array(body)
        var pos = 0
        var asfHeader = Data()
        var packets: [Data] = []
        var ended = false

        while pos + 12 <= bytes.count {
            let typeVal = UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
            let chunkLen = Int(UInt16(bytes[pos + 2]) | (UInt16(bytes[pos + 3]) << 8))
            guard chunkLen >= 8 else { break }
            let payloadLen = chunkLen - 8
            let payloadStart = pos + 12
            let payloadEnd = payloadStart + payloadLen
            guard payloadEnd <= bytes.count else { break }
            let payload = Data(bytes[payloadStart..<payloadEnd])

            switch MMSHChunkType(rawValue: typeVal) {
            case .asfHeader:
                asfHeader.append(payload)
            case .asfData:
                packets.append(payload)
            case .endOfStream:
                ended = true
            case .streamChange, .metadata:
                break
            case nil:
                break
            }
            pos = payloadEnd
            if ended { break }
        }
        return (asfHeader, packets, ended)
    }

    /// Executes an MS-WMSP (`mmsh://`) HTTP read over an already-connected socket descriptor.
    public static func runMMSHRead(fd: Int32, host: String, port: UInt16, path: String) throws -> Data {
        let hostHeader = port == 80 ? host : "\(host):\(port)"
        let req = FFmpegProtocols.buildMMSHRequest(path: path, host: hostHeader)
        try V15HTTPAndGopherProtocols.writeAllFD(fd, data: req)

        let rawResp = try V15HTTPAndGopherProtocols.readAllFD(fd)
        let sep = Data("\r\n\r\n".utf8)
        guard let range = rawResp.range(of: sep) else {
            throw FFmpegError.mediaFailure("Malformed MMSH HTTP response")
        }
        let (code, line) = try V15HTTPAndGopherProtocols.parseHTTPStatusCode(rawResp[..<range.upperBound])
        guard (200...299).contains(code) else {
            throw FFmpegError.mediaFailure("MMSH server rejected request: \(line)")
        }

        let body = Data(rawResp[range.upperBound...])
        let parsed = try parseMMSHChunks(body)
        if !parsed.header.isEmpty || !parsed.dataPackets.isEmpty {
            return assembleASFContainer(headerObject: parsed.header, dataPackets: parsed.dataPackets)
        }
        return body
    }

    public static func readMMSH(uri: String) throws -> Data {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "mmsh", defaultPort: 80)
        let fd = try V15HTTPAndGopherProtocols.connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }
        return try runMMSHRead(fd: fd, host: parsed.host, port: parsed.port, path: parsed.path)
    }

    // MARK: - 4. `mmst://` Microsoft Media Server over TCP (MS-MMSP, Port 1755)

    public static let mmstCommandMagic: UInt32 = 0xB00B_FACE
    public static let mmstCmdClientConnect: UInt32 = 0x0003_0001
    public static let mmstCmdClientTransport: UInt32 = 0x0003_0002
    public static let mmstCmdClientOpenFile: UInt32 = 0x0003_0005
    public static let mmstCmdClientStartPlay: UInt32 = 0x0003_0007
    public static let mmstCmdClientReadHeader: UInt32 = 0x0003_0015
    public static let mmstCmdClientPingReply: UInt32 = 0x0003_001B
    public static let mmstCmdClientStreamSelect: UInt32 = 0x0003_0033

    public static let mmstSrvConnectResp: UInt32 = 0x0004_0001
    public static let mmstSrvTransportResp: UInt32 = 0x0004_0002
    public static let mmstSrvOpenFileResp: UInt32 = 0x0004_0006
    public static let mmstSrvHeaderReady: UInt32 = 0x0004_0011
    public static let mmstSrvPing: UInt32 = 0x0004_001B
    public static let mmstSrvEOS: UInt32 = 0x0004_001E

    private static func utf16LEBytes(_ s: String) -> Data {
        var out = Data(capacity: (s.utf16.count + 1) * 2)
        for u in s.utf16 {
            out.append(UInt8(u & 0xFF))
            out.append(UInt8((u >> 8) & 0xFF))
        }
        out.append(contentsOf: [0, 0])
        return out
    }

    private static func appendLE32(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    /// Builds an MS-MMSP binary command packet (`0xB00BFACE` + `"MMS "` + 8-byte aligned payload).
    public static func buildMMSTCommand(mid: UInt32, sequence: UInt32, body: Data = Data()) -> Data {
        // Inner payload starts at byte 16: len8(4) + seq(4) + ts(8) + len8_2(4) + mid(4) + body
        let unpaddedAfter16 = 4 + 4 + 8 + 4 + 4 + body.count
        let paddedAfter16 = (unpaddedAfter16 + 7) & ~7
        let lenIn8ByteUnits = UInt32((paddedAfter16 - 4) / 8)  // units after byte 20? In MS-MMSP: (msgLen - 8) / 8
        let msgLen = UInt32(paddedAfter16)

        var out = Data(capacity: 16 + paddedAfter16)
        appendLE32(&out, 0x0000_0001)
        appendLE32(&out, mmstCommandMagic)
        appendLE32(&out, msgLen)
        out.append(Data("MMS ".utf8))
        appendLE32(&out, lenIn8ByteUnits)
        appendLE32(&out, sequence)
        out.append(Data(repeating: 0, count: 8))  // timestamp
        appendLE32(&out, lenIn8ByteUnits)
        appendLE32(&out, mid)
        out.append(body)
        if paddedAfter16 > unpaddedAfter16 {
            out.append(Data(repeating: 0, count: paddedAfter16 - unpaddedAfter16))
        }
        return out
    }

    /// Encodes an MS-MMSP media/header packet with 8-byte pre-header (`locationID`, `packetType`, `flags`, `packetLen`).
    public static func encodeMMSTMediaPacket(
        locationID: UInt32,
        packetType: UInt8,
        flags: UInt8 = 0,
        payload: Data
    ) -> Data {
        let totalLen = UInt16(8 + payload.count)
        var out = Data(capacity: Int(totalLen))
        appendLE32(&out, locationID)
        out.append(packetType)
        out.append(flags)
        out.append(UInt8(totalLen & 0xFF))
        out.append(UInt8((totalLen >> 8) & 0xFF))
        out.append(payload)
        return out
    }

    private static func readExactFD(_ fd: Int32, count: Int) throws -> Data {
        var out = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let n = out.withUnsafeMutableBytes { raw -> Int in
                Darwin.recv(fd, raw.baseAddress!.advanced(by: offset), count - offset, 0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw FFmpegError.mediaFailure("MMST socket read failed (errno \(errno))")
            }
            if n == 0 {
                throw FFmpegError.mediaFailure("MMST peer closed connection")
            }
            offset += n
        }
        return Data(out)
    }

    public enum MMSTServerPacket: Sendable {
        case command(mid: UInt32, body: Data)
        case asfHeader(Data)
        case asfData(Data)
    }

    public static func readNextMMSTPacket(fd: Int32) throws -> MMSTServerPacket {
        let hdr8 = Array(try readExactFD(fd, count: 8))
        let magic = readLE32(hdr8, 4)
        if magic == mmstCommandMagic {
            let next8 = Array(try readExactFD(fd, count: 8))
            let msgLen = Int(readLE32(next8, 0))
            guard msgLen >= 24 && msgLen <= 1_048_576 else {
                throw FFmpegError.mediaFailure("Invalid MMST command length \(msgLen)")
            }
            let rest = Array(try readExactFD(fd, count: msgLen))
            let mid = readLE32(rest, 20)
            let body = Data(rest.dropFirst(24))
            return .command(mid: mid, body: body)
        } else {
            let pktType = hdr8[4]
            let pktLen = Int(UInt16(hdr8[6]) | (UInt16(hdr8[7]) << 8))
            guard pktLen >= 8 else {
                throw FFmpegError.mediaFailure("Invalid MMST media packet length \(pktLen)")
            }
            let payload = try readExactFD(fd, count: pktLen - 8)
            if pktType == 0x02 {
                return .asfHeader(payload)
            } else {
                return .asfData(payload)
            }
        }
    }

    /// Executes the full MS-MMSP (`mmst://`) binary TCP state machine over an open socket descriptor.
    public static func runMMSTRead(fd: Int32, host: String, path: String) throws -> Data {
        var seq: UInt32 = 0
        func sendCmd(_ mid: UInt32, body: Data = Data()) throws {
            let pkt = buildMMSTCommand(mid: mid, sequence: seq, body: body)
            seq &+= 1
            try V15HTTPAndGopherProtocols.writeAllFD(fd, data: pkt)
        }

        // 1. Connect (0x00030001)
        var connectBody = Data()
        appendLE32(&connectBody, 0x0000_001C)
        appendLE32(&connectBody, 0x0003_0000)
        connectBody.append(utf16LEBytes("NSPlayer/7.0.0.1956; {c77e7400-738a-11d2-9add-0020af0a3278}; Host: \(host)"))
        try sendCmd(mmstCmdClientConnect, body: connectBody)

        // 2. Transport info (0x00030002) & Open file (0x00030005)
        var asfHeader = Data()
        var dataPackets: [Data] = []
        var sentTransport = false
        var sentOpen = false
        var sentReadHeader = false
        var sentPlay = false

        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path

        for _ in 0..<20_000 {
            let pkt: MMSTServerPacket
            do {
                pkt = try readNextMMSTPacket(fd: fd)
            } catch {
                break
            }
            switch pkt {
            case .command(let mid, _):
                switch mid {
                case mmstSrvConnectResp where !sentTransport:
                    sentTransport = true
                    var tBody = Data()
                    appendLE32(&tBody, 0x0000_0002)
                    tBody.append(utf16LEBytes("\\\\127.0.0.1\\TCP\\1037"))
                    try sendCmd(mmstCmdClientTransport, body: tBody)
                case mmstSrvTransportResp where !sentOpen:
                    sentOpen = true
                    var oBody = Data(repeating: 0, count: 8)
                    oBody.append(utf16LEBytes(cleanPath))
                    try sendCmd(mmstCmdClientOpenFile, body: oBody)
                case mmstSrvOpenFileResp where !sentReadHeader:
                    sentReadHeader = true
                    var hBody = Data(repeating: 0, count: 16)
                    appendLE32(&hBody, 0x0000_0001)
                    try sendCmd(mmstCmdClientReadHeader, body: hBody)
                case mmstSrvHeaderReady where !sentPlay:
                    sentPlay = true
                    // Stream selection (0x00030033) + Start play (0x00030007)
                    var selBody = Data()
                    appendLE32(&selBody, 1)  // 1 stream entry
                    selBody.append(contentsOf: [0xFF, 0xFF, 0x01, 0x00, 0x00, 0x00])
                    try sendCmd(mmstCmdClientStreamSelect, body: selBody)
                    var playBody = Data(repeating: 0, count: 24)
                    appendLE32(&playBody, 0xFFFF_FFFF)
                    try sendCmd(mmstCmdClientStartPlay, body: playBody)
                case mmstSrvPing:
                    try sendCmd(mmstCmdClientPingReply)
                case mmstSrvEOS:
                    return assembleASFContainer(headerObject: asfHeader, dataPackets: dataPackets)
                default:
                    break
                }
            case .asfHeader(let h):
                asfHeader.append(h)
            case .asfData(let d):
                dataPackets.append(d)
            }
        }
        return assembleASFContainer(headerObject: asfHeader, dataPackets: dataPackets)
    }

    public static func readMMST(uri: String) throws -> Data {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "mmst", defaultPort: 1755)
        let fd = try V15HTTPAndGopherProtocols.connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }
        return try runMMSTRead(fd: fd, host: parsed.host, path: parsed.path)
    }

    // MARK: - 5. `shared:` FFmpeg 9.1 Block-Level Shared File Cache Protocol

    public struct SharedCacheOptions: Sendable {
        public let innerURI: String
        public let cacheDir: URL
        public let blockShift: Int
        public let readOnly: Bool
        public let verify: Bool
        public let retryCorrupt: Bool
        public let maxCacheSize: Int
    }

    private struct SharedCacheMeta: Codable {
        let sourceURI: String
        let totalSize: Int
        let blockShift: Int
        var blockCRCs: [String: UInt32]
    }

    /// Standard IEEE 802.3 CRC32 (polynomial `0xEDB88320`) used to verify `shared:` cached blocks.
    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }

    /// Parses FFmpeg `shared` protocol URIs:
    /// - `shared:<inner_uri>`
    /// - `shared,cache_dir=/tmp/c,block_shift=12,cache_verify=1:<inner_uri>`
    /// - `shared:<inner_uri>?cache_dir=/tmp/c&block_shift=12`
    public static func parseSharedURI(_ uri: String) throws -> SharedCacheOptions {
        var opts: [String: String] = [:]
        var inner: String

        if uri.hasPrefix("shared,"), let colonIdx = uri.firstIndex(of: ":") {
            let optPart = String(uri[uri.index(uri.startIndex, offsetBy: 7)..<colonIdx])
            inner = String(uri[uri.index(after: colonIdx)...])
            for pair in optPart.split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { opts[kv[0]] = kv[1] }
            }
        } else if uri.hasPrefix("shared:") {
            inner = String(uri.dropFirst(7))
        } else {
            throw FFmpegError.invalidArguments("Invalid shared: protocol URI '\(uri)'")
        }

        // Also allow trailing ?cache_dir=... query options on local paths
        if !inner.hasPrefix("http://") && !inner.hasPrefix("https://"),
            let qIdx = inner.firstIndex(of: "?")
        {
            let qStr = String(inner[inner.index(after: qIdx)...])
            inner = String(inner[..<qIdx])
            for pair in qStr.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { opts[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
            }
        }

        guard !inner.isEmpty else {
            throw FFmpegError.invalidArguments("shared: protocol requires a non-empty inner URI")
        }

        let defaultDir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-shared-cache", directoryHint: .isDirectory)
        let cacheDir = opts["cache_dir"].map { URL(filePath: $0, directoryHint: .isDirectory) } ?? defaultDir
        let blockShift = max(9, min(30, opts["block_shift"].flatMap(Int.init) ?? 15))
        let readOnly = opts["cache_read_only"] == "1" || opts["cache_read_only"] == "true" || opts["read_only"] == "1"
        let verify = opts["cache_verify"] == "1" || opts["cache_verify"] == "true"
        let retryCorrupt = opts["retry_corrupt"] != "0" && opts["retry_corrupt"] != "false"
        let maxSize = max(0, opts["cache_size_max"].flatMap(Int.init) ?? 0)

        return SharedCacheOptions(
            innerURI: inner,
            cacheDir: cacheDir,
            blockShift: blockShift,
            readOnly: readOnly,
            verify: verify,
            retryCorrupt: retryCorrupt,
            maxCacheSize: maxSize
        )
    }

    /// Reads an underlying resource through the block-granularity CRC32-verified `shared:` disk cache.
    public static func readShared(
        uri: String,
        sourceLoader: ((String) async throws -> Data)? = nil
    ) async throws -> (data: Data, cacheHits: Int, cacheMisses: Int, corruptedRetries: Int) {
        let opts = try parseSharedURI(uri)
        let keyHash = SHA256.hash(data: Data(opts.innerURI.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(32)
        let entryDir = opts.cacheDir.appending(component: String(keyHash), directoryHint: .isDirectory)
        let metaURL = entryDir.appending(component: "meta.json")
        let blockSize = 1 << opts.blockShift

        var existingMeta: SharedCacheMeta?
        if let metaBytes = try? Data(contentsOf: metaURL),
            let decoded = try? JSONDecoder().decode(SharedCacheMeta.self, from: metaBytes),
            decoded.blockShift == opts.blockShift
        {
            existingMeta = decoded
        }

        var loadedSource: Data?
        func loadSourceOnce() async throws -> Data {
            if let s = loadedSource { return s }
            let fetched: Data
            if let sourceLoader {
                fetched = try await sourceLoader(opts.innerURI)
            } else if opts.innerURI.hasPrefix("http://") || opts.innerURI.hasPrefix("https://"),
                let url = URL(string: opts.innerURI)
            {
                let (d, _) = try await URLSession.shared.data(from: url)
                fetched = d
            } else {
                let url = RemuxPipeline.makeAssetURL(from: opts.innerURI)
                fetched = try Data(contentsOf: url)
            }
            loadedSource = fetched
            return fetched
        }

        let totalSize: Int
        if let m = existingMeta {
            totalSize = m.totalSize
        } else {
            totalSize = try await loadSourceOnce().count
        }

        let blockCount = (totalSize + blockSize - 1) / blockSize
        var result = Data(capacity: totalSize)
        var meta =
            existingMeta
            ?? SharedCacheMeta(
                sourceURI: opts.innerURI, totalSize: totalSize, blockShift: opts.blockShift, blockCRCs: [:])
        var metaChanged = (existingMeta == nil)
        var cacheHits = 0
        var cacheMisses = 0
        var corruptedRetries = 0
        var bytesWrittenToCache = 0

        if !opts.readOnly {
            try FileManager.default.createDirectory(at: entryDir, withIntermediateDirectories: true)
        }

        for idx in 0..<blockCount {
            let blockURL = entryDir.appending(component: "\(idx).blk")
            let expectedStart = idx * blockSize
            let expectedEnd = min(totalSize, expectedStart + blockSize)
            let expectedLen = expectedEnd - expectedStart

            if let cached = try? Data(contentsOf: blockURL), cached.count == expectedLen {
                if opts.verify, let expectedCRC = meta.blockCRCs[String(idx)] {
                    if crc32(cached) == expectedCRC {
                        result.append(cached)
                        cacheHits += 1
                        continue
                    } else if opts.retryCorrupt {
                        corruptedRetries += 1
                    } else {
                        throw FFmpegError.mediaFailure("shared: CRC32 verification failed for block \(idx)")
                    }
                } else {
                    result.append(cached)
                    cacheHits += 1
                    continue
                }
            }

            // Cache miss or corrupt block retry: fetch from underlying source
            cacheMisses += 1
            let src = try await loadSourceOnce()
            let slice = src.subdata(in: expectedStart..<min(src.count, expectedEnd))
            result.append(slice)

            if !opts.readOnly && (opts.maxCacheSize == 0 || bytesWrittenToCache + slice.count <= opts.maxCacheSize) {
                try slice.write(to: blockURL, options: .atomic)
                meta.blockCRCs[String(idx)] = crc32(slice)
                metaChanged = true
                bytesWrittenToCache += slice.count
            }
        }

        if metaChanged && !opts.readOnly {
            let encodedMeta = try JSONEncoder().encode(meta)
            try encodedMeta.write(to: metaURL, options: .atomic)
        }

        return (result, cacheHits, cacheMisses, corruptedRetries)
    }
}
