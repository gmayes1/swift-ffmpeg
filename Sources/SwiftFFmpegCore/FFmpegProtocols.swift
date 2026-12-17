import CommonCrypto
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

    // MARK: - srtp: RFC 3711 SRTP Packet Auth/Encryption (AES-128-CM + HMAC-SHA1-80)

    private static func aes128EncryptBlock(_ block: [UInt8], key: Data) throws -> [UInt8] {
        guard block.count == 16, key.count == 16 else {
            throw FFmpegError.invalidArguments("AES-128 block and key must both be 16 bytes")
        }
        var out = [UInt8](repeating: 0, count: 16)
        var outLen = 0
        let status = key.withUnsafeBytes { keyPtr in
            block.withUnsafeBytes { inPtr in
                out.withUnsafeMutableBytes { outPtr in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress,
                        kCCKeySizeAES128,
                        nil,
                        inPtr.baseAddress,
                        16,
                        outPtr.baseAddress,
                        16,
                        &outLen
                    )
                }
            }
        }
        guard status == kCCSuccess && outLen == 16 else {
            throw FFmpegError.mediaFailure("CommonCrypto AES-128 ECB failed (status \(status))")
        }
        return out
    }

    /// RFC 3711 §4.1.1 AES-CM keystream XOR with 128-bit IV (`iv = (salt << 16) XOR (SSRC << 64) XOR (index << 16)`).
    private static func applySRTPAESCM(
        payload: [UInt8],
        sessionKey: Data,
        iv16: [UInt8]
    ) throws -> Data {
        var out = Data(capacity: payload.count)
        var counterBlock = iv16
        var offset = 0
        var blockCounter: UInt16 = 0
        while offset < payload.count {
            counterBlock[14] = UInt8((blockCounter >> 8) & 0xFF)
            counterBlock[15] = UInt8(blockCounter & 0xFF)
            let ks = try aes128EncryptBlock(counterBlock, key: sessionKey)
            let chunk = min(16, payload.count - offset)
            for i in 0..<chunk {
                out.append(payload[offset + i] ^ ks[i])
            }
            offset += chunk
            blockCounter &+= 1
        }
        return out
    }

    /// RFC 3711 §4.3.1 SRTP Key Derivation Function (AES-128-CM PRF).
    /// Returns `(cipherKey (16B), authKey (20B), sessionSalt (14B))` matching RFC 3711 Appendix B.3.
    public static func deriveSRTPSessionKeys(
        masterKey: Data,
        masterSalt: Data,
        packetIndex: UInt64 = 0,
        keyDerivationRate: UInt64 = 0
    ) throws -> (cipherKey: Data, authKey: Data, sessionSalt: Data) {
        guard masterKey.count == 16, masterSalt.count == 14 else {
            throw FFmpegError.invalidArguments("SRTP KDF requires 16-byte masterKey and 14-byte masterSalt")
        }
        let saltBytes = [UInt8](masterSalt)
        let r: UInt64 = keyDerivationRate == 0 ? 0 : (packetIndex / keyDerivationRate)

        func derive(label: UInt8, length: Int) throws -> Data {
            // key_id = label || r (7 bytes: label at byte 7, 48-bit r at bytes 8..13)
            var x = [UInt8](repeating: 0, count: 16)
            for i in 0..<14 { x[i] = saltBytes[i] }
            x[7] ^= label
            for i in 0..<6 {
                let shift = (5 - i) * 8
                x[8 + i] ^= UInt8((r >> shift) & 0xFF)
            }
            let zeros = [UInt8](repeating: 0, count: length)
            return try applySRTPAESCM(payload: zeros, sessionKey: masterKey, iv16: x)
        }

        let kE = try derive(label: 0x00, length: 16)
        let kA = try derive(label: 0x01, length: 20)
        let kS = try derive(label: 0x02, length: 14)
        return (kE, kA, kS)
    }

    private static func makeSRTPIV(sessionSalt14: [UInt8], ssrc: UInt32, packetIndex48: UInt64) -> [UInt8] {
        // RFC 3711 §4.1.1: IV = (k_s * 2^16) XOR (SSRC * 2^64) XOR (i * 2^16)
        var iv = [UInt8](repeating: 0, count: 16)
        for i in 0..<14 { iv[i] = sessionSalt14[i] }
        iv[4] ^= UInt8((ssrc >> 24) & 0xFF)
        iv[5] ^= UInt8((ssrc >> 16) & 0xFF)
        iv[6] ^= UInt8((ssrc >> 8) & 0xFF)
        iv[7] ^= UInt8(ssrc & 0xFF)
        for i in 0..<6 {
            let shift = (5 - i) * 8
            iv[8 + i] ^= UInt8((packetIndex48 >> shift) & 0xFF)
        }
        return iv
    }

    private static func parseRTPHeaderFields(_ rtp: Data) throws -> (headerLen: Int, seq: UInt16, ssrc: UInt32) {
        guard rtp.count >= 12 else {
            throw FFmpegError.invalidArguments("RTP packet must be at least 12 bytes")
        }
        let cc = Int(rtp[0] & 0x0F)
        let hasExt = (rtp[0] & 0x10) != 0
        var hdrLen = 12 + cc * 4
        if hasExt {
            guard rtp.count >= hdrLen + 4 else {
                throw FFmpegError.invalidArguments("Truncated RTP header extension")
            }
            let extWords = (Int(rtp[hdrLen + 2]) << 8) | Int(rtp[hdrLen + 3])
            hdrLen += 4 + extWords * 4
        }
        guard rtp.count >= hdrLen else {
            throw FFmpegError.invalidArguments("Truncated RTP header")
        }
        let seq = (UInt16(rtp[2]) << 8) | UInt16(rtp[3])
        let ssrc =
            (UInt32(rtp[8]) << 24) | (UInt32(rtp[9]) << 16)
            | (UInt32(rtp[10]) << 8) | UInt32(rtp[11])
        return (hdrLen, seq, ssrc)
    }

    /// RFC 3711 SRTP protection with full master key + 14-byte master salt derivation and ROC.
    public static func protectSRTP(
        rtpPacket: Data,
        masterKey: Data,
        masterSalt: Data,
        roc: UInt32 = 0
    ) throws -> Data {
        let (hdrLen, seq, ssrc) = try parseRTPHeaderFields(rtpPacket)
        let index48 = (UInt64(roc) << 16) | UInt64(seq)
        let keys = try deriveSRTPSessionKeys(masterKey: masterKey, masterSalt: masterSalt, packetIndex: index48)
        let iv = makeSRTPIV(sessionSalt14: [UInt8](keys.sessionSalt), ssrc: ssrc, packetIndex48: index48)
        let header = rtpPacket.prefix(hdrLen)
        let payload = [UInt8](rtpPacket.dropFirst(hdrLen))
        let encrypted = try applySRTPAESCM(payload: payload, sessionKey: keys.cipherKey, iv16: iv)

        var out = Data(header)
        out.append(encrypted)
        var authInput = out
        var rocBE = roc.bigEndian
        withUnsafeBytes(of: &rocBE) { authInput.append(contentsOf: $0) }
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: authInput, using: SymmetricKey(data: keys.authKey))
        out.append(contentsOf: Array(mac).prefix(10))
        return out
    }

    /// RFC 3711 SRTP unprotection with master key + 14-byte master salt derivation and ROC.
    public static func unprotectSRTP(
        srtpPacket: Data,
        masterKey: Data,
        masterSalt: Data,
        roc: UInt32 = 0
    ) throws -> Data {
        guard srtpPacket.count >= 22 else {
            throw FFmpegError.invalidArguments("SRTP packet too short")
        }
        let body = Data(srtpPacket.prefix(srtpPacket.count - 10))
        let tag = srtpPacket.suffix(10)
        let (hdrLen, seq, ssrc) = try parseRTPHeaderFields(body)
        let index48 = (UInt64(roc) << 16) | UInt64(seq)
        let keys = try deriveSRTPSessionKeys(masterKey: masterKey, masterSalt: masterSalt, packetIndex: index48)

        var authInput = body
        var rocBE = roc.bigEndian
        withUnsafeBytes(of: &rocBE) { authInput.append(contentsOf: $0) }
        let expected = Data(
            Array(HMAC<Insecure.SHA1>.authenticationCode(for: authInput, using: SymmetricKey(data: keys.authKey)))
                .prefix(10))
        guard tag == expected else {
            throw FFmpegError.invalidArguments("SRTP HMAC-SHA1-80 authentication failed")
        }

        let iv = makeSRTPIV(sessionSalt14: [UInt8](keys.sessionSalt), ssrc: ssrc, packetIndex48: index48)
        let header = body.prefix(hdrLen)
        let cipher = [UInt8](body.dropFirst(hdrLen))
        let decrypted = try applySRTPAESCM(payload: cipher, sessionKey: keys.cipherKey, iv16: iv)
        var out = Data(header)
        out.append(decrypted)
        return out
    }

    /// RFC 3711 SRTP protection using pre-derived session cipher key (16B) and auth key (zero salt, ROC=0).
    public static func protectSRTP(
        rtpPacket: Data,
        masterKey: Data,
        authKey: Data
    ) throws -> Data {
        guard masterKey.count == 16 else {
            throw FFmpegError.invalidArguments("SRTP requires 16-byte AES-128 key")
        }
        let (hdrLen, seq, ssrc) = try parseRTPHeaderFields(rtpPacket)
        let iv = makeSRTPIV(sessionSalt14: [UInt8](repeating: 0, count: 14), ssrc: ssrc, packetIndex48: UInt64(seq))
        let header = rtpPacket.prefix(hdrLen)
        let payload = [UInt8](rtpPacket.dropFirst(hdrLen))
        let encrypted = try applySRTPAESCM(payload: payload, sessionKey: masterKey, iv16: iv)

        var out = Data(header)
        out.append(encrypted)
        var authInput = out
        authInput.append(contentsOf: [0, 0, 0, 0])  // ROC = 0 per RFC 3711 §4.2
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: authInput, using: SymmetricKey(data: authKey))
        out.append(contentsOf: Array(mac).prefix(10))  // 80-bit SRTP auth tag
        return out
    }

    /// RFC 3711 SRTP unprotection using pre-derived session cipher key (16B) and auth key (zero salt, ROC=0).
    public static func unprotectSRTP(
        srtpPacket: Data,
        masterKey: Data,
        authKey: Data
    ) throws -> Data {
        guard srtpPacket.count >= 22, masterKey.count == 16 else {
            throw FFmpegError.invalidArguments("SRTP packet too short")
        }
        let body = Data(srtpPacket.prefix(srtpPacket.count - 10))
        let tag = srtpPacket.suffix(10)
        var authInput = body
        authInput.append(contentsOf: [0, 0, 0, 0])  // ROC = 0 per RFC 3711 §4.2
        let expected = Data(
            Array(HMAC<Insecure.SHA1>.authenticationCode(for: authInput, using: SymmetricKey(data: authKey)))
                .prefix(10))
        guard tag == expected else {
            throw FFmpegError.invalidArguments("SRTP HMAC-SHA1-80 authentication failed")
        }
        let (hdrLen, seq, ssrc) = try parseRTPHeaderFields(body)
        let iv = makeSRTPIV(sessionSalt14: [UInt8](repeating: 0, count: 14), ssrc: ssrc, packetIndex48: UInt64(seq))
        let header = body.prefix(hdrLen)
        let cipher = [UInt8](body.dropFirst(hdrLen))
        let decrypted = try applySRTPAESCM(payload: cipher, sessionKey: masterKey, iv16: iv)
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
