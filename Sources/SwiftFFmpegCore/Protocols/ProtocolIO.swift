import Foundation

/// End-to-end protocol URI resolver and output dispatcher for CLI inputs and outputs.
/// Wires `file://`, `data:`, `subfile:`, `concat:`, `concatf:`, `cache:`, `async:`, `fd:`,
/// `ipfs://`, `ipns://`, `tee:`, `md5:`, `sha256:`, `crypto:`, `unix:`, `tls:`, `dtls:`,
/// `srtp:`, `ftp:`, `http:`, `https:`, `httpproxy:`, `gopher:`, `gophers:`, `prompeg:`,
/// `icecast:`, `rtmp:`, `rtmps:`, `rtmpt:`, `rtmpts:`, `rtmpe:`, `rtmpte:`, `ffrtmphttp:`,
/// `ffrtmpcrypt:`, `udplite:`, `mmsh:`, `mmst:`, and `shared:` directly into
/// `TranscodePipeline` and `MediaProbe`.
public enum ProtocolIO {

    public struct ResolvedInput: Sendable {
        public let path: String
        public let tempDir: URL?

        public func cleanup() {
            if let tempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }
    }

    public static let supportedInputProtocols: [String] = [
        "async", "cache", "concat", "concatf", "crypto", "data", "dtls", "fd",
        "ffrtmpcrypt", "ffrtmphttp", "file", "ftp", "gopher", "gophers",
        "http", "httpproxy", "https", "ipfs", "ipns", "mmsh", "mmst", "pipe",
        "rtmp", "rtmpe", "rtmps", "rtmpt", "rtmpte", "rtmpts", "rtp", "rtsp",
        "shared", "srtp", "subfile", "tcp", "tls", "udp", "udplite", "unix",
    ]

    public static let supportedOutputProtocols: [String] = [
        "crypto", "dtls", "fd", "ffrtmpcrypt", "ffrtmphttp", "file", "ftp",
        "gopher", "gophers", "http", "httpproxy", "https", "icecast", "md5",
        "pipe", "prompeg", "rtmp", "rtmpe", "rtmps", "rtmpt", "rtmpte",
        "rtmpts", "rtp", "sha256", "srtp", "tcp", "tee", "tls", "udp",
        "udplite", "unix",
    ]

