import Darwin
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.4 Real Wired Transport Protocols (unix, tls, srtp, ftp, httpproxy, gopher, gophers, prompeg, icecast)")
struct V14ProtocolsTests {

    private static func readLine(_ fd: Int32) -> String {
        var bytes: [UInt8] = []
        var b: UInt8 = 0
        while bytes.count < 4096 {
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

    // MARK: - 1. ProtocolIO Registration & URI Parsing

    @Test("All 9 new protocols are registered in ProtocolIO and Capabilities")
    func protocolRegistrationAndParsing() throws {
        for p in ["unix", "tls", "srtp", "ftp", "httpproxy", "gopher", "gophers"] {
            #expect(ProtocolIO.supportedInputProtocols.contains(p))
        }
        for p in ["unix", "tls", "srtp", "ftp", "prompeg", "icecast"] {
            #expect(ProtocolIO.supportedOutputProtocols.contains(p))
            #expect(ProtocolIO.isInterceptedOutputProtocol("\(p)://127.0.0.1:9000/test"))
        }

        #expect(try V14Protocols.parseUnixPath("unix:///tmp/stream.sock") == "/tmp/stream.sock")
        #expect(try V14Protocols.parseUnixPath("unix:/tmp/stream.sock?listen=0") == "/tmp/stream.sock")

        let tls = try V14Protocols.parseHostPortQuery(
            "tls://media.example:8443?verify=0", scheme: "tls", defaultPort: 443)
        #expect(tls.host == "media.example" && tls.port == 8443 && tls.query["verify"] == "0")

        let gophers = try V14Protocols.parseHostPortQuery(
            "gophers://gopher.example:7070/9/clip.wav", scheme: "gophers", defaultPort: 70)
        #expect(gophers.host == "gopher.example" && gophers.port == 7070)
        #expect(V14Protocols.gopherSelector(from: gophers.path) == "/clip.wav")

        // Verify TLS NWParameters construction succeeds cleanly
        _ = FFmpegProtocols.makeTLSParameters(allowInsecure: true)
        _ = FFmpegProtocols.makeTLSParameters(allowInsecure: false)
    }

    // MARK: - 2. Wire-Level Gopher, HTTP CONNECT Proxy, Icecast PUT & FTP (RETR/STOR) via POSIX socketpair

    @Test("Wire-level Gopher, HTTP CONNECT proxy, Icecast PUT, and FTP RETR/STOR complete real protocol handshakes")
    func wireLevelTCPProtocols() async throws {
        // 1. Gopher (RFC 1436)
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let gopherPayload = Data("GOPHER-MEDIA-STREAM-12345".utf8)
            let serverTask = Task.detached { () -> String in
                defer { Darwin.close(serverFD) }
                let sel = Self.readLine(serverFD)
                Self.sendAll(serverFD, gopherPayload)
                return sel
            }
            let fetched = try V14Protocols.runGopherRead(fd: clientFD, path: "/9/media/test.bin")
            Darwin.close(clientFD)
            let sel = await serverTask.value
            #expect(sel == "/media/test.bin\r\n")
            #expect(fetched == gopherPayload)
        }

        // 2. HTTP CONNECT Proxy Tunnel (RFC 9110)
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let tunneledBody = Data("TUNNELED-HTTP-PROXY-MEDIA-BYTES".utf8)
            let serverTask = Task.detached { () -> String in
                defer { Darwin.close(serverFD) }
                let connectLine = Self.readLine(serverFD)
                while true {
                    let h = Self.readLine(serverFD)
                    if h == "\r\n" || h == "\n" || h.isEmpty { break }
                }
                Self.sendAll(serverFD, Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8))
                let getLine = Self.readLine(serverFD)
                while true {
                    let h = Self.readLine(serverFD)
                    if h == "\r\n" || h == "\n" || h.isEmpty { break }
                }
                let resp = "HTTP/1.1 200 OK\r\nContent-Length: \(tunneledBody.count)\r\nConnection: close\r\n\r\n"
                Self.sendAll(serverFD, Data(resp.utf8) + tunneledBody)
                return connectLine + getLine
            }
            let fetched = try V14Protocols.runHTTPProxyRead(
                fd: clientFD, targetHost: "origin.test", targetPort: 8080, targetPath: "/video.bin",
                authBase64: "dXNlcjpwYXNz")
            Darwin.close(clientFD)
            let log = await serverTask.value
            #expect(log.contains("CONNECT origin.test:8080 HTTP/1.1"))
            #expect(log.contains("GET /video.bin HTTP/1.1"))
            #expect(fetched == tunneledBody)
        }

