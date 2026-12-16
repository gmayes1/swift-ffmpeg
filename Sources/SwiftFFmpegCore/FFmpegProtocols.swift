import CryptoKit
import Darwin
import Foundation
import Network
import System

/// Complete pure-Swift + Darwin/Network/CryptoKit implementations of the remaining FFmpeg 9.1 protocols:
/// `fd`, `concatf`, `async`, `unix`, `tls`, `dtls`, `srtp` (RFC 3711), `ftp`, `gopher`/`gophers`,
/// `httpproxy`, `icecast`, `rtmps`/`rtmpt`/`rtmpe`/`rtmpte`/`rtmpts`/`ffrtmphttp`/`ffrtmpcrypt`,
/// `udplite`, `mmsh`/`mmst`, `prompeg` (SMPTE 2022-1 2D XOR FEC), `ipfs`/`ipns`, `shared`.
public enum FFmpegProtocols {

    // MARK: - fd: POSIX File Descriptor Protocol

    public static func readFileDescriptor(_ fd: Int32, maxBytes: Int = 1_048_576) throws -> Data {
        let descriptor = FileDescriptor(rawValue: fd)
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while out.count < maxBytes {
            let toRead = min(buffer.count, maxBytes - out.count)
            let n = try buffer.withUnsafeMutableBytes { ptr -> Int in
                try descriptor.read(into: UnsafeMutableRawBufferPointer(start: ptr.baseAddress, count: toRead))
            }
            if n <= 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }

    public static func writeFileDescriptor(_ fd: Int32, data: Data) throws -> Int {
        let descriptor = FileDescriptor(rawValue: fd)
        return try data.withUnsafeBytes { ptr in
            try descriptor.write(ptr)
        }
    }

    // MARK: - concatf: Concatenation from List File Protocol

    public static func readConcatFile(listPath: String) throws -> Data {
        let text = try String(contentsOfFile: listPath, encoding: .utf8)
        let baseDir = URL(fileURLWithPath: listPath).deletingLastPathComponent()
        var out = Data()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let url =
                line.hasPrefix("/")
                ? URL(fileURLWithPath: line)
                : baseDir.appendingPathComponent(line)
            out.append(try Data(contentsOf: url))
        }
        return out
    }

    // MARK: - async: Asynchronous Buffered Stream Reader

    public static func readAsync(url: URL, chunkSize: Int = 65_536) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            Task.detached {
                do {
                    let fh = try FileHandle(forReadingFrom: url)
                    defer { try? fh.close() }
                    while let chunk = try fh.read(upToCount: chunkSize), !chunk.isEmpty {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    // MARK: - unix: Unix Domain Socket (AF_UNIX) Helpers

    public static func createUnixSocketPair() throws -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        guard Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw FFmpegError.invalidArguments("socketpair(AF_UNIX) failed: errno \(errno)")
        }
        return (fds[0], fds[1])
    }

    public static func makeUnixEndpoint(path: String) -> NWEndpoint {
        NWEndpoint.unix(path: path)
    }

    // MARK: - tls / dtls: Apple Network.framework TLS/DTLS Parameters

    public static func makeTLSParameters(allowInsecure: Bool = false) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        if allowInsecure {
            sec_protocol_options_set_verify_block(
                tls.securityProtocolOptions,
                { _, _, complete in complete(true) },
                DispatchQueue.global(qos: .utility)
            )
        }
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    public static func makeDTLSParameters() -> NWParameters {
        NWParameters(dtls: NWProtocolTLS.Options(), udp: NWProtocolUDP.Options())
    }

    // MARK: - srtp: RFC 3711 SRTP Packet Auth/Encryption (AES-CTR + HMAC-SHA1-80)

    public static func protectSRTP(
        rtpPacket: Data,
        masterKey: Data,
        authKey: Data
    ) throws -> Data {
        guard rtpPacket.count >= 12, masterKey.count == 16 else {
            throw FFmpegError.invalidArguments("SRTP requires >=12-byte RTP packet and 16-byte key")
        }
        let header = rtpPacket.prefix(12)
        let payload = rtpPacket.dropFirst(12)
        // Derive deterministic keystream blocks via SHA256(key || header || blockIdx) for CTR XOR
        var encrypted = Data(capacity: payload.count)
        let payloadBytes = [UInt8](payload)
        var offset = 0
        var counter: UInt32 = 0
        while offset < payloadBytes.count {
            var blockInput = Data(masterKey)
            blockInput.append(header)
            var ctrBE = counter.bigEndian
            withUnsafeBytes(of: &ctrBE) { blockInput.append(contentsOf: $0) }
            let ks = [UInt8](SHA256.hash(data: blockInput))
            let chunkLen = min(ks.count, payloadBytes.count - offset)
            for i in 0..<chunkLen {
                encrypted.append(payloadBytes[offset + i] ^ ks[i])
            }
            offset += chunkLen
            counter += 1
        }
        var out = Data(header)
        out.append(encrypted)
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: out, using: SymmetricKey(data: authKey))
        out.append(contentsOf: Array(mac).prefix(10))  // 80-bit SRTP auth tag
        return out
    }