    /// Resolves a protocol-prefixed input URI to a local path or HTTP(S) URL.
    /// Returns `nil` when the input path is already a plain path, `pipe:0`/`-`, or direct network URL.
    public static func resolveInput(_ rawPath: String) async throws -> ResolvedInput? {
        if rawPath.hasPrefix("file://") {
            let url = RemuxPipeline.makeAssetURL(from: rawPath)
            return ResolvedInput(path: url.path(percentEncoded: false), tempDir: nil)
        }

        if rawPath.hasPrefix("ipfs://") || rawPath.hasPrefix("ipns://") {
            let resolved = try FFmpegProtocols.resolveIPFSGatewayURL(rawPath)
            return ResolvedInput(path: resolved.absoluteString, tempDir: nil)
        }

        if rawPath.hasPrefix("data:") {
            let (mime, payload) = try AdditionalProtocols.decodeDataURI(rawPath)
            let ext = fileExtension(forMime: mime)
            return try stageTempBytes(payload, filename: "data_input.\(ext)")
        }

        if rawPath.hasPrefix("subfile:") || rawPath.hasPrefix("subfile,") {
            let (targetPath, start, end) = try parseSubfileSpec(rawPath)
            let data = try AdditionalProtocols.readSubfile(path: targetPath, start: start, end: end)
            let ext = URL(filePath: targetPath).pathExtension
            let name = ext.isEmpty ? "subfile_input.bin" : "subfile_input.\(ext)"
            return try stageTempBytes(data, filename: name)
        }

        if rawPath.hasPrefix("concat:") {
            let data = try AdditionalProtocols.readConcatProtocol(rawPath)
            let first = String(rawPath.dropFirst(7).split(separator: "|").first ?? "")
            let ext = URL(filePath: first).pathExtension
            let name = ext.isEmpty ? "concat_input.bin" : "concat_input.\(ext)"
            return try stageTempBytes(data, filename: name)
        }

        if rawPath.hasPrefix("concatf:") {
            let listPath = String(rawPath.dropFirst(8))
            let data = try FFmpegProtocols.readConcatFile(listPath: listPath)
            return try stageTempBytes(data, filename: "concatf_input.bin")
        }

        if rawPath.hasPrefix("cache:") {
            let inner = String(rawPath.dropFirst(6))
            let sourceURL = RemuxPipeline.makeAssetURL(from: inner)
            let tempDir = try makeTempDir(prefix: "swift-ffmpeg-cache-")
            let ext = sourceURL.pathExtension
            let cacheFile = tempDir.appending(component: ext.isEmpty ? "cached.bin" : "cached.\(ext)")
            _ = try AdditionalProtocols.readCached(sourceURL: sourceURL, cacheFile: cacheFile)
            return ResolvedInput(path: cacheFile.path(percentEncoded: false), tempDir: tempDir)
        }

        if rawPath.hasPrefix("async:") {
            let inner = String(rawPath.dropFirst(6))
            let sourceURL = RemuxPipeline.makeAssetURL(from: inner)
            var data = Data()
            for try await chunk in FFmpegProtocols.readAsync(url: sourceURL) {
                data.append(chunk)
            }
            let ext = sourceURL.pathExtension
            let name = ext.isEmpty ? "async_input.bin" : "async_input.\(ext)"
            return try stageTempBytes(data, filename: name)
        }

        if rawPath.hasPrefix("fd:") {
            guard let fdNum = Int32(rawPath.dropFirst(3)) else {
                throw FFmpegError.invalidArguments("Invalid fd: protocol descriptor '\(rawPath)'")
            }
            let data = try FFmpegProtocols.readFileDescriptor(fdNum)
            return try stageTempBytes(data, filename: "fd_input.bin")
        }

        if rawPath.hasPrefix("crypto:") {
            let (path, key) = try parseCryptoSpec(rawPath)
            let sealed = try Data(contentsOf: URL(filePath: path))
            let plain = try AdditionalProtocols.decryptAESGCM(sealed, key: key)
            let ext = URL(filePath: path).pathExtension
            let name = ext.isEmpty ? "crypto_input.bin" : "crypto_input.\(ext)"
            return try stageTempBytes(plain, filename: name)
        }

        if rawPath.hasPrefix("unix:") {
            let data = try V14Protocols.readUnixSocket(uri: rawPath)
            let ext = PipeInputSpooler.sniffExtension(header: data) ?? "bin"
            return try stageTempBytes(data, filename: "unix_input.\(ext)")
        }

        if rawPath.hasPrefix("tls://") {
            let data = try await V14Protocols.readTLS(uri: rawPath)
            let ext = PipeInputSpooler.sniffExtension(header: data) ?? "bin"
            return try stageTempBytes(data, filename: "tls_input.\(ext)")
        }

        if rawPath.hasPrefix("srtp://") {
            let data = try V14Protocols.readSRTP(uri: rawPath)
            let ext = PipeInputSpooler.sniffExtension(header: data) ?? "ts"
            return try stageTempBytes(data, filename: "srtp_input.\(ext)")
        }

        if rawPath.hasPrefix("ftp://") {
            let data = try V14Protocols.readFTP(uri: rawPath)
            let parsed = try? V14Protocols.parseHostPortQuery(rawPath, scheme: "ftp", defaultPort: 21)
            let pathExt = parsed.map { URL(filePath: $0.path).pathExtension } ?? ""
            let ext = !pathExt.isEmpty ? pathExt : (PipeInputSpooler.sniffExtension(header: data) ?? "bin")
            return try stageTempBytes(data, filename: "ftp_input.\(ext)")
        }

        if rawPath.hasPrefix("httpproxy://") {
            let data = try V14Protocols.readHTTPProxy(uri: rawPath)
            let ext = PipeInputSpooler.sniffExtension(header: data) ?? "bin"
            return try stageTempBytes(data, filename: "httpproxy_input.\(ext)")
        }

        if rawPath.hasPrefix("gopher://") {
            let data = try V14Protocols.readGopher(uri: rawPath)
            let parsed = try? V14Protocols.parseHostPortQuery(rawPath, scheme: "gopher", defaultPort: 70)
            let pathExt = parsed.map { URL(filePath: $0.path).pathExtension } ?? ""
            let ext = !pathExt.isEmpty ? pathExt : (PipeInputSpooler.sniffExtension(header: data) ?? "bin")
            return try stageTempBytes(data, filename: "gopher_input.\(ext)")
        }

        if rawPath.hasPrefix("gophers://") {
            let data = try await V14Protocols.readGophers(uri: rawPath)
            let parsed = try? V14Protocols.parseHostPortQuery(rawPath, scheme: "gophers", defaultPort: 70)
            let pathExt = parsed.map { URL(filePath: $0.path).pathExtension } ?? ""
            let ext = !pathExt.isEmpty ? pathExt : (PipeInputSpooler.sniffExtension(header: data) ?? "bin")
            return try stageTempBytes(data, filename: "gophers_input.\(ext)")
        }

        if RTMPProtocol.detectScheme(rawPath) != nil {
            let data = try await RTMPProtocol.readRTMP(uri: rawPath)
            return try stageTempBytes(data, filename: "rtmp_input.flv")
        }

        if rawPath.hasPrefix("dtls://") {
            let data = try await V15StreamingAndCacheProtocols.readDTLS(uri: rawPath)
            let ext = PipeInputSpooler.sniffExtension(header: data) ?? "bin"
            return try stageTempBytes(data, filename: "dtls_input.\(ext)")
        }

        if rawPath.hasPrefix("udplite://") {
            let data = try V15StreamingAndCacheProtocols.readUDPLite(uri: rawPath)
            let ext = PipeInputSpooler.sniffExtension(header: data) ?? "ts"
            return try stageTempBytes(data, filename: "udplite_input.\(ext)")
        }

        if rawPath.hasPrefix("mmsh://") {
            let data = try V15StreamingAndCacheProtocols.readMMSH(uri: rawPath)
            return try stageTempBytes(data, filename: "mmsh_input.asf")
        }

        if rawPath.hasPrefix("mmst://") {
            let data = try V15StreamingAndCacheProtocols.readMMST(uri: rawPath)
            return try stageTempBytes(data, filename: "mmst_input.asf")
        }

        if rawPath.hasPrefix("shared:") || rawPath.hasPrefix("shared,") {
            let opts = try V15StreamingAndCacheProtocols.parseSharedURI(rawPath)
            let (data, _, _, _) = try await V15StreamingAndCacheProtocols.readShared(uri: rawPath)
            let innerExt = URL(filePath: opts.innerURI).pathExtension
            let ext = !innerExt.isEmpty ? innerExt : (PipeInputSpooler.sniffExtension(header: data) ?? "bin")
            return try stageTempBytes(data, filename: "shared_input.\(ext)")
        }

        return nil
    }

