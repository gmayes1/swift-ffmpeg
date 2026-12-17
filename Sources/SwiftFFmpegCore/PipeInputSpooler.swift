import Foundation
import System

public enum PipeInputSpooler {
    public struct SpooledFile {
        public let url: URL
        public let cleanupDir: URL

        public func cleanup() {
            try? FileManager.default.removeItem(at: cleanupDir)
        }
    }

    /// Sniffs a container or image format extension from leading header bytes.
    public static func sniffExtension(header: Data) -> String? {
        let bytes = Array(header)
        if bytes.count >= 12 {
            if bytes[0...3] == [0x52, 0x49, 0x46, 0x46] {  // RIFF
                if bytes[8...11] == [0x57, 0x41, 0x56, 0x45] { return "wav" }  // WAVE
                if bytes[8...11] == [0x57, 0x45, 0x42, 0x50] { return "webp" }  // WEBP
                if bytes[8...11] == [0x41, 0x56, 0x49, 0x20] { return "avi" }  // AVI
                return "wav"
            }
        }
        if bytes.count >= 8 {
            if bytes[4...7] == [0x66, 0x74, 0x79, 0x70] {
                if bytes.count >= 12 && bytes[8...11] == [0x71, 0x74, 0x20, 0x20] { return "mov" }
                return "mp4"
            }
        }
        if bytes.count >= 4 {
            if bytes[0...3] == [0x46, 0x4F, 0x52, 0x4D] { return "aiff" }  // FORM
            if bytes[0...3] == [0x63, 0x61, 0x66, 0x66] { return "caf" }  // caff
            if bytes[0...3] == [0x66, 0x4C, 0x61, 0x43] { return "flac" }  // fLaC
            if bytes[0...3] == [0x54, 0x54, 0x41, 0x31] { return "tta" }  // TTA1
            if bytes[0...3] == [0x77, 0x76, 0x70, 0x6B] { return "wv" }  // wvpk (WavPack)
            if bytes[0...3] == [0x23, 0x3F, 0x52, 0x41] || bytes[0...3] == [0x23, 0x3F, 0x52, 0x47] {
                return "hdr"  // #?RADIANCE / #?RGBE
            }
            if bytes[0...3] == [0x1A, 0x45, 0xDF, 0xA3] { return "mkv" }  // EBML
            if bytes[0...3] == [0x47, 0x49, 0x46, 0x38] { return "gif" }  // GIF8
            if bytes[0...3] == [0x89, 0x50, 0x4E, 0x47] { return "png" }  // PNG
            if bytes[0...3] == [0x4F, 0x67, 0x67, 0x53] { return "ogg" }  // OggS
            if bytes[0...3] == [0x46, 0x4C, 0x56, 0x01] { return "flv" }  // FLV\x01
            if bytes[0...2] == [0xFF, 0xD8, 0xFF] { return "jpg" }  // JPEG
            if bytes[0...2] == [0x49, 0x44, 0x33] { return "mp3" }  // ID3
            if bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 { return "mp3" }  // MPEG audio sync
        }
        if bytes.count >= 2 {
            if bytes[0] == 0x01 && bytes[1] == 0xDA { return "sgi" }  // SGI RGB
            if bytes[0] == 0x42 && bytes[1] == 0x4D { return "bmp" }  // BM
            if bytes[0] == 0x50 && (bytes[1] == 0x31 || bytes[1] == 0x34) { return "pbm" }  // P1/P4
            if bytes[0] == 0x50 && (bytes[1] == 0x48 || bytes[1] == 0x68) { return "phm" }  // PH/Ph
            if bytes[0] == 0x50 && bytes[1] == 0x35 { return "pgm" }  // P5
            if bytes[0] == 0x50 && bytes[1] == 0x36 { return "ppm" }  // P6
            if bytes[0] == 0x50 && bytes[1] == 0x37 { return "pam" }  // P7
        }
        if !bytes.isEmpty {
            if bytes[0] == 0x47 { return "ts" }  // 188B TS sync
            if bytes.count >= 5 && bytes[4] == 0x47 { return "m2ts" }  // 192B BDAV TS sync
        }
        return nil
    }

    /// Streams bytes from `inputFD` in bounded 64 KiB chunks directly into a temporary file,
    /// sniffing the container format from the initial header without buffering the full stream in RAM.
    public static func spoolStandardInput(
        formatHint: String?, inputFD: FileDescriptor = .standardInput
    ) throws -> SpooledFile {
        var headerBuf = [UInt8]()
        headerBuf.reserveCapacity(64)
        var chunk = [UInt8](repeating: 0, count: 65_536)
        var trailingAfterHeader = ArraySlice<UInt8>()
        var reachedEOF = false

        while headerBuf.count < 64 {
            let n = try chunk.withUnsafeMutableBytes { raw in
                try inputFD.read(into: raw, retryOnInterrupt: true)
            }
            if n == 0 {
                reachedEOF = true
                break
            }
            let take = min(64 - headerBuf.count, n)
            headerBuf.append(contentsOf: chunk[0..<take])
            if take < n {
                trailingAfterHeader = chunk[take..<n]
                break
            }
        }

        let ext = resolveExtension(hint: formatHint, header: Data(headerBuf))
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-pipe-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appending(component: "stdin.\(ext)")

        let outFD = try FileDescriptor.open(
            FilePath(fileURL.path(percentEncoded: false)),
            .writeOnly,
            options: [.create, .truncate],
            permissions: [.ownerReadWrite]
        )
        defer { try? outFD.close() }

        if !headerBuf.isEmpty {
            try writeAll(headerBuf, to: outFD)
        }
        if !trailingAfterHeader.isEmpty {
            try writeAll(Array(trailingAfterHeader), to: outFD)
        }

        if !reachedEOF {
            while true {
                let n = try chunk.withUnsafeMutableBytes { raw in
                    try inputFD.read(into: raw, retryOnInterrupt: true)
                }
                if n == 0 { break }
                try chunk[0..<n].withUnsafeBytes { raw in
                    try writeAllRaw(raw, to: outFD)
                }
            }
        }

        return SpooledFile(url: fileURL, cleanupDir: tempDir)
    }

    private static func writeAll(_ bytes: [UInt8], to fd: FileDescriptor) throws {
        try bytes.withUnsafeBytes { raw in
            try writeAllRaw(raw, to: fd)
        }
    }

    private static func writeAllRaw(_ raw: UnsafeRawBufferPointer, to fd: FileDescriptor) throws {
        var sent = 0
        while sent < raw.count {
            let slice = UnsafeRawBufferPointer(rebasing: raw[sent...])
            sent += try fd.write(slice, retryOnInterrupt: true)
        }
    }

    private static func resolveExtension(hint: String?, header: Data) -> String {
        if let hint, !hint.isEmpty {
            switch Capabilities.normalizeFormatAlias(hint) {
            case "matroska": return "mkv"
            case "mpegts": return "ts"
            default: return hint.lowercased()
            }
        }
        return sniffExtension(header: header) ?? "mov"
    }
}
