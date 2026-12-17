import Darwin
import Foundation
import Network
import Synchronization

/// Real end-to-end pure-Swift + Darwin/Network.framework transport implementations for 9 FFmpeg protocols:
/// `unix`, `tls`, `srtp`, `ftp`, `httpproxy`, `gopher`, `gophers`, `prompeg`, and `icecast`.
public enum V14Protocols {

    // MARK: - Low-Level POSIX Socket Helpers (IPv4/IPv6 + AF_UNIX)

    private static func connectTCP(host: String, port: UInt16, timeoutSeconds: Int = 10) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &res)
        guard status == 0, let first = res else {
            let msg = String(cString: gai_strerror(status))
            throw FFmpegError.mediaFailure("TCP resolve failed for \(host):\(port): \(msg)")
        }
        defer { freeaddrinfo(first) }

        var lastErrno: Int32 = 0
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cur {
            let fd = Darwin.socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            if fd >= 0 {
                var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
                _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                if Darwin.connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 {
                    return fd
                }
                lastErrno = errno
                Darwin.close(fd)
            }
            cur = ai.pointee.ai_next
        }
        throw FFmpegError.mediaFailure(
            "TCP connect failed to \(host):\(port) (errno \(lastErrno): \(String(cString: strerror(lastErrno))))")
    }

    private static func writeAllFD(_ fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw FFmpegError.mediaFailure("Socket write failed (errno \(errno))")
                }
                if n == 0 { break }
                sent += n
            }
        }
    }

    private static func readAllFD(_ fd: Int32, maxBytes: Int = 64 * 1024 * 1024) throws -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65_536)
        while out.count < maxBytes {
            let n = buf.withUnsafeMutableBytes { raw -> Int in
                Darwin.recv(fd, raw.baseAddress, min(raw.count, maxBytes - out.count), 0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw FFmpegError.mediaFailure("Socket read failed (errno \(errno))")
            }
            if n == 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    private static func readLineFD(_ fd: Int32) throws -> String {
        var bytes: [UInt8] = []
        var b: UInt8 = 0
        while bytes.count < 8192 {
            let n = Darwin.recv(fd, &b, 1, 0)
            if n < 0 {
                if errno == EINTR { continue }
                throw FFmpegError.mediaFailure("Socket line read failed (errno \(errno))")
            }
            if n == 0 { break }
            bytes.append(b)
            if b == 0x0A { break }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - 1. `unix:` POSIX AF_UNIX Domain Socket Stream Client

    public static func parseUnixPath(_ uri: String) throws -> String {
        var body: String
        if uri.hasPrefix("unix://") {
            body = String(uri.dropFirst(7))
        } else if uri.hasPrefix("unix:") {
            body = String(uri.dropFirst(5))
        } else {
            throw FFmpegError.invalidArguments("Invalid unix: URI '\(uri)'")
        }
        if let q = body.firstIndex(of: "?") {
            body = String(body[..<q])
        }
        guard !body.isEmpty else {
            throw FFmpegError.invalidArguments("Empty unix: socket path")
        }
        return body
    }

    private static func connectUnix(path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw FFmpegError.mediaFailure("socket(AF_UNIX) failed (errno \(errno))")
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard utf8.count <= maxLen else {
            Darwin.close(fd)
            throw FFmpegError.invalidArguments("Unix socket path too long (\(utf8.count) > \(maxLen))")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, byte) in utf8.enumerated() {
                raw[i] = byte
            }
            raw[utf8.count] = 0
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, addrLen)
            }
        }
        guard rc == 0 else {
            let e = errno
            Darwin.close(fd)
            throw FFmpegError.mediaFailure("connect(AF_UNIX, \(path)) failed (errno \(e))")
        }
        return fd
    }

    public static func readUnixSocket(uri: String) throws -> Data {
        let path = try parseUnixPath(uri)
        let fd = try connectUnix(path: path)
        defer { Darwin.close(fd) }
        return try readAllFD(fd)
    }

    public static func writeUnixSocket(uri: String, data: Data) throws {
        let path = try parseUnixPath(uri)
        let fd = try connectUnix(path: path)
        defer { Darwin.close(fd) }
        try writeAllFD(fd, data: data)
        _ = Darwin.shutdown(fd, SHUT_WR)
    }

    // MARK: - 2. `tls:` & `gophers:` Apple Network.framework TLS Stream Client

    public static func parseHostPortQuery(
        _ uri: String,
        scheme: String,
        defaultPort: UInt16
    ) throws -> (host: String, port: UInt16, path: String, user: String?, pass: String?, query: [String: String]) {
        guard uri.lowercased().hasPrefix("\(scheme)://") else {
            throw FFmpegError.invalidArguments("Invalid \(scheme):// URI '\(uri)'")
        }
        let rest = String(uri.dropFirst(scheme.count + 3))
        let qSplit = rest.split(separator: "?", maxSplits: 1).map(String.init)
        var query: [String: String] = [:]
        if qSplit.count == 2 {
            for pair in qSplit[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 {
                    query[kv[0]] = kv[1].removingPercentEncoding ?? kv[1]
                }
            }
        }
        let authorityAndPath = qSplit[0]
        let slashIdx = authorityAndPath.firstIndex(of: "/")
        let authority = slashIdx.map { String(authorityAndPath[..<$0]) } ?? authorityAndPath
        let path = slashIdx.map { String(authorityAndPath[$0...]) } ?? "/"

        var user: String?
        var pass: String?
        let hostPort: String
        if let atIdx = authority.lastIndex(of: "@") {
            let userInfo = String(authority[..<atIdx])
            hostPort = String(authority[authority.index(after: atIdx)...])
            let up = userInfo.split(separator: ":", maxSplits: 1).map(String.init)
            user = up.first?.removingPercentEncoding ?? up.first
            if up.count == 2 { pass = up[1].removingPercentEncoding ?? up[1] }
        } else {
            hostPort = authority
        }

        let host: String
        let port: UInt16
        if hostPort.hasPrefix("["), let close = hostPort.firstIndex(of: "]") {
            host = String(hostPort[hostPort.index(after: hostPort.startIndex)..<close])
            let after = hostPort[hostPort.index(after: close)...]
            if after.hasPrefix(":"), let p = UInt16(after.dropFirst()) {
                port = p
            } else {
                port = defaultPort
            }
        } else if let colon = hostPort.lastIndex(of: ":"), let p = UInt16(hostPort[hostPort.index(after: colon)...]) {
            host = String(hostPort[..<colon])
            port = p
        } else {
            host = hostPort
            port = defaultPort
        }
        guard !host.isEmpty else {
            throw FFmpegError.invalidArguments("Missing host in \(scheme):// URI '\(uri)'")
        }
        return (host, port, path, user, pass, query)
    }

    public static func runTLSExchange(
        host: String,
        port: UInt16,
        sendData: Data?,
        readResponse: Bool,
        allowInsecure: Bool = false
    ) async throws -> Data {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw FFmpegError.invalidArguments("Invalid TLS port \(port)")
        }
        let params = FFmpegProtocols.makeTLSParameters(allowInsecure: allowInsecure)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let queue = DispatchQueue(label: "swift-ffmpeg.tls.\(UUID().uuidString)")

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = Mutex(false)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let shouldResume = resumed.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume { cont.resume() }
                case .failed(let err):
                    let shouldResume = resumed.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume { cont.resume(throwing: err) }
                case .cancelled:
                    let shouldResume = resumed.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume { cont.resume(throwing: FFmpegError.mediaFailure("TLS connection cancelled")) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
        defer { conn.cancel() }

        if let sendData, !sendData.isEmpty {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(
                    content: sendData,
                    contentContext: readResponse ? .defaultMessage : .finalMessage,
                    isComplete: !readResponse,
                    completion: .contentProcessed { err in
                        if let err { cont.resume(throwing: err) } else { cont.resume() }
                    }
                )
            }
        }

        guard readResponse else { return Data() }
        var received = Data()
        while true {
            let (chunk, isComplete) = try await withCheckedThrowingContinuation {
                (cont: CheckedContinuation<(Data?, Bool), Error>) in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, err in
                    if let err {
                        cont.resume(throwing: err)
                    } else {
                        cont.resume(returning: (data, complete))
                    }
                }
            }
            if let chunk, !chunk.isEmpty {
                received.append(chunk)
            }
            if isComplete || (chunk == nil || chunk?.isEmpty == true) {
                break
            }
        }
        return received
    }

    public static func readTLS(uri: String) async throws -> Data {
        let parsed = try parseHostPortQuery(uri, scheme: "tls", defaultPort: 443)
        let insecure = parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
        return try await runTLSExchange(
            host: parsed.host, port: parsed.port, sendData: nil, readResponse: true, allowInsecure: insecure)
    }

    public static func writeTLS(uri: String, data: Data) async throws {
        let parsed = try parseHostPortQuery(uri, scheme: "tls", defaultPort: 443)
        let insecure = parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
        _ = try await runTLSExchange(
            host: parsed.host, port: parsed.port, sendData: data, readResponse: false, allowInsecure: insecure)
    }

    // MARK: - 3. `srtp:` RFC 3711 Secure RTP URI Transport

    public struct SRTPConfig: Sendable {
        public let host: String
        public let port: UInt16
        public let masterKey: Data
        public let masterSalt: Data
        public let timeoutMs: Int
    }

    public static func parseSRTPURI(_ uri: String, isOutput: Bool) throws -> SRTPConfig {
        let parsed = try parseHostPortQuery(uri, scheme: "srtp", defaultPort: 5004)
        let paramKey = isOutput ? "srtp_out_params" : "srtp_in_params"
        guard let b64 = parsed.query[paramKey] ?? parsed.query["srtp_params"],
            let raw = Data(base64Encoded: b64),
            raw.count == 30
        else {
            throw FFmpegError.invalidArguments(
                "srtp:// requires ?\(paramKey)=<base64(30 bytes: 16B master key + 14B master salt)>")
        }
        let timeoutMs = parsed.query["timeout"].flatMap(Int.init) ?? 1500
        return SRTPConfig(
            host: parsed.host,
            port: parsed.port,
            masterKey: raw.prefix(16),
            masterSalt: raw.suffix(14),
            timeoutMs: max(100, timeoutMs)
        )
    }

    public static func packetizeAndProtectSRTP(payload: Data, config cfg: SRTPConfig) throws -> [Data] {
        let mtu = 1316
        var offset = 0
        var seq: UInt16 = 1
        var ts: UInt32 = 0
        let ssrc: UInt32 = 0x5352_5450  // "SRTP"
        var packets: [Data] = []
        while offset < payload.count || (payload.isEmpty && seq == 1) {
            let end = min(payload.count, offset + mtu)
            let chunk = payload.subdata(in: offset..<end)
            let isLast = (end >= payload.count)
            let rtp = NetworkStreaming.RTPPacket(
                payloadType: 33,
                marker: isLast,
                sequenceNumber: seq,
                timestamp: ts,
                ssrc: ssrc,
                payload: chunk
            ).encode()
            let srtp = try FFmpegProtocols.protectSRTP(
                rtpPacket: rtp, masterKey: cfg.masterKey, masterSalt: cfg.masterSalt, roc: 0)
            packets.append(srtp)
            seq &+= 1
            ts &+= 3600
            offset = end
            if payload.isEmpty { break }
        }
        return packets
    }

    public static func unprotectAndReassembleSRTP(packets: [Data], config cfg: SRTPConfig) throws -> Data {
        var reassembled = Data()
        for srtpPacket in packets {
            let rtpBytes = try FFmpegProtocols.unprotectSRTP(
                srtpPacket: srtpPacket, masterKey: cfg.masterKey, masterSalt: cfg.masterSalt, roc: 0)
            let pkt = try NetworkStreaming.RTPPacket.decode(rtpBytes)
            reassembled.append(pkt.payload)
            if pkt.marker { break }
        }
        return reassembled
    }

    public static func writeSRTP(uri: String, payload: Data) throws {
        let cfg = try parseSRTPURI(uri, isOutput: true)
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(cfg.host, String(cfg.port), &hints, &res) == 0, let ai = res else {
            throw FFmpegError.mediaFailure("Failed to resolve SRTP destination \(cfg.host):\(cfg.port)")
        }
        defer { freeaddrinfo(ai) }

        let fd = Darwin.socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard fd >= 0 else {
            throw FFmpegError.mediaFailure("socket(UDP) for SRTP failed (errno \(errno))")
        }
        defer { Darwin.close(fd) }

        let packets = try packetizeAndProtectSRTP(payload: payload, config: cfg)
        for srtp in packets {
            let sent = srtp.withUnsafeBytes { raw in
                Darwin.sendto(fd, raw.baseAddress, raw.count, 0, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
            }
            guard sent == srtp.count else {
                throw FFmpegError.mediaFailure("SRTP sendto failed (errno \(errno))")
            }
        }
    }

    public static func readSRTP(uri: String) throws -> Data {
        let cfg = try parseSRTPURI(uri, isOutput: false)
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            throw FFmpegError.mediaFailure("socket(UDP) for SRTP input failed (errno \(errno))")
        }
        defer { Darwin.close(fd) }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: cfg.timeoutMs / 1000, tv_usec: Int32((cfg.timeoutMs % 1000) * 1000))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = cfg.port.bigEndian
        if cfg.host == "0.0.0.0" || cfg.host == "*" {
            addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        } else {
            _ = inet_pton(AF_INET, cfg.host, &addr.sin_addr)
        }
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0 else {
            throw FFmpegError.mediaFailure("SRTP bind failed on \(cfg.host):\(cfg.port) (errno \(errno))")
        }

        var reassembled = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = buf.withUnsafeMutableBytes { raw in
                Darwin.recv(fd, raw.baseAddress, raw.count, 0)
            }
            if n <= 0 { break }
            let srtpPacket = Data(buf[0..<n])
            let rtpBytes = try FFmpegProtocols.unprotectSRTP(
                srtpPacket: srtpPacket, masterKey: cfg.masterKey, masterSalt: cfg.masterSalt, roc: 0)
            let pkt = try NetworkStreaming.RTPPacket.decode(rtpBytes)
            reassembled.append(pkt.payload)
            if pkt.marker { break }
        }
        return reassembled
    }

    // MARK: - 4. `ftp:` RFC 959 FTP Client (Passive RETR / STOR)

    private static func readFTPReply(_ fd: Int32) throws -> (code: Int, text: String) {
        var full = ""
        var code = 0
        while true {
            let line = try readLineFD(fd)
            if line.isEmpty { break }
            full += line
            if line.count >= 4 {
                let prefix = String(line.prefix(3))
                let sep = line[line.index(line.startIndex, offsetBy: 3)]
                if let c = Int(prefix), sep == " " {
                    code = c
                    break
                }
            }
        }
        return (code, full)
    }

    private static func ftpCommand(_ fd: Int32, _ cmd: String) throws -> (code: Int, text: String) {
        try writeAllFD(fd, data: Data("\(cmd)\r\n".utf8))
        return try readFTPReply(fd)
    }

    public static func runFTPRead(
        ctrlFD: Int32,
        path: String,
        user: String,
        pass: String,
        openDataSocket: (String, UInt16) throws -> Int32
    ) throws -> Data {
        let banner = try readFTPReply(ctrlFD)
        guard (200...299).contains(banner.code) else {
            throw FFmpegError.mediaFailure("FTP server rejected connection: \(banner.text)")
        }
        let uRep = try ftpCommand(ctrlFD, "USER \(user)")
        if uRep.code == 331 {
            let pRep = try ftpCommand(ctrlFD, "PASS \(pass)")
            guard (200...299).contains(pRep.code) else {
                throw FFmpegError.mediaFailure("FTP authentication failed: \(pRep.text)")
            }
        }
        _ = try ftpCommand(ctrlFD, "TYPE I")
        let pasvRep = try ftpCommand(ctrlFD, "PASV")
        guard pasvRep.code == 227 else {
            throw FFmpegError.mediaFailure("FTP PASV failed: \(pasvRep.text)")
        }
        let (dataHost, dataPort) = try FFmpegProtocols.parseFTPPasvResponse(pasvRep.text)
        let dataFD = try openDataSocket(dataHost, dataPort)
        defer { Darwin.close(dataFD) }

        let retrRep = try ftpCommand(ctrlFD, "RETR \(path)")
        guard retrRep.code == 150 || retrRep.code == 125 else {
            throw FFmpegError.mediaFailure("FTP RETR failed: \(retrRep.text)")
        }
        let payload = try readAllFD(dataFD)
        _ = try? readFTPReply(ctrlFD)  // 226 Transfer complete
        _ = try? ftpCommand(ctrlFD, "QUIT")
        return payload
    }

    public static func runFTPWrite(
        ctrlFD: Int32,
        path: String,
        user: String,
        pass: String,
        data: Data,
        openDataSocket: (String, UInt16) throws -> Int32
    ) throws {
        let banner = try readFTPReply(ctrlFD)
        guard (200...299).contains(banner.code) else {
            throw FFmpegError.mediaFailure("FTP server rejected connection: \(banner.text)")
        }
        let uRep = try ftpCommand(ctrlFD, "USER \(user)")
        if uRep.code == 331 {
            let pRep = try ftpCommand(ctrlFD, "PASS \(pass)")
            guard (200...299).contains(pRep.code) else {
                throw FFmpegError.mediaFailure("FTP authentication failed: \(pRep.text)")
            }
        }
        _ = try ftpCommand(ctrlFD, "TYPE I")
        let pasvRep = try ftpCommand(ctrlFD, "PASV")
        guard pasvRep.code == 227 else {
            throw FFmpegError.mediaFailure("FTP PASV failed: \(pasvRep.text)")
        }
        let (dataHost, dataPort) = try FFmpegProtocols.parseFTPPasvResponse(pasvRep.text)
        let dataFD = try openDataSocket(dataHost, dataPort)

        let storRep = try ftpCommand(ctrlFD, "STOR \(path)")
        guard storRep.code == 150 || storRep.code == 125 else {
            Darwin.close(dataFD)
            throw FFmpegError.mediaFailure("FTP STOR failed: \(storRep.text)")
        }
        try writeAllFD(dataFD, data: data)
        Darwin.close(dataFD)

        let doneRep = try readFTPReply(ctrlFD)
        guard (200...299).contains(doneRep.code) else {
            throw FFmpegError.mediaFailure("FTP STOR completion failed: \(doneRep.text)")
        }
        _ = try? ftpCommand(ctrlFD, "QUIT")
    }

    public static func readFTP(uri: String) throws -> Data {
        let parsed = try parseHostPortQuery(uri, scheme: "ftp", defaultPort: 21)
        let ctrlFD = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(ctrlFD) }
        return try runFTPRead(
            ctrlFD: ctrlFD,
            path: parsed.path,
            user: parsed.user ?? "anonymous",
            pass: parsed.pass ?? "swift-ffmpeg@local",
            openDataSocket: { host, port in try connectTCP(host: host, port: port) }
        )
    }

    public static func writeFTP(uri: String, data: Data) throws {
        let parsed = try parseHostPortQuery(uri, scheme: "ftp", defaultPort: 21)
        let ctrlFD = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(ctrlFD) }
        try runFTPWrite(
            ctrlFD: ctrlFD,
            path: parsed.path,
            user: parsed.user ?? "anonymous",
            pass: parsed.pass ?? "swift-ffmpeg@local",
            data: data,
            openDataSocket: { host, port in try connectTCP(host: host, port: port) }
        )
    }

    // MARK: - 5. `httpproxy:` RFC 9110 HTTP CONNECT Tunnel Client

    public static func runHTTPProxyRead(
        fd: Int32,
        targetHost: String,
        targetPort: Int,
        targetPath: String,
        authBase64: String? = nil
    ) throws -> Data {
        let connectReq = FFmpegProtocols.buildHTTPProxyConnect(
            host: targetHost, port: targetPort, authBase64: authBase64)
        try writeAllFD(fd, data: connectReq)

        let statusLine = try readLineFD(fd)
        guard statusLine.contains(" 200") else {
            throw FFmpegError.mediaFailure(
                "HTTP proxy CONNECT rejected: \(statusLine.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        while true {
            let hdr = try readLineFD(fd)
            if hdr == "\r\n" || hdr == "\n" || hdr.isEmpty { break }
        }

        let getReq = "GET \(targetPath) HTTP/1.1\r\nHost: \(targetHost):\(targetPort)\r\nConnection: close\r\n\r\n"
        try writeAllFD(fd, data: Data(getReq.utf8))

        let rawResp = try readAllFD(fd)
        let sep = Data("\r\n\r\n".utf8)
        if let range = rawResp.range(of: sep) {
            return Data(rawResp[range.upperBound...])
        }
        return rawResp
    }

    public static func readHTTPProxy(uri: String) throws -> Data {
        let parsed = try parseHostPortQuery(uri, scheme: "httpproxy", defaultPort: 8080)
        // Target URL supplied via ?target=http://host:port/path or trailing /http://host:port/path
        let targetRaw: String
        if let t = parsed.query["target"], !t.isEmpty {
            targetRaw = t
        } else if parsed.path.hasPrefix("/http://") || parsed.path.hasPrefix("/https://") {
            targetRaw = String(parsed.path.dropFirst())
        } else {
            throw FFmpegError.invalidArguments(
                "httpproxy:// requires ?target=http://host:port/path (or /http://host:port/path)")
        }
        guard let targetURL = URL(string: targetRaw), let tHost = targetURL.host() else {
            throw FFmpegError.invalidArguments("Invalid httpproxy target URL '\(targetRaw)'")
        }
        let tPort = targetURL.port ?? (targetURL.scheme == "https" ? 443 : 80)
        let tPath = targetURL.path.isEmpty ? "/" : targetURL.path

        let fd = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }

        let authB64: String? =
            if let u = parsed.user {
                Data("\(u):\(parsed.pass ?? "")".utf8).base64EncodedString()
            } else {
                nil
            }
        return try runHTTPProxyRead(
            fd: fd, targetHost: tHost, targetPort: tPort, targetPath: tPath, authBase64: authB64)
    }

    // MARK: - 6 & 7. `gopher:` & `gophers:` RFC 1436 Gopher Clients

    public static func gopherSelector(from path: String) -> String {
        // Per RFC 4266: gopher://host/Tselector strips leading '/' and optional single-char item type
        var sel = path
        if sel.hasPrefix("/") { sel.removeFirst() }
        if sel.count >= 2 {
            let first = sel.first!
            if ["0", "1", "5", "9", "g", "I", "s"].contains(String(first)) && sel.dropFirst().hasPrefix("/") {
                sel.removeFirst()
            }
        }
        return sel
    }

    public static func runGopherRead(fd: Int32, path: String) throws -> Data {
        let req = FFmpegProtocols.buildGopherRequest(selector: gopherSelector(from: path))
        try writeAllFD(fd, data: req)
        return try readAllFD(fd)
    }

    public static func readGopher(uri: String) throws -> Data {
        let parsed = try parseHostPortQuery(uri, scheme: "gopher", defaultPort: 70)
        let fd = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }
        return try runGopherRead(fd: fd, path: parsed.path)
    }

    public static func readGophers(uri: String) async throws -> Data {
        let parsed = try parseHostPortQuery(uri, scheme: "gophers", defaultPort: 70)
        let insecure = parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
        let req = FFmpegProtocols.buildGopherRequest(selector: gopherSelector(from: parsed.path))
        return try await runTLSExchange(
            host: parsed.host, port: parsed.port, sendData: req, readResponse: true, allowInsecure: insecure)
    }

    // MARK: - 8. `prompeg:` SMPTE 2022-1 2D XOR FEC Encode, Recovery & UDP Transport

    public struct ProMPEGMatrixResult: Sendable {
        public let lColumns: Int
        public let dRows: Int
        public let mediaPackets: [Data]
        public let columnFECPackets: [Data]
        public let rowFECPackets: [Data]
    }

    /// Encodes a matrix of `L * D` media packets with SMPTE 2022-1 2D XOR FEC (column + row parity).
    public static func encodeProMPEGFECMatrix(
        mediaPackets: [Data],
        lColumns: Int = 4,
        dRows: Int = 4
    ) -> ProMPEGMatrixResult {
        let l = max(1, lColumns)
        let d = max(1, dRows)
        var colFEC: [Data] = []
        var rowFEC: [Data] = []

        for row in 0..<d {
            var group: [Data] = []
            for col in 0..<l {
                let idx = row * l + col
                if idx < mediaPackets.count { group.append(mediaPackets[idx]) }
            }
            if !group.isEmpty {
                rowFEC.append(FFmpegProtocols.computeProMPEGFECParity(packets: group))
            }
        }
        for col in 0..<l {
            var group: [Data] = []
            for row in 0..<d {
                let idx = row * l + col
                if idx < mediaPackets.count { group.append(mediaPackets[idx]) }
            }
            if !group.isEmpty {
                colFEC.append(FFmpegProtocols.computeProMPEGFECParity(packets: group))
            }
        }
        return ProMPEGMatrixResult(
            lColumns: l, dRows: d, mediaPackets: mediaPackets,
            columnFECPackets: colFEC, rowFECPackets: rowFEC)
    }

    /// Iteratively recovers lost packets from an `L x D` matrix using row & column XOR FEC parity packets.
    public static func recoverProMPEGLostPackets(
        received: [Data?],
        lColumns: Int,
        dRows: Int,
        columnFEC: [Data],
        rowFEC: [Data]
    ) -> [Data?] {
        var grid = received
        let l = max(1, lColumns)
        let d = max(1, dRows)
        var progressed = true

        while progressed {
            progressed = false
            // Row recovery
            for row in 0..<d where row < rowFEC.count {
                var missingIdx: Int?
                var missingCount = 0
                var present: [Data] = []
                for col in 0..<l {
                    let idx = row * l + col
                    guard idx < grid.count else { continue }
                    if let pkt = grid[idx] {
                        present.append(pkt)
                    } else {
                        missingIdx = idx
                        missingCount += 1
                    }
                }
                if missingCount == 1, let m = missingIdx {
                    grid[m] = FFmpegProtocols.computeProMPEGFECParity(packets: present + [rowFEC[row]])
                    progressed = true
                }
            }
            // Column recovery
            for col in 0..<l where col < columnFEC.count {
                var missingIdx: Int?
                var missingCount = 0
                var present: [Data] = []
                for row in 0..<d {
                    let idx = row * l + col
                    guard idx < grid.count else { continue }
                    if let pkt = grid[idx] {
                        present.append(pkt)
                    } else {
                        missingIdx = idx
                        missingCount += 1
                    }
                }
                if missingCount == 1, let m = missingIdx {
                    grid[m] = FFmpegProtocols.computeProMPEGFECParity(packets: present + [columnFEC[col]])
                    progressed = true
                }
            }
        }
        return grid
    }

    public static func writeProMPEG(uri: String, payload: Data) throws {
        let parsed = try parseHostPortQuery(uri, scheme: "prompeg", defaultPort: 5004)
        let lCols = max(1, min(20, parsed.query["l"].flatMap(Int.init) ?? 4))
        let dRows = max(1, min(20, parsed.query["d"].flatMap(Int.init) ?? 4))

        func sendUDPPacket(_ packet: Data, host: String, port: UInt16) throws {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_DGRAM
            var res: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else {
                throw FFmpegError.mediaFailure("Pro-MPEG resolve failed for \(host):\(port)")
            }
            defer { freeaddrinfo(ai) }
            let fd = Darwin.socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            guard fd >= 0 else { throw FFmpegError.mediaFailure("socket(UDP) failed (errno \(errno))") }
            defer { Darwin.close(fd) }
            let sent = packet.withUnsafeBytes { raw in
                Darwin.sendto(fd, raw.baseAddress, raw.count, 0, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
            }
            guard sent == packet.count else {
                throw FFmpegError.mediaFailure("Pro-MPEG sendto failed on port \(port) (errno \(errno))")
            }
        }

        // Packetize payload into equal-sized RTP media packets for clean XOR FEC
        let chunkSize = 1316
        var mediaPackets: [Data] = []
        var offset = 0
        var seq: UInt16 = 0
        while offset < payload.count || (payload.isEmpty && mediaPackets.isEmpty) {
            let end = min(payload.count, offset + chunkSize)
            var slice = payload.subdata(in: offset..<end)
            if slice.count < chunkSize && payload.count > chunkSize {
                slice.append(Data(repeating: 0, count: chunkSize - slice.count))
            }
            let rtp = NetworkStreaming.RTPPacket(
                payloadType: 33, marker: end >= payload.count, sequenceNumber: seq,
                timestamp: UInt32(seq) * 3600, ssrc: 0x504D_5047, payload: slice
            ).encode()
            mediaPackets.append(rtp)
            seq &+= 1
            offset = end
            if payload.isEmpty { break }
        }

        let matrix = encodeProMPEGFECMatrix(mediaPackets: mediaPackets, lColumns: lCols, dRows: dRows)
        for pkt in matrix.mediaPackets {
            try sendUDPPacket(pkt, host: parsed.host, port: parsed.port)
        }
        // SMPTE 2022-1 standard port offsets: column FEC = port + 2, row FEC = port + 4
        for colPkt in matrix.columnFECPackets {
            try sendUDPPacket(colPkt, host: parsed.host, port: parsed.port &+ 2)
        }
        for rowPkt in matrix.rowFECPackets {
            try sendUDPPacket(rowPkt, host: parsed.host, port: parsed.port &+ 4)
        }
    }

    // MARK: - 9. `icecast:` HTTP PUT Streaming Source Client

    public static func runIcecastWrite(
        fd: Int32,
        host: String,
        port: UInt16,
        mount: String,
        user: String?,
        pass: String?,
        contentType: String,
        streamName: String,
        data: Data
    ) throws {
        let m = mount.hasPrefix("/") ? mount : "/\(mount)"
        var req = "PUT \(m) HTTP/1.1\r\n"
        req += "Host: \(host):\(port)\r\n"
        if let u = user {
            let b64 = Data("\(u):\(pass ?? "")".utf8).base64EncodedString()
            req += "Authorization: Basic \(b64)\r\n"
        }
        req += "Content-Type: \(contentType)\r\n"
        req += "Content-Length: \(data.count)\r\n"
        req += "Ice-Public: 1\r\n"
        req += "Ice-Name: \(streamName)\r\n"
        req += "Connection: close\r\n\r\n"

        try writeAllFD(fd, data: Data(req.utf8))
        try writeAllFD(fd, data: data)

        let statusLine = try readLineFD(fd)
        guard
            statusLine.contains(" 200") || statusLine.contains(" 201") || statusLine.contains(" 204")
                || statusLine.contains(" 100")
        else {
            throw FFmpegError.mediaFailure(
                "Icecast server rejected PUT \(m): \(statusLine.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    public static func writeIcecast(uri: String, data: Data) throws {
        let parsed = try parseHostPortQuery(uri, scheme: "icecast", defaultPort: 8000)
        let fd = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }
        try runIcecastWrite(
            fd: fd,
            host: parsed.host,
            port: parsed.port,
            mount: parsed.path,
            user: parsed.user,
            pass: parsed.pass,
            contentType: parsed.query["content_type"] ?? "application/octet-stream",
            streamName: parsed.query["ice_name"] ?? "SwiftFFmpeg",
            data: data
        )
    }
}