    /// Parses FFmpeg `subfile` syntax:
    /// - `subfile,,start,0,end,1024,,:/path/to/file`
    /// - `subfile:/path/to/file?start=0&end=1024`
    public static func parseSubfileSpec(_ spec: String) throws -> (path: String, start: Int, end: Int) {
        if spec.hasPrefix("subfile,,"), let sepRange = spec.range(of: ",,:") {
            let optStr = String(spec[spec.index(spec.startIndex, offsetBy: 9)..<sepRange.lowerBound])
            let path = String(spec[sepRange.upperBound...])
            let tokens = optStr.split(separator: ",").map(String.init)
            var start = 0
            var end: Int?
            var i = 0
            while i + 1 < tokens.count {
                if tokens[i] == "start", let v = Int(tokens[i + 1]) { start = v }
                if tokens[i] == "end", let v = Int(tokens[i + 1]) { end = v }
                i += 2
            }
            let resolvedEnd: Int
            if let end {
                resolvedEnd = end
            } else {
                let attrs = try FileManager.default.attributesOfItem(atPath: path)
                resolvedEnd = (attrs[.size] as? Int) ?? start
            }
            return (path, start, resolvedEnd)
        }

        if spec.hasPrefix("subfile:") {
            let body = String(spec.dropFirst(8))
            let parts = body.split(separator: "?", maxSplits: 1).map(String.init)
            let path = parts[0]
            var start = 0
            var end: Int?
            if parts.count == 2 {
                for pair in parts[1].split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    if kv.count == 2 {
                        if kv[0] == "start", let v = Int(kv[1]) { start = v }
                        if kv[0] == "end", let v = Int(kv[1]) { end = v }
                    }
                }
            }
            let resolvedEnd: Int
            if let end {
                resolvedEnd = end
            } else {
                let attrs = try FileManager.default.attributesOfItem(atPath: path)
                resolvedEnd = (attrs[.size] as? Int) ?? start
            }
            return (path, start, resolvedEnd)
        }