        // 3. Icecast 2 HTTP PUT Streaming Output
        do {
            let (clientFD, serverFD) = try FFmpegProtocols.createUnixSocketPair()
            let streamData = Data("ICECAST-OGG-STREAM-BYTES-67890".utf8)
            let serverTask = Task.detached { () -> String in
                defer { Darwin.close(serverFD) }
                var reqBuf = Data()
                var tmp = [UInt8](repeating: 0, count: 4096)
                let sep = Data("\r\n\r\n".utf8)
                var headerEnd: Range<Data.Index>?
                while headerEnd == nil {
                    let n = Darwin.recv(serverFD, &tmp, tmp.count, 0)
                    if n <= 0 { break }
                    reqBuf.append(contentsOf: tmp[0..<n])
                    headerEnd = reqBuf.range(of: sep)
                }
                if let range = headerEnd {
                    while reqBuf.count - range.upperBound < streamData.count {
                        let n = Darwin.recv(serverFD, &tmp, tmp.count, 0)
                        if n <= 0 { break }
                        reqBuf.append(contentsOf: tmp[0..<n])
                    }
                }
                Self.sendAll(serverFD, Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
                return String(decoding: reqBuf, as: UTF8.self)
            }
            try V14Protocols.runIcecastWrite(
                fd: clientFD, host: "127.0.0.1", port: 8000, mount: "/live.ogg",
                user: "source", pass: "hackme", contentType: "application/ogg",
                streamName: "SwiftFFmpegRadio", data: streamData)
            Darwin.close(clientFD)
            let captured = await serverTask.value
            #expect(captured.hasPrefix("PUT /live.ogg HTTP/1.1"))
            #expect(captured.contains("Authorization: Basic "))
            #expect(captured.contains("ICECAST-OGG-STREAM-BYTES-67890"))
        }

        // 4. FTP RFC 959 Passive STOR + RETR full state machine
        do {
            let filePayload = Data("FTP-BINARY-WAV-PAYLOAD-987654321".utf8)
            let (ctrlClient, ctrlServer) = try FFmpegProtocols.createUnixSocketPair()
            let (dataClient, dataServer) = try FFmpegProtocols.createUnixSocketPair()

            let storServerTask = Task.detached { () -> Data in
                defer { Darwin.close(ctrlServer) }
                var stored = Data()
                Self.sendAll(ctrlServer, Data("220 SwiftFFmpeg Mock FTP\r\n".utf8))
                while true {
                    let line = Self.readLine(ctrlServer).trimmingCharacters(in: .whitespacesAndNewlines)
                    if line.isEmpty { break }
                    if line.hasPrefix("USER") {
                        Self.sendAll(ctrlServer, Data("331 Password required\r\n".utf8))
                    } else if line.hasPrefix("PASS") {
                        Self.sendAll(ctrlServer, Data("230 Logged in\r\n".utf8))
                    } else if line.hasPrefix("TYPE") {
                        Self.sendAll(ctrlServer, Data("200 Type set to I\r\n".utf8))
                    } else if line.hasPrefix("PASV") {
                        Self.sendAll(ctrlServer, Data("227 Entering Passive Mode (127,0,0,1,19,136).\r\n".utf8))
                    } else if line.hasPrefix("STOR") {
                        Self.sendAll(ctrlServer, Data("150 Opening binary data connection\r\n".utf8))
                        var buf = [UInt8](repeating: 0, count: 4096)
                        while true {
                            let n = Darwin.recv(dataServer, &buf, buf.count, 0)
                            if n <= 0 { break }
                            stored.append(contentsOf: buf[0..<n])
                        }
                        Darwin.close(dataServer)
                        Self.sendAll(ctrlServer, Data("226 Transfer complete\r\n".utf8))
                    } else if line.hasPrefix("QUIT") {
                        Self.sendAll(ctrlServer, Data("221 Bye\r\n".utf8))
                        break
                    }
                }
                return stored
            }

            try V14Protocols.runFTPWrite(
                ctrlFD: ctrlClient, path: "/clip.wav", user: "alice", pass: "secret",
                data: filePayload,
                openDataSocket: { host, port in
                    #expect(host == "127.0.0.1" && port == 5000)
                    return dataClient
                }
            )
            Darwin.close(ctrlClient)
            let stored = await storServerTask.value
            #expect(stored == filePayload)

            // Now RETR the stored payload back
            let (ctrlClient2, ctrlServer2) = try FFmpegProtocols.createUnixSocketPair()
            let (dataClient2, dataServer2) = try FFmpegProtocols.createUnixSocketPair()
            let retrServerTask = Task.detached {
                defer { Darwin.close(ctrlServer2) }
                Self.sendAll(ctrlServer2, Data("220 SwiftFFmpeg Mock FTP\r\n".utf8))
                while true {
                    let line = Self.readLine(ctrlServer2).trimmingCharacters(in: .whitespacesAndNewlines)
                    if line.isEmpty { break }
                    if line.hasPrefix("USER") {
                        Self.sendAll(ctrlServer2, Data("331 Password required\r\n".utf8))
                    } else if line.hasPrefix("PASS") {
                        Self.sendAll(ctrlServer2, Data("230 Logged in\r\n".utf8))
                    } else if line.hasPrefix("TYPE") {
                        Self.sendAll(ctrlServer2, Data("200 Type set to I\r\n".utf8))
                    } else if line.hasPrefix("PASV") {
                        Self.sendAll(ctrlServer2, Data("227 Entering Passive Mode (127,0,0,1,19,137).\r\n".utf8))
                    } else if line.hasPrefix("RETR") {
                        Self.sendAll(ctrlServer2, Data("150 Opening binary data connection\r\n".utf8))
                        Self.sendAll(dataServer2, stored)
                        Darwin.close(dataServer2)
                        Self.sendAll(ctrlServer2, Data("226 Transfer complete\r\n".utf8))
                    } else if line.hasPrefix("QUIT") {
                        Self.sendAll(ctrlServer2, Data("221 Bye\r\n".utf8))
                        break
                    }
                }
            }
            let fetched = try V14Protocols.runFTPRead(
                ctrlFD: ctrlClient2, path: "/clip.wav", user: "alice", pass: "secret",
                openDataSocket: { host, port in
                    #expect(host == "127.0.0.1" && port == 5001)
                    return dataClient2
                }
            )
            Darwin.close(ctrlClient2)
            _ = await retrServerTask.value
            #expect(fetched == filePayload)
        }
    }

