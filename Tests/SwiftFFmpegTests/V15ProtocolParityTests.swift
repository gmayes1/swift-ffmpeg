import Darwin
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.5 Protocol Parity (HTTP/HTTPS/Proxy/Gopher Out, RTMP/RTMPS/RTMPT/RTMPE, DTLS, UDP-Lite, MMSH, MMST, Shared)")
struct V15ProtocolParityTests {

    // MARK: - Socket Test Helpers

    private static func readLine(_ fd: Int32) -> String {
        var bytes: [UInt8] = []
        var b: UInt8 = 0
        while bytes.count < 8192 {
            let n = Darwin.recv(fd, &b, 1, 0)
            if n <= 0 { break }
            bytes.append(b)
            if b == 0x0A { break }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func sendAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private static func readAll(_ fd: Int32) -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    private static func bindLoopbackTCPListener() throws -> (fd: Int32, port: UInt16) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FFmpegError.mediaFailure("socket failed") }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        _ = inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw FFmpegError.mediaFailure("bind/listen failed")
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &len)
            }
        }
        return (fd, UInt16(bigEndian: bound.sin_port))
    }

    // MARK: - 1. Registration & URI Parsing Audit

    @Test("All v1.5 protocols are registered in ProtocolIO and Capabilities (100% FFmpeg 9.1 native protocols)")
    func protocolRegistrationAndURIParsing() throws {
        let expectedNewInputs = [
            "dtls", "ffrtmpcrypt", "ffrtmphttp", "mmsh", "mmst",
            "rtmp", "rtmpe", "rtmps", "rtmpt", "rtmpte", "rtmpts", "shared", "udplite",
        ]
        for p in expectedNewInputs {
            #expect(ProtocolIO.supportedInputProtocols.contains(p), "Missing input protocol: \(p)")
        }

        let expectedNewOutputs = [
            "dtls", "ffrtmpcrypt", "ffrtmphttp", "gopher", "gophers",
            "http", "httpproxy", "https", "rtmp", "rtmpe", "rtmps",
            "rtmpt", "rtmpte", "rtmpts", "udplite",
        ]
        for p in expectedNewOutputs {
            #expect(ProtocolIO.supportedOutputProtocols.contains(p), "Missing output protocol: \(p)")
            #expect(ProtocolIO.isInterceptedOutputProtocol("\(p)://127.0.0.1:9999/live/test"))
        }

        let rtmps = try RTMPProtocol.parseURI("rtmps://live.example.com/app/stream_key?verify=0")
        #expect(rtmps.scheme == .rtmps && rtmps.port == 443 && rtmps.app == "app" && rtmps.streamName == "stream_key")
        #expect(rtmps.allowInsecureTLS)

        let rtmpe = try RTMPProtocol.parseURI("rtmpe://127.0.0.1:19350/live/enc")
        #expect(rtmpe.scheme.usesEncryption && !rtmpe.scheme.usesHTTP && rtmpe.port == 19350)

        let rtmpts = try RTMPProtocol.parseURI("rtmpts://tunnel.example/live/s1")
        #expect(rtmpts.scheme.usesHTTP && rtmpts.scheme.usesTLS && rtmpts.port == 443)
    }

    // MARK: - 2. HTTP / HTTPS / HTTPProxy / Gopher Output Protocols

    @Test("HTTP PUT/POST (Content-Length & RFC 9112 chunked), HTTPProxy CONNECT output, and Gopher output")
    func httpProxyAndGopherOutputWire() async throws {
        // 1. RFC 9112 chunked body round-trip
        let rawBody = Data("CHUNKED-MEDIA-STREAM-PAYLOAD-".utf8) + Data((0..<500).map { UInt8($0 & 0xFF) })
        let chunked = V15HTTPAndGopherProtocols.encodeHTTPChunkedBody(rawBody, chunkSize: 64)
        let decoded = try V15HTTPAndGopherProtocols.decodeHTTPChunkedBody(chunked)
        #expect(decoded == rawBody)

        // 2. HTTP PUT chunked with 100 Continue + 200 OK over socketpair
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let serverTask = Task.detached { () -> (headers: String, body: Data) in
                defer { Darwin.close(serverFD) }
                var buf = Data()
                var tmp = [UInt8](repeating: 0, count: 4096)
                let sep = Data("\r\n\r\n".utf8)
                let endChunk = Data("0\r\n\r\n".utf8)
                while buf.range(of: endChunk) == nil {
                    let n = Darwin.recv(serverFD, &tmp, tmp.count, 0)
                    if n <= 0 { break }
                    buf.append(contentsOf: tmp[0..<n])
                }
                Self.sendAll(
                    serverFD, Data("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
                guard let range = buf.range(of: sep) else { return ("", Data()) }
                return (String(decoding: buf[..<range.lowerBound], as: UTF8.self), Data(buf[range.upperBound...]))
            }
            try V15HTTPAndGopherProtocols.runHTTPWrite(
                fd: clientFD, host: "upload.test", port: 8080, path: "/ingest/clip.ts",
                method: "PUT", user: "pub", pass: "pw", contentType: "video/mp2t",
                chunked: true, chunkSize: 100, data: rawBody)
            Darwin.close(clientFD)
            let captured = await serverTask.value
            #expect(captured.headers.hasPrefix("PUT /ingest/clip.ts HTTP/1.1"))
            #expect(captured.headers.contains("Transfer-Encoding: chunked"))
            #expect(captured.headers.contains("Authorization: Basic "))
            #expect(try V15HTTPAndGopherProtocols.decodeHTTPChunkedBody(captured.body) == rawBody)
        }

        // 3. HTTPProxy CONNECT tunnel + POST output
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let postPayload = Data("PROXIED-OUTPUT-MEDIA-BYTES".utf8)
            let serverTask = Task.detached { () -> String in
                defer { Darwin.close(serverFD) }
                let connectLine = Self.readLine(serverFD)
                while true {
                    let h = Self.readLine(serverFD)
                    if h == "\r\n" || h == "\n" || h.isEmpty { break }
                }
                Self.sendAll(serverFD, Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8))
                var reqBuf = Data()
                var tmp = [UInt8](repeating: 0, count: 4096)
                let sep = Data("\r\n\r\n".utf8)
                while true {
                    let n = Darwin.recv(serverFD, &tmp, tmp.count, 0)
                    if n <= 0 { break }
                    reqBuf.append(contentsOf: tmp[0..<n])
                    if let r = reqBuf.range(of: sep), reqBuf.count - r.upperBound >= postPayload.count { break }
                }
                Self.sendAll(serverFD, Data("HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n".utf8))
                return connectLine + String(decoding: reqBuf, as: UTF8.self)
            }
            try V15HTTPAndGopherProtocols.runHTTPProxyWrite(
                fd: clientFD, targetHost: "origin.test", targetPort: 80, targetPath: "/push",
                method: "POST", authBase64: "dXNlcjpwYXNz", data: postPayload)
            Darwin.close(clientFD)
            let log = await serverTask.value
            #expect(log.contains("CONNECT origin.test:80 HTTP/1.1"))
            #expect(log.contains("POST /push HTTP/1.1"))
            #expect(log.contains("PROXIED-OUTPUT-MEDIA-BYTES"))
        }

        // 4. Gopher output wire write
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let gopherOut = Data("GOPHER-UPLOADED-PCM-BYTES".utf8)
            let serverTask = Task.detached { () -> Data in
                defer { Darwin.close(serverFD) }
                return Self.readAll(serverFD)
            }
            try V15HTTPAndGopherProtocols.runGopherWrite(fd: clientFD, path: "/9/upload.bin", data: gopherOut)
            Darwin.close(clientFD)
            let received = await serverTask.value
            #expect(received == Data("/upload.bin\r\n".utf8) + gopherOut)
        }

        // 5. End-to-end TranscodePipeline -> http://127.0.0.1:<port>/out.s16le?method=PUT&chunked_post=1
        do {
            let (listenFD, port) = try Self.bindLoopbackTCPListener()
            let serverTask = Task.detached { () -> Data in
                defer { Darwin.close(listenFD) }
                let connFD = Darwin.accept(listenFD, nil, nil)
                guard connFD >= 0 else { return Data() }
                defer { Darwin.close(connFD) }
                var buf = Data()
                var tmp = [UInt8](repeating: 0, count: 4096)
                let endChunk = Data("0\r\n\r\n".utf8)
                while buf.range(of: endChunk) == nil {
                    let n = Darwin.recv(connFD, &tmp, tmp.count, 0)
                    if n <= 0 { break }
                    buf.append(contentsOf: tmp[0..<n])
                }
                Self.sendAll(connFD, Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
                let sep = Data("\r\n\r\n".utf8)
                guard let r = buf.range(of: sep) else { return Data() }
                return (try? V15HTTPAndGopherProtocols.decodeHTTPChunkedBody(Data(buf[r.upperBound...]))) ?? Data()
            }
            var job = TranscodeJob(
                inputPath: "sine=f=440:r=8000:d=0.05",
                outputPath: "http://127.0.0.1:\(port)/live.s16le?method=PUT&chunked_post=1")
            job.inputFormat = "lavfi"
            job.outputFormat = "s16le"
            job.overwriteExisting = true
            try await TranscodePipeline.run(job: job)
            let uploaded = await serverTask.value
            #expect(uploaded.count == 800)  // 0.05s * 8000Hz * 2 bytes
        }
    }

    // MARK: - 3. RTMP 1.0, AMF0, Chunking, RTMPE (DH + RC4) & RTMPT HTTP Tunnel

    private static func runMockRTMPServer(
        session: RTMPProtocol.RTMPChunkSession,
        mode: String,
        playTags: [FLVContainer.Tag] = []
    ) async throws -> [RTMPProtocol.RTMPMessage] {
        _ = try await RTMPProtocol.performServerHandshake(session: session)
        var receivedMedia: [RTMPProtocol.RTMPMessage] = []

        while true {
            let msg: RTMPProtocol.RTMPMessage
            do {
                msg = try await session.receiveMessage(handleControl: true)
            } catch {
                break
            }
            if msg.messageTypeID == 8 || msg.messageTypeID == 9 || msg.messageTypeID == 18 {
                receivedMedia.append(msg)
                continue
            }
            guard msg.messageTypeID == 20 else { continue }
            let vals = try RTMPProtocol.decodeAMF0(msg.payload)
            let cmd = vals.first?.stringValue ?? ""
            let txn = vals.count >= 2 ? (vals[1].numberValue ?? 0) : 0

            switch cmd {
            case "connect":
                try await session.sendSetChunkSize(4096)
                try await session.sendCommand([
                    .string("_result"), .number(txn),
                    .object([("fmsVer", .string("FMS/3,5,7,7009"))]),
                    .object([("level", .string("status")), ("code", .string("NetConnection.Connect.Success"))]),
                ])
            case "createStream":
                try await session.sendCommand([.string("_result"), .number(txn), .null, .number(1)])
            case "publish":
                try await session.sendCommand(
                    [
                        .string("onStatus"), .number(0), .null,
                        .object([("level", .string("status")), ("code", .string("NetStream.Publish.Start"))]),
                    ],
                    streamID: 1, csid: 5
                )
            case "play":
                try await session.sendCommand(
                    [
                        .string("onStatus"), .number(0), .null,
                        .object([("level", .string("status")), ("code", .string("NetStream.Play.Start"))]),
                    ],
                    streamID: 1, csid: 5
                )
                for tag in playTags {
                    try await session.sendMessage(
                        RTMPProtocol.RTMPMessage(
                            chunkStreamID: tag.type == 9 ? 6 : 4,
                            timestamp: tag.timestampMillis,
                            messageTypeID: tag.type,
                            messageStreamID: 1,
                            payload: tag.payload
                        ))
                }
                try await session.sendCommand(
                    [
                        .string("onStatus"), .number(0), .null,
                        .object([("level", .string("status")), ("code", .string("NetStream.Play.Stop"))]),
                    ],
                    streamID: 1, csid: 5
                )
                return receivedMedia
            case "deleteStream":
                if mode == "publish" { return receivedMedia }
            default:
                break
            }
        }
        return receivedMedia
    }

    @Test("AMF0 codec, 1024-bit DH + RC4-128 RTMPE crypto, and plain/encrypted/tunneled RTMP Publish & Play")
    func rtmpFullFamilyParity() async throws {
        // 1. AMF0 round-trip across all types
        let amfValues: [RTMPProtocol.AMF0Value] = [
            .string("connect"),
            .number(1.0),
            .boolean(true),
            .null,
            .undefined,
            .object([
                ("app", .string("live")), ("width", .number(1920)),
                ("nested", .strictArray([.number(1), .boolean(false)])),
            ]),
            .ecmaArray([("duration", .number(12.5))]),
            .date(1_700_000_000_000.0, 0),
        ]
        let amfEncoded = RTMPProtocol.encodeAMF0(amfValues)
        let amfDecoded = try RTMPProtocol.decodeAMF0(amfEncoded)
        #expect(amfDecoded == amfValues)

        // 2. 1024-bit RFC 2409 DH key exchange + RC4-128 with 1536-byte drop
        let alice = RTMPProtocol.generateRTMPDHKeyPair()
        let bob = RTMPProtocol.generateRTMPDHKeyPair()
        let secretA = RTMPProtocol.computeRTMPDHSharedSecret(
            peerPublicKeyBytes: bob.publicKeyBytes, privateKey: alice.privateKey)
        let secretB = RTMPProtocol.computeRTMPDHSharedSecret(
            peerPublicKeyBytes: alice.publicKeyBytes, privateKey: bob.privateKey)
        #expect(secretA.count == 128 && secretA == secretB)

        let c1 = RTMPProtocol.buildRTMPEC1(dhKeyPair: alice, scheme: 1)
        let validatedC1 = try RTMPProtocol.validateRTMPHandshakeBlock(c1, isServerBlock: false)
        #expect(validatedC1.dhPublicKey == alice.publicKeyBytes)
        var badC1 = c1
        badC1[20] ^= 0xFF
        #expect(throws: FFmpegError.self) {
            _ = try RTMPProtocol.validateRTMPHandshakeBlock(badC1, isServerBlock: false)
        }

        let (c2sEnc, s2cDec) = RTMPProtocol.deriveRTMPERC4Ciphers(
            sharedSecret: secretA, clientPublicKey: alice.publicKeyBytes, serverPublicKey: bob.publicKeyBytes)
        var enc = c2sEnc
        var dec = c2sEnc
        _ = s2cDec
        let plain = Data("RTMPE-ENCRYPTED-MEDIA-FRAME-0123456789".utf8)
        let cipher = enc.process(plain)
        #expect(cipher != plain)
        #expect(dec.process(cipher) == plain)

        // Sample FLV payload with audio + video tags (> 128 bytes to exercise multi-chunk framing)
        let videoTag = FLVContainer.Tag(
            type: 9, timestampMillis: 40,
            payload: Data([0x17, 0x01, 0x00, 0x00, 0x00]) + Data(repeating: 0xAB, count: 320))
        let audioTag = FLVContainer.Tag(
            type: 8, timestampMillis: 60, payload: Data([0xAF, 0x01]) + Data(repeating: 0xCD, count: 200))
        let sampleFLV = FLVContainer.encodeFLV(hasVideo: true, hasAudio: true, tags: [videoTag, audioTag])

        // 3. Plain RTMP Publish & Play over POSIX socketpair
        for encrypted in [false, true] {
            // Publish
            do {
                let (cFD, sFD) = try FFmpegProtocols.createUnixSocketPair()
                let serverTransport = RTMPProtocol.POSIXSocketRTMPTransport(fd: sFD, closeOnDeinit: true)
                let clientTransport = RTMPProtocol.POSIXSocketRTMPTransport(fd: cFD, closeOnDeinit: true)
                let serverSession = RTMPProtocol.RTMPChunkSession(transport: serverTransport)
                let serverTask = Task.detached {
                    try await Self.runMockRTMPServer(session: serverSession, mode: "publish")
                }
                try await RTMPProtocol.runPublish(
                    transport: clientTransport, app: "live", streamName: "cam1",
                    tcUrl: "rtmp://127.0.0.1:1935/live", encrypted: encrypted, data: sampleFLV)
                await clientTransport.close()
                let published = try await serverTask.value
                #expect(published.count == 2)
                #expect(published[0].messageTypeID == 9 && published[0].payload == videoTag.payload)
                #expect(published[1].messageTypeID == 8 && published[1].payload == audioTag.payload)
            }

            // Play -> produces valid FLV container bytes
            do {
                let (cFD, sFD) = try FFmpegProtocols.createUnixSocketPair()
                let serverTransport = RTMPProtocol.POSIXSocketRTMPTransport(fd: sFD, closeOnDeinit: true)
                let clientTransport = RTMPProtocol.POSIXSocketRTMPTransport(fd: cFD, closeOnDeinit: true)
                let serverSession = RTMPProtocol.RTMPChunkSession(transport: serverTransport)
                let serverTask = Task.detached {
                    try await Self.runMockRTMPServer(
                        session: serverSession, mode: "play", playTags: [videoTag, audioTag])
                }
                let flvBytes = try await RTMPProtocol.runPlay(
                    transport: clientTransport, app: "live", streamName: "cam1",
                    tcUrl: "rtmp://127.0.0.1:1935/live", encrypted: encrypted)
                await clientTransport.close()
                _ = try await serverTask.value

                let dir = try TestFixtures.makeTempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let flvURL = dir.appending(component: "played.flv")
                try flvBytes.write(to: flvURL)
                let parsed = try FLVContainer.parse(url: flvURL)
                #expect(parsed.hasVideo && parsed.hasAudio && parsed.tags.count == 2)
                #expect(parsed.tags[0].payload == videoTag.payload)
                #expect(parsed.tags[1].payload == audioTag.payload)
            }
        }

        // 4. RTMPT / FFRTMPHTTP HTTP-tunneled transport test (/open/1, /send, /idle, /close)
        do {
            let (bridgeClient, bridgeServer) = try FFmpegProtocols.createUnixSocketPair()
            let serverTransport = RTMPProtocol.POSIXSocketRTMPTransport(fd: bridgeServer, closeOnDeinit: true)
            let serverSession = RTMPProtocol.RTMPChunkSession(transport: serverTransport)
            let serverTask = Task.detached {
                try await Self.runMockRTMPServer(session: serverSession, mode: "play", playTags: [videoTag, audioTag])
            }

            // Make bridgeClient non-blocking for HTTP tunnel draining
            let flags = fcntl(bridgeClient, F_GETFL, 0)
            _ = fcntl(bridgeClient, F_SETFL, flags | O_NONBLOCK)
            defer { Darwin.close(bridgeClient) }

            let rtmpt = RTMPProtocol.RTMPTTransport(host: "127.0.0.1:80") { rawReq in
                let sep = Data("\r\n\r\n".utf8)
                let reqStr = String(decoding: rawReq, as: UTF8.self)
                let body: Data = rawReq.range(of: sep).map { Data(rawReq[$0.upperBound...]) } ?? Data()

                if reqStr.hasPrefix("POST /open/1 ") {
                    return Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-fcs\r\n\r\nsess42\n".utf8)
                }
                if reqStr.hasPrefix("POST /close/") {
                    return Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-fcs\r\n\r\n\u{00}".utf8)
                }
                if reqStr.hasPrefix("POST /send/") && !body.isEmpty {
                    // Blocking-style send to bridgeClient
                    var sent = 0
                    while sent < body.count {
                        let n = body.withUnsafeBytes { raw in
                            Darwin.send(bridgeClient, raw.baseAddress!.advanced(by: sent), body.count - sent, 0)
                        }
                        if n > 0 { sent += n } else { try await Task.sleep(for: .milliseconds(1)) }
                    }
                }
                // Wait briefly for server bytes to arrive and return with 1-byte polling interval prefix
                try await Task.sleep(for: .milliseconds(5))
                var respBytes = Data([0x01])  // polling interval byte
                var tmp = [UInt8](repeating: 0, count: 8192)
                while true {
                    let n = Darwin.recv(bridgeClient, &tmp, tmp.count, 0)
                    if n > 0 { respBytes.append(contentsOf: tmp[0..<n]) } else { break }
                }
                return Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-fcs\r\n\r\n".utf8) + respBytes
            }

            let flvBytes = try await RTMPProtocol.runPlay(
                transport: rtmpt, app: "live", streamName: "tunnel1",
                tcUrl: "rtmpt://127.0.0.1:80/live", encrypted: false)
            await rtmpt.close()
            _ = try await serverTask.value
            #expect(flvBytes.starts(with: Data([0x46, 0x4C, 0x56, 0x01])))
            #expect(flvBytes.count > videoTag.payload.count + audioTag.payload.count)
        }
    }

    // MARK: - 4. DTLS 1.2, RFC 3828 UDP-Lite, MMSH (MS-WMSP), MMST (MS-MMSP) & Shared Block Cache

    @Test("DTLS 1.2 record codec & RFC 3828 UDP-Lite partial-checksum verification + live loopback")
    func dtlsAndUDPLiteParity() async throws {
        // 1. DTLS 1.2 Record Layer & use_srtp extension
        let payload = Data("DTLS-1.2-APPLICATION-PAYLOAD".utf8)
        let rec = V15StreamingAndCacheProtocols.DTLSRecord(
            contentType: V15StreamingAndCacheProtocols.DTLSRecord.contentTypeApplicationData,
            epoch: 2,
            sequenceNumber: 0x0001_0203_0405,
            fragment: payload
        )
        let encodedRec = rec.encode()
        #expect(encodedRec.count == 13 + payload.count)
        let decodedRec = try V15StreamingAndCacheProtocols.DTLSRecord.decode(encodedRec)
        #expect(decodedRec == rec)

        let useSRTP = V15StreamingAndCacheProtocols.encodeDTLSUseSRTPExtension(profiles: [0x0001, 0x0002])
        #expect(useSRTP.prefix(2) == Data([0x00, 0x0E]))
        let dtlsParams = V15StreamingAndCacheProtocols.makeDTLSParameters(allowInsecure: true, mtu: 1200)
        #expect(dtlsParams.defaultProtocolStack.transportProtocol != nil)

        // 2. RFC 3828 UDP-Lite partial checksum coverage proof
        let srcIP: [UInt8] = [127, 0, 0, 1]
        let dstIP: [UInt8] = [127, 0, 0, 1]
        let udpPayload = Data("HEADER01-UNPROTECTED-VIDEO-PAYLOAD-BYTES".utf8)
        // Coverage = 16 bytes (8-byte UDP-Lite header + first 8 bytes of payload)
        let udpLitePkt = try V15StreamingAndCacheProtocols.encodeUDPLitePacket(
            srcIPv4: srcIP, dstIPv4: dstIP, srcPort: 5000, dstPort: 5004, coverage: 16, payload: udpPayload)
        let verified = try V15StreamingAndCacheProtocols.verifyUDPLitePacket(
            srcIPv4: srcIP, dstIPv4: dstIP, packet: udpLitePkt)
        #expect(verified.srcPort == 5000 && verified.dstPort == 5004 && verified.coverage == 16)
        #expect(verified.payload == udpPayload)

        // Flip a byte BEYOND coverage (byte 24): RFC 3828 must STILL verify!
        var flippedTail = udpLitePkt
        flippedTail[24] ^= 0xFF
        _ = try V15StreamingAndCacheProtocols.verifyUDPLitePacket(
            srcIPv4: srcIP, dstIPv4: dstIP, packet: flippedTail)

        // Flip a byte INSIDE coverage (byte 10): RFC 3828 must REJECT!
        var flippedCovered = udpLitePkt
        flippedCovered[10] ^= 0x01
        #expect(throws: FFmpegError.self) {
            _ = try V15StreamingAndCacheProtocols.verifyUDPLitePacket(
                srcIPv4: srcIP, dstIPv4: dstIP, packet: flippedCovered)
        }

        // 3. Live loopback UDP-Lite datagram transfer on 127.0.0.1
        let probeFD = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = 0
        _ = inet_pton(AF_INET, "127.0.0.1", &bindAddr.sin_addr)
        _ = withUnsafePointer(to: &bindAddr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(probeFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bindAddr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(probeFD, $0, &len) }
        }
        let port = UInt16(bigEndian: bindAddr.sin_port)
        Darwin.close(probeFD)

        let wireMsg = Data("UDPLITE-LOOPBACK-MEDIA-PACKET-123456".utf8)
        let readerTask = Task.detached {
            try V15StreamingAndCacheProtocols.readUDPLite(
                uri: "udplite://127.0.0.1:\(port)?udplite_coverage=16&timeout=400000")
        }
        try await Task.sleep(for: .milliseconds(40))
        try V15StreamingAndCacheProtocols.writeUDPLite(
            uri: "udplite://127.0.0.1:\(port)?udplite_coverage=16", data: wireMsg)
        let got = try await readerTask.value
        #expect(got == wireMsg)
    }

    @Test("MMSH (MS-WMSP) and MMST (MS-MMSP) real handshakes reassemble valid ASF streams")
    func mmshAndMMSTParity() async throws {
        // Minimal valid ASF Header Object (GUID + 30-byte header) + 2 data packets
        var hdrBuf = Data(V15StreamingAndCacheProtocols.asfHeaderObjectGUID)
        var hdrSize = UInt64(30).littleEndian
        withUnsafeBytes(of: &hdrSize) { hdrBuf.append(contentsOf: $0) }
        hdrBuf.append(contentsOf: [0, 0, 0, 0, 0x01, 0x02])  // 0 sub-objects + reserved
        let fakeASFHeader = hdrBuf
        let pkt1 = Data("ASF-DATA-PKT-1-PAYLOAD".utf8)
        let pkt2 = Data("ASF-DATA-PKT-2-PAYLOAD".utf8)

        // 1. MMSH (MS-WMSP HTTP chunked $H / $D / $E)
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let serverTask = Task.detached { () -> String in
                defer { Darwin.close(serverFD) }
                let reqLine = Self.readLine(serverFD)
                while true {
                    let h = Self.readLine(serverFD)
                    if h == "\r\n" || h == "\n" || h.isEmpty { break }
                }
                var body = Data()
                body.append(
                    V15StreamingAndCacheProtocols.encodeMMSHChunk(type: .asfHeader, sequence: 0, payload: fakeASFHeader)
                )
                body.append(V15StreamingAndCacheProtocols.encodeMMSHChunk(type: .asfData, sequence: 1, payload: pkt1))
                body.append(V15StreamingAndCacheProtocols.encodeMMSHChunk(type: .asfData, sequence: 2, payload: pkt2))
                body.append(
                    V15StreamingAndCacheProtocols.encodeMMSHChunk(type: .endOfStream, sequence: 3, payload: Data()))
                let resp = "HTTP/1.0 200 OK\r\nContent-Type: application/vnd.ms.wms-hdr.asfv1\r\n\r\n"
                Self.sendAll(serverFD, Data(resp.utf8) + body)
                return reqLine
            }
            let asfBytes = try V15StreamingAndCacheProtocols.runMMSHRead(
                fd: clientFD, host: "wms.test", port: 80, path: "/live/broadcast.asf")
            Darwin.close(clientFD)
            let reqLine = await serverTask.value
            #expect(reqLine.hasPrefix("GET /live/broadcast.asf HTTP/1.0"))
            #expect(asfBytes.starts(with: Data(V15StreamingAndCacheProtocols.asfHeaderObjectGUID)))
            #expect(asfBytes.range(of: Data(V15StreamingAndCacheProtocols.asfDataObjectGUID)) != nil)
            #expect(asfBytes.range(of: pkt1) != nil && asfBytes.range(of: pkt2) != nil)
        }

        // 2. MMST (MS-MMSP binary TCP command state machine + ping/pong + ASF header & data packets)
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let serverTask = Task.detached { () -> [UInt32] in
                defer { Darwin.close(serverFD) }
                var seenMIDs: [UInt32] = []
                var seq: UInt32 = 0
                func sendSrv(_ mid: UInt32) {
                    let p = V15StreamingAndCacheProtocols.buildMMSTCommand(mid: mid, sequence: seq)
                    seq &+= 1
                    Self.sendAll(serverFD, p)
                }
                while let pkt = try? V15StreamingAndCacheProtocols.readNextMMSTPacket(fd: serverFD) {
                    guard case .command(let mid, _) = pkt else { continue }
                    seenMIDs.append(mid)
                    switch mid {
                    case V15StreamingAndCacheProtocols.mmstCmdClientConnect:
                        sendSrv(V15StreamingAndCacheProtocols.mmstSrvConnectResp)
                    case V15StreamingAndCacheProtocols.mmstCmdClientTransport:
                        sendSrv(V15StreamingAndCacheProtocols.mmstSrvTransportResp)
                    case V15StreamingAndCacheProtocols.mmstCmdClientOpenFile:
                        sendSrv(V15StreamingAndCacheProtocols.mmstSrvOpenFileResp)
                    case V15StreamingAndCacheProtocols.mmstCmdClientReadHeader:
                        Self.sendAll(
                            serverFD,
                            V15StreamingAndCacheProtocols.encodeMMSTMediaPacket(
                                locationID: 0, packetType: 0x02, payload: fakeASFHeader))
                        sendSrv(V15StreamingAndCacheProtocols.mmstSrvPing)  // verify client sends ping reply
                        sendSrv(V15StreamingAndCacheProtocols.mmstSrvHeaderReady)
                    case V15StreamingAndCacheProtocols.mmstCmdClientStartPlay:
                        Self.sendAll(
                            serverFD,
                            V15StreamingAndCacheProtocols.encodeMMSTMediaPacket(
                                locationID: 1, packetType: 0x04, payload: pkt1))
                        Self.sendAll(
                            serverFD,
                            V15StreamingAndCacheProtocols.encodeMMSTMediaPacket(
                                locationID: 2, packetType: 0x04, payload: pkt2))
                        sendSrv(V15StreamingAndCacheProtocols.mmstSrvEOS)
                        return seenMIDs
                    default:
                        break
                    }
                }
                return seenMIDs
            }
            let asfBytes = try V15StreamingAndCacheProtocols.runMMSTRead(
                fd: clientFD, host: "wms.test", path: "/stream.wmv")
            Darwin.close(clientFD)
            let mids = await serverTask.value
            #expect(mids.contains(V15StreamingAndCacheProtocols.mmstCmdClientConnect))
            #expect(mids.contains(V15StreamingAndCacheProtocols.mmstCmdClientTransport))
            #expect(mids.contains(V15StreamingAndCacheProtocols.mmstCmdClientOpenFile))
            #expect(mids.contains(V15StreamingAndCacheProtocols.mmstCmdClientReadHeader))
            #expect(mids.contains(V15StreamingAndCacheProtocols.mmstCmdClientPingReply))
            #expect(mids.contains(V15StreamingAndCacheProtocols.mmstCmdClientStreamSelect))
            #expect(mids.contains(V15StreamingAndCacheProtocols.mmstCmdClientStartPlay))
            #expect(asfBytes.starts(with: Data(V15StreamingAndCacheProtocols.asfHeaderObjectGUID)))
            #expect(asfBytes.range(of: pkt1) != nil && asfBytes.range(of: pkt2) != nil)
        }
    }

    @Test("shared: block-level CRC32 disk cache hit, corruption recovery, and end-to-end TranscodePipeline wiring")
    func sharedBlockCacheProtocol() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cacheDir = dir.appending(component: "cache", directoryHint: .isDirectory)
        let sourceFile = dir.appending(component: "source.s16le")
        // 1750 Int16 audio samples (3500 bytes -> 4 blocks at block_shift=10)
        var pcmBytes = Data(capacity: 3500)
        for i in 0..<1750 {
            let sample = Int16((sin(Double(i) * 0.15) * 16_000.0).rounded()).littleEndian
            withUnsafeBytes(of: sample) { pcmBytes.append(contentsOf: $0) }
        }
        let sourceData = pcmBytes
        try sourceData.write(to: sourceFile)

        let uri =
            "shared,cache_dir=\(cacheDir.path(percentEncoded: false)),block_shift=10,cache_verify=1:\(sourceFile.path(percentEncoded: false))"

        // 1. Cold read: 4 blocks (1024 + 1024 + 1024 + 428) -> 4 misses, 0 hits
        let first = try await V15StreamingAndCacheProtocols.readShared(uri: uri)
        #expect(first.data == sourceData)
        #expect(first.cacheHits == 0 && first.cacheMisses == 4 && first.corruptedRetries == 0)

        // 2. Warm read: 4 hits, 0 misses (source loader not invoked)
        let second = try await V15StreamingAndCacheProtocols.readShared(uri: uri) { _ in
            throw FFmpegError.mediaFailure("Source loader should not be called on warm cache hit")
        }
        #expect(second.data == sourceData)
        #expect(second.cacheHits == 4 && second.cacheMisses == 0)

        // 3. Corrupt block 2 on disk -> cache_verify=1 detects CRC32 mismatch and repairs from source
        let subdirs = try FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
        let entryDir = try #require(subdirs.first)
        let blk2URL = entryDir.appending(component: "2.blk")
        var corrupted = try Data(contentsOf: blk2URL)
        corrupted[10] ^= 0xFF
        try corrupted.write(to: blk2URL)

        let repaired = try await V15StreamingAndCacheProtocols.readShared(uri: uri)
        #expect(repaired.data == sourceData)
        #expect(repaired.cacheHits == 3 && repaired.cacheMisses == 1 && repaired.corruptedRetries == 1)

        // 4. End-to-end TranscodePipeline reading through shared: protocol
        let outPCM = dir.appending(component: "from_shared.s16le")
        var job = TranscodeJob(inputPath: uri, outputPath: outPCM.path(percentEncoded: false))
        job.inputFormat = "s16le"
        job.outputFormat = "s16le"
        job.overwriteExisting = true
        try await TranscodePipeline.run(job: job)
        #expect(try Data(contentsOf: outPCM) == sourceData)

        // 5. End-to-end loopback TCP RTMP publish & play through ProtocolIO
        do {
            let (listenFD, port) = try Self.bindLoopbackTCPListener()
            let sampleTag = FLVContainer.Tag(
                type: 9, timestampMillis: 33,
                payload: Data([0x17, 0x01, 0x00, 0x00, 0x00]) + Data(repeating: 0x42, count: 160))
            let flvIn = FLVContainer.encodeFLV(hasVideo: true, hasAudio: false, tags: [sampleTag])
            let serverTask = Task.detached { () throws -> [RTMPProtocol.RTMPMessage] in
                defer { Darwin.close(listenFD) }
                let connFD = Darwin.accept(listenFD, nil, nil)
                guard connFD >= 0 else { return [] }
                let srvTransport = RTMPProtocol.POSIXSocketRTMPTransport(fd: connFD, closeOnDeinit: true)
                let srvSession = RTMPProtocol.RTMPChunkSession(transport: srvTransport)
                return try await Self.runMockRTMPServer(session: srvSession, mode: "publish")
            }
            try await ProtocolIO.dispatchOutputBytes(
                flvIn, to: "rtmp://127.0.0.1:\(port)/live/e2e", overwrite: true)
            let pubMsgs = try await serverTask.value
            #expect(pubMsgs.count == 1 && pubMsgs[0].payload == sampleTag.payload)
        }
    }
}