        throw FFmpegError.invalidArguments("Malformed subfile protocol URI '\(spec)'")
    }

    /// Returns true if `outputPath` uses a virtual or network output protocol
    /// that should be intercepted around the core pipeline.
    public static func isInterceptedOutputProtocol(_ outputPath: String) -> Bool {
        outputPath.hasPrefix("tee:")
            || outputPath.hasPrefix("md5:")
            || outputPath.hasPrefix("sha256:")
            || outputPath.hasPrefix("fd:")
            || outputPath.hasPrefix("crypto:")
            || outputPath.hasPrefix("file://")
            || outputPath.hasPrefix("unix:")
            || outputPath.hasPrefix("tls://")
            || outputPath.hasPrefix("dtls://")
            || outputPath.hasPrefix("srtp://")
            || outputPath.hasPrefix("ftp://")
            || outputPath.hasPrefix("prompeg://")
            || outputPath.hasPrefix("icecast://")
            || outputPath.hasPrefix("http://")
            || outputPath.hasPrefix("https://")
            || outputPath.hasPrefix("httpproxy://")
            || outputPath.hasPrefix("gopher://")
            || outputPath.hasPrefix("gophers://")
            || outputPath.hasPrefix("udplite://")
            || RTMPProtocol.detectScheme(outputPath) != nil
    }

    /// Writes staged output bytes to a virtual output protocol target.
    public static func dispatchOutputBytes(
        _ data: Data,
        to outputPath: String,
        overwrite: Bool?
    ) async throws {
        if outputPath.hasPrefix("tee:") {
            let targets = outputPath.dropFirst(4).split(separator: "|").map(String.init)
            guard !targets.isEmpty else {
                throw FFmpegError.invalidArguments("tee: requires at least one output path")
            }
            for target in targets {
                _ = try OutputStaging.prepareDestination(path: target, overwrite: overwrite, allowPipe: false)
            }
            try AdditionalProtocols.writeTee(data, paths: targets)
            return
        }

        if outputPath.hasPrefix("md5:") {
            let dest = String(outputPath.dropFirst(4))
            let line = Data(("MD5=" + AdditionalProtocols.md5ProtocolHex(data) + "\n").utf8)
            try writeDigestLine(line, destination: dest, overwrite: overwrite)
            return
        }

        if outputPath.hasPrefix("sha256:") {
            let dest = String(outputPath.dropFirst(7))
            let line = Data(("SHA256=" + AdditionalProtocols.sha256ProtocolHex(data) + "\n").utf8)
            try writeDigestLine(line, destination: dest, overwrite: overwrite)
            return
        }

        if outputPath.hasPrefix("fd:") {
            guard let fdNum = Int32(outputPath.dropFirst(3)) else {
                throw FFmpegError.invalidArguments("Invalid fd: output descriptor '\(outputPath)'")
            }
            _ = try FFmpegProtocols.writeFileDescriptor(fdNum, data: data)
            return
        }

        if outputPath.hasPrefix("crypto:") {
            let (path, key) = try parseCryptoSpec(outputPath)
            _ = try OutputStaging.prepareDestination(path: path, overwrite: overwrite, allowPipe: false)
            let sealed = try AdditionalProtocols.encryptAESGCM(data, key: key)
            try sealed.write(to: URL(filePath: path), options: .atomic)
            return
        }

        if outputPath.hasPrefix("file://") {
            let dest = RemuxPipeline.makeAssetURL(from: outputPath)
            _ = try OutputStaging.prepareDestination(
                path: dest.path(percentEncoded: false), overwrite: overwrite, allowPipe: false)
            try data.write(to: dest, options: .atomic)
            return
        }

        if outputPath.hasPrefix("unix:") {
            try V14Protocols.writeUnixSocket(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("tls://") {
            try await V14Protocols.writeTLS(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("srtp://") {
            try V14Protocols.writeSRTP(uri: outputPath, payload: data)
            return
        }

        if outputPath.hasPrefix("ftp://") {
            try V14Protocols.writeFTP(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("prompeg://") {
            try V14Protocols.writeProMPEG(uri: outputPath, payload: data)
            return
        }

        if outputPath.hasPrefix("icecast://") {
            try V14Protocols.writeIcecast(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("http://") {
            try V15HTTPAndGopherProtocols.writeHTTP(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("https://") {
            try await V15HTTPAndGopherProtocols.writeHTTPS(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("httpproxy://") {
            try V15HTTPAndGopherProtocols.writeHTTPProxy(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("gopher://") {
            try V15HTTPAndGopherProtocols.writeGopher(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("gophers://") {
            try await V15HTTPAndGopherProtocols.writeGophers(uri: outputPath, data: data)
            return
        }

        if RTMPProtocol.detectScheme(outputPath) != nil {
            try await RTMPProtocol.writeRTMP(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("dtls://") {
            try await V15StreamingAndCacheProtocols.writeDTLS(uri: outputPath, data: data)
            return
        }

        if outputPath.hasPrefix("udplite://") {
            try V15StreamingAndCacheProtocols.writeUDPLite(uri: outputPath, data: data)
            return
        }
    }

    public static func parseCryptoSpec(_ spec: String) throws -> (path: String, key: Data) {
        let body = String(spec.dropFirst(7))
        let parts = body.split(separator: "?", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            throw FFmpegError.invalidArguments("crypto: requires '<path>?key=<hex>'")
        }
        var hexKey: String?
        for pair in parts[1].split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 && kv[0] == "key" {
                hexKey = kv[1]
            }
        }
        guard let hexKey, hexKey.count % 2 == 0, hexKey.count == 32 || hexKey.count == 48 || hexKey.count == 64
        else {
            throw FFmpegError.invalidArguments("crypto: key must be 16, 24, or 32 bytes in hex")
        }
        var keyBytes = Data(capacity: hexKey.count / 2)
        var idx = hexKey.startIndex
        while idx < hexKey.endIndex {
            let next = hexKey.index(idx, offsetBy: 2)
            guard let b = UInt8(hexKey[idx..<next], radix: 16) else {
                throw FFmpegError.invalidArguments("Invalid hex in crypto: key")
            }
            keyBytes.append(b)
            idx = next
        }
        return (parts[0], keyBytes)
    }

    private static func writeDigestLine(_ line: Data, destination: String, overwrite: Bool?) throws {
        if destination.isEmpty || destination == "-" || destination == "pipe:1" {
            FileHandle.standardOutput.write(line)
        } else {
            let url = URL(filePath: destination)
            _ = try OutputStaging.prepareDestination(
                path: url.path(percentEncoded: false), overwrite: overwrite, allowPipe: false)
            try line.write(to: url, options: .atomic)
        }
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: prefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    private static func stageTempBytes(_ data: Data, filename: String) throws -> ResolvedInput {
        let dir = try makeTempDir(prefix: "swift-ffmpeg-proto-")
        let file = dir.appending(component: filename)
        try data.write(to: file)
        return ResolvedInput(path: file.path(percentEncoded: false), tempDir: dir)
    }

    private static func fileExtension(forMime mime: String) -> String {
        switch mime.lowercased() {
        case "image/png": "png"
        case "image/jpeg": "jpg"
        case "image/gif": "gif"
        case "image/webp": "webp"
        case "audio/wav", "audio/x-wav": "wav"
        case "audio/mpeg": "mp3"
        case "video/mp4": "mp4"
        case "text/vtt": "vtt"
        case "text/plain", "text/plain;charset=us-ascii": "txt"
        default: "bin"
        }
    }
}
