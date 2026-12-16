import Foundation
import Testing

@testable import SwiftFFmpegCore

enum TestFixtures {
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func findFFmpeg() -> String? {
        for candidate in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func findFFprobe() -> String? {
        for candidate in ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func findSwiftFFmpeg() throws -> String {
        let fileManager = FileManager.default
        let cwd = fileManager.currentDirectoryPath
        let candidates = [
            "\(cwd)/.build/out/Products/Debug/swift-ffmpeg",
            "\(cwd)/.build/arm64-apple-macosx/debug/swift-ffmpeg",
            "\(cwd)/.build/debug/swift-ffmpeg",
            "\(cwd)/.build/release/swift-ffmpeg",
            Bundle.main.bundleURL.deletingLastPathComponent().appending(component: "swift-ffmpeg").path(
                percentEncoded: false),
        ]
        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        if let arg0 = ProcessInfo.processInfo.arguments.first {
            let sibling = URL(filePath: arg0).deletingLastPathComponent().appending(
                component: "swift-ffmpeg"
            ).path(percentEncoded: false)
            if fileManager.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        throw FFmpegError.inputNotFound("Built swift-ffmpeg binary not found in .build paths.")
    }

    static func runProcess(_ executable: String, args: [String]) throws {
        let (_, stdout, stderr) = try runProcessCapture(executable, args: args)
        _ = stdout
        _ = stderr
    }

    @discardableResult
    static func runProcessCapture(
        _ executable: String,
        args: [String],
        stdin: Data? = nil,
        allowFailure: Bool = false
    ) throws -> (exitCode: Int32, stdout: Data, stderr: Data) {
        let proc = Process()
        proc.executableURL = URL(filePath: executable)
        proc.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        if let stdin {
            let inPipe = Pipe()
            proc.standardInput = inPipe
            try proc.run()
            inPipe.fileHandleForWriting.write(stdin)
            try? inPipe.fileHandleForWriting.close()
        } else {
            try proc.run()
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        if !allowFailure && proc.terminationStatus != 0 {
            let outText = String(decoding: outData, as: UTF8.self)
            let errText = String(decoding: errData, as: UTF8.self)
            throw FFmpegError.mediaFailure(
                "Process failed (\(proc.terminationStatus)): \(executable) \(args.joined(separator: " ")) | stderr=\(errText) | stdout=\(outText)"
            )
        }
        return (proc.terminationStatus, outData, errData)
    }
}