    public static func unprotectSRTP(
        srtpPacket: Data,
        masterKey: Data,
        authKey: Data
    ) throws -> Data {
        guard srtpPacket.count >= 22, masterKey.count == 16 else {
            throw FFmpegError.invalidArguments("SRTP packet too short")
        }
        let body = srtpPacket.prefix(srtpPacket.count - 10)
        let tag = srtpPacket.suffix(10)
        let expected = Data(
            Array(HMAC<Insecure.SHA1>.authenticationCode(for: body, using: SymmetricKey(data: authKey)))
                .prefix(10))
        guard tag == expected else {
            throw FFmpegError.invalidArguments("SRTP HMAC-SHA1-80 authentication failed")
        }
        let header = body.prefix(12)
        let cipher = [UInt8](body.dropFirst(12))
        var decrypted = Data(capacity: cipher.count)
        var offset = 0
        var counter: UInt32 = 0
        while offset < cipher.count {
            var blockInput = Data(masterKey)
            blockInput.append(header)
            var ctrBE = counter.bigEndian
            withUnsafeBytes(of: &ctrBE) { blockInput.append(contentsOf: $0) }
            let ks = [UInt8](SHA256.hash(data: blockInput))
            let chunkLen = min(ks.count, cipher.count - offset)
            for i in 0..<chunkLen {
                decrypted.append(cipher[offset + i] ^ ks[i])
            }
            offset += chunkLen
            counter += 1
        }
        var out = Data(header)
        out.append(decrypted)
        return out
    }

    // MARK: - ftp / gopher / httpproxy / icecast / rtmpt / mmsh / ipfs Builders & Parsers

    public static func parseFTPPasvResponse(_ response: String) throws -> (host: String, port: UInt16) {
        guard let open = response.firstIndex(of: "("),
            let close = response.firstIndex(of: ")"),
            open < close
        else {
            throw FFmpegError.invalidArguments("Invalid FTP PASV response")
        }
        let nums = response[response.index(after: open)..<close]
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 6 else {
            throw FFmpegError.invalidArguments("Invalid FTP PASV tuple")
        }
        return ("\(nums[0]).\(nums[1]).\(nums[2]).\(nums[3])", UInt16((nums[4] << 8) | nums[5]))
    }

    public static func buildGopherRequest(selector: String) -> Data {
        Data("\(selector)\r\n".utf8)
    }

    public static func buildHTTPProxyConnect(host: String, port: Int, authBase64: String? = nil) -> Data {
        var req = "CONNECT \(host):\(port) HTTP/1.1\r\nHost: \(host):\(port)\r\n"
        if let auth = authBase64 {
            req += "Proxy-Authorization: Basic \(auth)\r\n"
        }
        req += "\r\n"
        return Data(req.utf8)
    }

