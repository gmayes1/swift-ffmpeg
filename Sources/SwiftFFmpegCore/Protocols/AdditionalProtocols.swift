import CryptoKit
import Foundation

/// Pure-Swift implementations of additional FFmpeg I/O protocols:
/// `data:` URI decoder, `subfile:` byte-range reader, `concat:` protocol concatenator,
/// and `rtmp:` handshake / chunk header framing.
public enum AdditionalProtocols {

    // MARK: - data: URI Protocol (RFC 2397)

    public static func decodeDataURI(_ uri: String) throws -> (mimeType: String, data: Data) {
        guard uri.hasPrefix("data:") else {
            throw FFmpegError.invalidArguments("Not a data: URI")
        }
        let body = String(uri.dropFirst(5))
        guard let comma = body.firstIndex(of: ",") else {
            throw FFmpegError.invalidArguments("Malformed data: URI (missing comma)")
        }
        let meta = String(body[..<comma])
        let payload = String(body[body.index(after: comma)...])
        let isBase64 = meta.hasSuffix(";base64")
        let mime =
            isBase64
            ? String(meta.dropLast(7))
            : (meta.isEmpty ? "text/plain;charset=US-ASCII" : meta)
        if isBase64 {
            guard let decoded = Data(base64Encoded: payload) else {
                throw FFmpegError.invalidArguments("Invalid base64 in data: URI")
            }
            return (mime.isEmpty ? "application/octet-stream" : mime, decoded)
        } else {
            let unescaped = payload.removingPercentEncoding ?? payload
            return (mime, Data(unescaped.utf8))
        }
    }

    // MARK: - subfile: Protocol

    /// Reads a byte slice `[start, end)` from a local file, matching FFmpeg's `subfile` protocol.
    public static func readSubfile(path: String, start: Int, end: Int) throws -> Data {
        guard start >= 0 && end >= start else {
            throw FFmpegError.invalidArguments("Invalid subfile range \(start)..\(end)")
        }
        let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(start))
        return try fh.read(upToCount: end - start) ?? Data()
    }

    // MARK: - concat: Protocol

    /// Reads and concatenates files from a `concat:file1|file2|...` specification.
    public static func readConcatProtocol(_ spec: String) throws -> Data {
        let stripped = spec.hasPrefix("concat:") ? String(spec.dropFirst(7)) : spec
        let paths = stripped.split(separator: "|").map(String.init)
        var out = Data()
        for p in paths {
            out.append(try Data(contentsOf: URL(fileURLWithPath: p)))
        }
        return out
    }

    // MARK: - RTMP Handshake & Chunk Basic Header

    /// Builds an RTMP C0+C1 handshake packet (1 + 1536 bytes, version 3).
    public static func buildRTMPC0C1(timestamp: UInt32 = 0) -> Data {
        var out = Data(capacity: 1537)
        out.append(0x03)  // C0: RTMP version 3
        var ts = timestamp.bigEndian
        withUnsafeBytes(of: &ts) { out.append(contentsOf: $0) }
        out.append(contentsOf: [0, 0, 0, 0])  // zero field
        out.append(Data(repeating: 0xAB, count: 1528))  // random bytes
        return out
    }

    /// Encodes an RTMP Chunk Basic Header (fmt 0..3, chunkStreamID 2..65599).
    public static func encodeRTMPChunkBasicHeader(fmt: UInt8, chunkStreamID: Int) -> Data {
        let f = (fmt & 0x03) << 6
        if chunkStreamID >= 2 && chunkStreamID <= 63 {
            return Data([f | UInt8(chunkStreamID)])
        } else if chunkStreamID <= 319 {
            return Data([f, UInt8(chunkStreamID - 64)])
        } else {
            let v = chunkStreamID - 64
            return Data([f | 1, UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
        }
    }

    // MARK: - crypto: Protocol (AES-GCM via CryptoKit)

    public static func encryptAESGCM(_ plaintext: Data, key: Data) throws -> Data {
        let symKey = SymmetricKey(data: key)
        let sealed = try AES.GCM.seal(plaintext, using: symKey)
        guard let combined = sealed.combined else {
            throw FFmpegError.invalidArguments("Failed to seal AES-GCM payload")
        }
        return combined
    }

    public static func decryptAESGCM(_ combined: Data, key: Data) throws -> Data {
        let symKey = SymmetricKey(data: key)
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: symKey)
    }

    // MARK: - tee: Multi-Sink Writer & md5: Protocol

    public static func writeTee(_ data: Data, paths: [String]) throws {
        for p in paths {
            try data.write(to: URL(fileURLWithPath: p))
        }
    }

    public static func md5ProtocolHex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256ProtocolHex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func readCached(sourceURL: URL, cacheFile: URL) throws -> Data {
        if FileManager.default.fileExists(atPath: cacheFile.path) {
            return try Data(contentsOf: cacheFile)
        }
        let data = try Data(contentsOf: sourceURL)
        try data.write(to: cacheFile)
        return data
    }
}
