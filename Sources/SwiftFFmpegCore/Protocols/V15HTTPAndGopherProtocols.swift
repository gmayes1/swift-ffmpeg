import Darwin
import Foundation
import Network

/// Pure-Swift + Darwin/Network.framework output streaming implementations for:
/// `http://`, `https://`, `httpproxy://`, `gopher://`, and `gophers://` outputs.
public enum V15HTTPAndGopherProtocols {

    // MARK: - Low-Level Socket Helpers

    static func connectTCP(host: String, port: UInt16, timeoutSeconds: Int = 10) throws -> Int32 {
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

    static func writeAllFD(_ fd: Int32, data: Data) throws {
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

    static func readLineFD(_ fd: Int32, maxLength: Int = 8192) throws -> String {
        var bytes: [UInt8] = []
        var b: UInt8 = 0
        while bytes.count < maxLength {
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

    static func readAllFD(_ fd: Int32, maxBytes: Int = 64 * 1024 * 1024) throws -> Data {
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

    // MARK: - RFC 9110 / 9112 HTTP/1.1 Request Encoding & Response Parsing

    /// Encodes a payload using RFC 9112 HTTP/1.1 `Transfer-Encoding: chunked`.
    public static func encodeHTTPChunkedBody(_ data: Data, chunkSize: Int = 16_384) -> Data {
        let step = max(1, chunkSize)
        var out = Data()
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + step)
            let len = end - offset
            out.append(Data("\(String(len, radix: 16))\r\n".utf8))
            out.append(data.subdata(in: offset..<end))
            out.append(Data("\r\n".utf8))
            offset = end
        }
        out.append(Data("0\r\n\r\n".utf8))
        return out
    }

    /// Decodes an RFC 9112 HTTP/1.1 chunked-encoded body back into raw bytes.
    public static func decodeHTTPChunkedBody(_ encoded: Data) throws -> Data {
        var out = Data()
        var pos = encoded.startIndex
        let crlf = Data([0x0D, 0x0A])

        while pos < encoded.endIndex {
            guard let lineEnd = encoded.range(of: crlf, in: pos..<encoded.endIndex) else {
                throw FFmpegError.mediaFailure("Truncated HTTP chunk size line")
            }
            let sizeLine = String(decoding: encoded[pos..<lineEnd.lowerBound], as: UTF8.self)
            let hexPart =
                sizeLine.split(separator: ";", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let chunkLen = Int(hexPart, radix: 16) else {
                throw FFmpegError.mediaFailure("Invalid HTTP chunk size '\(sizeLine)'")
            }
            pos = lineEnd.upperBound
            if chunkLen == 0 {
                break
            }
            guard pos + chunkLen <= encoded.endIndex else {
                throw FFmpegError.mediaFailure("Truncated HTTP chunk payload")
            }
            out.append(encoded[pos..<(pos + chunkLen)])
            pos += chunkLen
            if pos + 2 <= encoded.endIndex && encoded[pos] == 0x0D && encoded[pos + 1] == 0x0A {
                pos += 2
            }
        }
        return out
    }

    /// Builds a complete RFC 9110 HTTP/1.1 PUT/POST request (Content-Length or chunked).
    public static func buildHTTPOutputRequest(
        method: String = "POST",
        host: String,
        port: UInt16,
        path: String,
        user: String? = nil,
        pass: String? = nil,
        contentType: String = "application/octet-stream",
        chunked: Bool = false,
        chunkSize: Int = 16_384,
        data: Data
    ) -> Data {
        let normalizedMethod = method.uppercased()
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let hostHeader = (port == 80 || port == 443) ? host : "\(host):\(port)"

        var headers = "\(normalizedMethod) \(normalizedPath) HTTP/1.1\r\n"
        headers += "Host: \(hostHeader)\r\n"
        headers += "User-Agent: SwiftFFmpeg/\(Capabilities.version)\r\n"
        if let u = user {
            let b64 = Data("\(u):\(pass ?? "")".utf8).base64EncodedString()
            headers += "Authorization: Basic \(b64)\r\n"
        }
        headers += "Content-Type: \(contentType)\r\n"
        if chunked {
            headers += "Transfer-Encoding: chunked\r\n"
        } else {
            headers += "Content-Length: \(data.count)\r\n"
        }
        headers += "Connection: close\r\n\r\n"

        var out = Data(headers.utf8)
        if chunked {
            out.append(encodeHTTPChunkedBody(data, chunkSize: chunkSize))
        } else {
            out.append(data)
        }
        return out
    }

    /// Parses an HTTP response status code (skipping any interim `100 Continue` block).
    public static func parseHTTPStatusCode(_ rawResponse: Data) throws -> (statusCode: Int, statusLine: String) {
        let text = String(decoding: rawResponse, as: UTF8.self)
        let blocks = text.components(separatedBy: "\r\n\r\n")
        for block in blocks where !block.isEmpty {
            let firstLine = block.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let parts = firstLine.split(separator: " ", maxSplits: 2)
            if parts.count >= 2, parts[0].hasPrefix("HTTP/") || parts[0] == "ICY", let code = Int(parts[1]) {
                if code == 100 { continue }
                return (code, firstLine)
            }
        }
        throw FFmpegError.mediaFailure("Malformed or empty HTTP response")
    }

    private static func readFinalHTTPStatus(_ fd: Int32) throws -> (statusCode: Int, statusLine: String) {
        while true {
            let statusLine = try readLineFD(fd).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !statusLine.isEmpty else {
                throw FFmpegError.mediaFailure("Empty HTTP response from server")
            }
            // Drain headers for this response block
            while true {
                let hdr = try readLineFD(fd)
                if hdr == "\r\n" || hdr == "\n" || hdr.isEmpty { break }
            }
            let parts = statusLine.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2, let code = Int(parts[1]) else {
                throw FFmpegError.mediaFailure("Invalid HTTP status line '\(statusLine)'")
            }
            if code == 100 {
                continue
            }
            return (code, statusLine)
        }
    }

    // MARK: - 1. `http://` Output Streaming (PUT / POST / Chunked)

    public static func runHTTPWrite(
        fd: Int32,
        host: String,
        port: UInt16,
        path: String,
        method: String = "POST",
        user: String? = nil,
        pass: String? = nil,
        contentType: String = "application/octet-stream",
        chunked: Bool = false,
        chunkSize: Int = 16_384,
        data: Data
    ) throws {
        let req = buildHTTPOutputRequest(
            method: method,
            host: host,
            port: port,
            path: path,
            user: user,
            pass: pass,
            contentType: contentType,
            chunked: chunked,
            chunkSize: chunkSize,
            data: data
        )
        try writeAllFD(fd, data: req)
        let (code, line) = try readFinalHTTPStatus(fd)
        guard (200...299).contains(code) else {
            throw FFmpegError.mediaFailure("HTTP \(method.uppercased()) \(path) rejected: \(line)")
        }
    }

    public static func writeHTTP(uri: String, data: Data) throws {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "http", defaultPort: 80)
        let method = parsed.query["method"] ?? "POST"
        let chunked = parsed.query["chunked_post"] == "1" || parsed.query["chunked_post"] == "true"
        let contentType = parsed.query["content_type"] ?? "application/octet-stream"
        let fd = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }
        try runHTTPWrite(
            fd: fd,
            host: parsed.host,
            port: parsed.port,
            path: parsed.path,
            method: method,
            user: parsed.user,
            pass: parsed.pass,
            contentType: contentType,
            chunked: chunked,
            data: data
        )
    }

    // MARK: - 2. `https://` Output Streaming over Apple Network.framework TLS

    public static func writeHTTPS(uri: String, data: Data) async throws {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "https", defaultPort: 443)
        let method = parsed.query["method"] ?? "POST"
        let chunked = parsed.query["chunked_post"] == "1" || parsed.query["chunked_post"] == "true"
        let contentType = parsed.query["content_type"] ?? "application/octet-stream"
        let insecure = parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
        let req = buildHTTPOutputRequest(
            method: method,
            host: parsed.host,
            port: parsed.port,
            path: parsed.path,
            user: parsed.user,
            pass: parsed.pass,
            contentType: contentType,
            chunked: chunked,
            data: data
        )
        let resp = try await V14Protocols.runTLSExchange(
            host: parsed.host,
            port: parsed.port,
            sendData: req,
            readResponse: true,
            allowInsecure: insecure
        )
        let (code, line) = try parseHTTPStatusCode(resp)
        guard (200...299).contains(code) else {
            throw FFmpegError.mediaFailure("HTTPS \(method.uppercased()) \(parsed.path) rejected: \(line)")
        }
    }

    // MARK: - 3. `httpproxy://` Output Streaming via RFC 9110 CONNECT Tunnel

    public static func runHTTPProxyWrite(
        fd: Int32,
        targetHost: String,
        targetPort: UInt16,
        targetPath: String,
        method: String = "POST",
        authBase64: String? = nil,
        contentType: String = "application/octet-stream",
        chunked: Bool = false,
        data: Data
    ) throws {
        let connectReq = FFmpegProtocols.buildHTTPProxyConnect(
            host: targetHost, port: Int(targetPort), authBase64: authBase64)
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

        try runHTTPWrite(
            fd: fd,
            host: targetHost,
            port: targetPort,
            path: targetPath,
            method: method,
            contentType: contentType,
            chunked: chunked,
            data: data
        )
    }

    public static func writeHTTPProxy(uri: String, data: Data) throws {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "httpproxy", defaultPort: 8080)
        let targetRaw: String
        if let t = parsed.query["target"], !t.isEmpty {
            targetRaw = t
        } else if parsed.path.hasPrefix("/http://") || parsed.path.hasPrefix("/https://") {
            targetRaw = String(parsed.path.dropFirst())
        } else {
            throw FFmpegError.invalidArguments(
                "httpproxy:// output requires ?target=http://host:port/path (or /http://host:port/path)")
        }
        guard let targetURL = URL(string: targetRaw), let tHost = targetURL.host() else {
            throw FFmpegError.invalidArguments("Invalid httpproxy target URL '\(targetRaw)'")
        }
        let tPort = UInt16(targetURL.port ?? (targetURL.scheme == "https" ? 443 : 80))
        let tPath = targetURL.path.isEmpty ? "/" : targetURL.path
        let method = parsed.query["method"] ?? "POST"
        let chunked = parsed.query["chunked_post"] == "1" || parsed.query["chunked_post"] == "true"
        let contentType = parsed.query["content_type"] ?? "application/octet-stream"

        let authB64: String? =
            if let u = parsed.user {
                Data("\(u):\(parsed.pass ?? "")".utf8).base64EncodedString()
            } else {
                nil
            }

        let fd = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }
        try runHTTPProxyWrite(
            fd: fd,
            targetHost: tHost,
            targetPort: tPort,
            targetPath: tPath,
            method: method,
            authBase64: authB64,
            contentType: contentType,
            chunked: chunked,
            data: data
        )
    }

    // MARK: - 4 & 5. `gopher://` & `gophers://` Output Streaming (RFC 1436)

    /// Matches FFmpeg `libavformat/gopher.c`: writes selector + CRLF followed by raw payload bytes.
    public static func runGopherWrite(fd: Int32, path: String, data: Data) throws {
        let req = FFmpegProtocols.buildGopherRequest(selector: V14Protocols.gopherSelector(from: path))
        try writeAllFD(fd, data: req)
        if !data.isEmpty {
            try writeAllFD(fd, data: data)
        }
        _ = Darwin.shutdown(fd, SHUT_WR)
    }

    public static func writeGopher(uri: String, data: Data) throws {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "gopher", defaultPort: 70)
        let fd = try connectTCP(host: parsed.host, port: parsed.port)
        defer { Darwin.close(fd) }
        try runGopherWrite(fd: fd, path: parsed.path, data: data)
    }

    public static func writeGophers(uri: String, data: Data) async throws {
        let parsed = try V14Protocols.parseHostPortQuery(uri, scheme: "gophers", defaultPort: 70)
        let insecure = parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
        var payload = FFmpegProtocols.buildGopherRequest(selector: V14Protocols.gopherSelector(from: parsed.path))
        payload.append(data)
        _ = try await V14Protocols.runTLSExchange(
            host: parsed.host,
            port: parsed.port,
            sendData: payload,
            readResponse: false,
            allowInsecure: insecure
        )
    }
}