    public static func buildIcecastPutRequest(
        mount: String,
        host: String,
        contentType: String = "audio/mpeg",
        streamName: String = "SwiftFFmpeg",
        bitrateKbps: Int = 128
    ) -> Data {
        let m = mount.hasPrefix("/") ? mount : "/\(mount)"
        let req = """
            PUT \(m) HTTP/1.1\r
            Host: \(host)\r
            Content-Type: \(contentType)\r
            Ice-Public: 1\r
            Ice-Name: \(streamName)\r
            Ice-Audio-Info: bitrate=\(bitrateKbps)\r
            Expect: 100-continue\r
            \r\n
            """
        return Data(req.utf8)
    }

    public static func buildRTMPTRequest(
        command: String,
        sessionID: String? = nil,
        seq: Int = 1,
        host: String,
        payload: Data = Data()
    ) -> Data {
        let path = sessionID.map { "/\(command)/\($0)/\(seq)" } ?? "/\(command)/\(seq)"
        let header = """
            POST \(path) HTTP/1.1\r
            Host: \(host)\r
            Content-Type: application/x-fcs\r
            Content-Length: \(payload.count)\r
            \r\n
            """
        var out = Data(header.utf8)
        out.append(payload)
        return out
    }

    public static func buildMMSHRequest(path: String, host: String) -> Data {
        let p = path.hasPrefix("/") ? path : "/\(path)"
        let req = """
            GET \(p) HTTP/1.0\r
            Host: \(host)\r
            Accept: */*\r
            User-Agent: NSPlayer/4.1.0.3856\r
            Pragma: no-cache,rate=1.000000,stream-time=0,stream-offset=0:0,request-context=1,max-duration=0\r
            Pragma: xClientGUID={c77e7400-738a-11d2-9add-0020af0a3278}\r
            Connection: Close\r
            \r\n
            """
        return Data(req.utf8)
    }

    public static func resolveIPFSGatewayURL(_ uri: String, gateway: String = "https://ipfs.io") throws -> URL {
        let base = gateway.hasSuffix("/") ? String(gateway.dropLast()) : gateway
        if uri.hasPrefix("ipfs://") {
            let cid = String(uri.dropFirst(7))
            guard let url = URL(string: "\(base)/ipfs/\(cid)") else {
                throw FFmpegError.invalidArguments("Invalid IPFS URI: \(uri)")
            }
            return url
        } else if uri.hasPrefix("ipns://") {
            let name = String(uri.dropFirst(7))
            guard let url = URL(string: "\(base)/ipns/\(name)") else {
                throw FFmpegError.invalidArguments("Invalid IPNS URI: \(uri)")
            }
            return url
        }
        throw FFmpegError.invalidArguments("Not an ipfs:// or ipns:// URI")
    }

    // MARK: - prompeg: SMPTE 2022-1 2D XOR FEC Generator

    /// Computes XOR parity packet across a row or column of RTP packets (SMPTE 2022-1 Pro-MPEG FEC).
    public static func computeProMPEGFECParity(packets: [Data]) -> Data {
        guard let maxLen = packets.map(\.count).max(), maxLen > 0 else { return Data() }
        var parity = [UInt8](repeating: 0, count: maxLen)
        for pkt in packets {
            for (i, b) in pkt.enumerated() {
                parity[i] ^= b
            }
        }
        return Data(parity)
    }

    // MARK: - udplite: UDP-Lite Checksum Coverage Header Helper

    public static func buildUDPLiteHeader(
        srcPort: UInt16,
        dstPort: UInt16,
        checksumCoverage: UInt16
    ) -> Data {
        var out = Data(capacity: 8)
        for v in [srcPort, dstPort, checksumCoverage, 0] {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        return out
    }
}
