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

    /// Reads all bytes from standard input and writes them to a temporary file with an
    /// extension inferred from `formatHint` or container magic bytes.
    public static func spoolStandardInput(formatHint: String?, inputFD: FileDescriptor = .standardInput) throws -> SpooledFile {
        var collected = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)

        while true {
            let n = try chunk.withUnsafeMutableBytes { raw in
                try inputFD.read(into: raw, retryOnInterrupt: true)
            }
            if n == 0 { break }
            collected.append(contentsOf: chunk[0..<n])
        }

        let ext = resolveExtension(hint: formatHint, header: collected.prefix(16))
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-pipe-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appending(component: "stdin.\(ext)")
        try collected.write(to: fileURL, options: .atomic)
        return SpooledFile(url: fileURL, cleanupDir: tempDir)
    }

    private static func resolveExtension(hint: String?, header: Data) -> String {
        if let hint, !hint.isEmpty {
            return hint.lowercased()
        }
        let bytes = Array(header)
        if bytes.count >= 4 {
            if bytes[0...3] == [0x52, 0x49, 0x46, 0x46] { return "wav" }   // RIFF
            if bytes[0...3] == [0x46, 0x4F, 0x52, 0x4D] { return "aiff" }  // FORM
            if bytes[0...3] == [0x66, 0x4C, 0x61, 0x43] { return "flac" }  // fLaC
            if bytes[0...3] == [0x1A, 0x45, 0xDF, 0xA3] { return "mkv" }   // EBML
            if bytes[0...3] == [0x47, 0x49, 0x46, 0x38] { return "gif" }   // GIF8
            if bytes[0...3] == [0x89, 0x50, 0x4E, 0x47] { return "png" }   // PNG
            if bytes[0...2] == [0x49, 0x44, 0x33] { return "mp3" }         // ID3
            if bytes[0] == 0x47 && bytes.count >= 1 { return "ts" }        // MPEG-TS sync
        }
        if bytes.count >= 8 && bytes[4...7] == [0x66, 0x74, 0x79, 0x70] {
            return "mp4" // ftyp
        }
        return "mov"
    }
}