    // MARK: - 3. SRTP Multi-Packet Protection & Pro-MPEG 2D XOR FEC Loss Recovery

    @Test("SRTP multi-packet URI encryption/reassembly and Pro-MPEG 2D XOR FEC 4-packet loss recovery")
    func srtpAndProMPEGFEC() throws {
        // Multi-packet SRTP (> 1316 byte MTU -> 3 protected RTP packets)
        let keySalt30 = Data((0..<30).map { UInt8($0 + 1) }).base64EncodedString()
        let outCfg = try V14Protocols.parseSRTPURI(
            "srtp://127.0.0.1:5004?srtp_out_params=\(keySalt30)", isOutput: true)
        let inCfg = try V14Protocols.parseSRTPURI(
            "srtp://127.0.0.1:5004?srtp_in_params=\(keySalt30)", isOutput: false)

        let payload = Data("RFC3711-MULTI-PACKET-SRTP-".utf8) + Data((0..<3200).map { UInt8(($0 * 13) & 0xFF) })
        let protectedPackets = try V14Protocols.packetizeAndProtectSRTP(payload: payload, config: outCfg)
        #expect(protectedPackets.count == 3)
        let reassembled = try V14Protocols.unprotectAndReassembleSRTP(packets: protectedPackets, config: inCfg)
        #expect(reassembled == payload)

        // Tamper detection on packet 1 must fail HMAC-SHA1-80
        var tampered = protectedPackets
        tampered[1][20] ^= 0xFF
        #expect(throws: FFmpegError.self) {
            _ = try V14Protocols.unprotectAndReassembleSRTP(packets: tampered, config: inCfg)
        }

        // Pro-MPEG SMPTE 2022-1 4x4 2D XOR FEC matrix with 4 simultaneous dropped packets (diagonal)
        var media: [Data] = []
        for i in 0..<16 {
            var pkt = Data(count: 64)
            for b in 0..<64 { pkt[b] = UInt8((i * 17 + b * 3) & 0xFF) }
            media.append(pkt)
        }
        let fecMatrix = V14Protocols.encodeProMPEGFECMatrix(mediaPackets: media, lColumns: 4, dRows: 4)
        #expect(fecMatrix.columnFECPackets.count == 4)
        #expect(fecMatrix.rowFECPackets.count == 4)

        var damaged: [Data?] = media.map { Optional($0) }
        damaged[0] = nil
        damaged[5] = nil
        damaged[10] = nil
        damaged[15] = nil
        let recovered = V14Protocols.recoverProMPEGLostPackets(
            received: damaged, lColumns: 4, dRows: 4,
            columnFEC: fecMatrix.columnFECPackets, rowFEC: fecMatrix.rowFECPackets)
        for i in 0..<16 {
            #expect(recovered[i] == media[i])
        }
    }
}
