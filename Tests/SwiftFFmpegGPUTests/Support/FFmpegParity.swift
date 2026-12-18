import Accelerate
import CoreMedia
import Foundation
import Testing

@testable import SwiftFFmpegGPU

struct PlanePSNR: CustomStringConvertible {
    var y: Double
    var u: Double
    var v: Double

    var minimum: Double { min(y, u, v) }
    var description: String { String(format: "Y %.2f  U %.2f  V %.2f dB", y, u, v) }
}

enum FFmpegTool {
    static let executable: URL? = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        .map { URL(filePath: $0) }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }

    static var isAvailable: Bool { executable != nil }

    @discardableResult
    static func run(_ arguments: [String]) throws -> Data {
        guard let executable else { throw FFmpegFailure(message: "ffmpeg not found") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-hide_banner", "-v", "error"] + arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw FFmpegFailure(message: errorText) }
        return data
    }
}

struct FFmpegFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { "ffmpeg failed: \(message)" }
}

enum FFmpegParity {
    static func fixture(
        in directory: URL, width: Int = 1280, height: Int = 720, frames: Int = 8,
        source: String = "testsrc2", color: ColorDescription = .hdr10
    ) throws -> URL {
        let url = directory.appending(path: "parity-\(width)x\(height)-\(frames).mov")
        let transfer = color.transfer == .pq ? "16" : (color.transfer == .hlg ? "18" : "1")
        let primaries = color.primaries == .bt2020 ? "9" : "1"
        let matrix = color.matrix == .bt2020 ? "9" : "1"
        try FFmpegTool.run([
            "-y", "-f", "lavfi", "-i", "\(source)=size=\(width)x\(height):rate=30,format=yuv420p10le",
            "-frames:v", "\(frames)", "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-b:v", "40M",
            "-tag:v", "hvc1", "-bsf:v",
            "hevc_metadata=colour_primaries=\(primaries):transfer_characteristics=\(transfer):matrix_coefficients=\(matrix):video_full_range_flag=0",
            url.path,
        ])
        return url
    }

    static func reference(source: URL, filterGraph: String, frames: Int) throws -> Data {
        try FFmpegTool.run([
            "-i", source.path, "-frames:v", "\(frames)", "-vf", "\(filterGraph),format=p010le", "-f", "rawvideo",
            "-",
        ])
    }

    static func ours(source: URL, chain: GPUFilterChain, frames: Int, context: GPUContext) async throws
        -> (data: Data, format: FrameFormat)
    {
        var data = Data()
        var format: FrameFormat?
        var count = 0
        for try await frame in HardwareDecoder(url: source).frames(context: context) {
            let output = try await chain.apply(to: frame, context: context)
            format = FrameFormat(output)
            for (index, plane) in output.planeData().enumerated() {
                let rowBytes = plane.width * 2 * (index == 0 ? 1 : 2)
                for y in 0..<plane.height {
                    data.append(contentsOf: plane.bytes[(y * plane.bytesPerRow)..<(y * plane.bytesPerRow + rowBytes)])
                }
            }
            count += 1
            if count == frames { break }
        }
        return (data, try #require(format))
    }

    static func psnr(_ lhs: Data, _ rhs: Data, width: Int, height: Int) throws -> PlanePSNR {
        let lumaCount = width * height
        let chromaPairs = ((width + 1) / 2) * ((height + 1) / 2)
        let frameSamples = lumaCount + chromaPairs * 2
        try #require(lhs.count == rhs.count, "sizes differ: \(lhs.count) vs \(rhs.count)")
        try #require(lhs.count % (frameSamples * 2) == 0)
        let frameCount = lhs.count / (frameSamples * 2)
        var squared = (y: 0.0, u: 0.0, v: 0.0)
        lhs.withUnsafeBytes { left in
            rhs.withUnsafeBytes { right in
                let a = left.bindMemory(to: UInt16.self)
                let b = right.bindMemory(to: UInt16.self)
                for frame in 0..<frameCount {
                    let base = frame * frameSamples
                    squared.y += sumOfSquaredDifferences(a, b, start: base, count: lumaCount, stride: 1)
                    squared.u += sumOfSquaredDifferences(a, b, start: base + lumaCount, count: chromaPairs, stride: 2)
                    squared.v += sumOfSquaredDifferences(
                        a, b, start: base + lumaCount + 1, count: chromaPairs, stride: 2)
                }
            }
        }
        func decibels(_ sum: Double, _ samples: Int) -> Double {
            let mse = sum / Double(samples * frameCount)
            return mse == 0 ? .infinity : 10 * log10(1023.0 * 1023.0 / mse)
        }
        return PlanePSNR(
            y: decibels(squared.y, lumaCount), u: decibels(squared.u, chromaPairs),
            v: decibels(squared.v, chromaPairs))
    }

    private static func sumOfSquaredDifferences(
        _ a: UnsafeBufferPointer<UInt16>, _ b: UnsafeBufferPointer<UInt16>, start: Int, count: Int, stride: Int
    ) -> Double {
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        let leftSource = UnsafeBufferPointer(rebasing: a[start..<(start + (count - 1) * stride + 1)])
        let rightSource = UnsafeBufferPointer(rebasing: b[start..<(start + (count - 1) * stride + 1)])
        left.withUnsafeMutableBufferPointer { destination in
            vDSP_vfltu16(leftSource.baseAddress!, vDSP_Stride(stride), destination.baseAddress!, 1, vDSP_Length(count))
        }
        right.withUnsafeMutableBufferPointer { destination in
            vDSP_vfltu16(rightSource.baseAddress!, vDSP_Stride(stride), destination.baseAddress!, 1, vDSP_Length(count))
        }
        vDSP.multiply(1.0 / 64.0, left, result: &left)
        vDSP.multiply(1.0 / 64.0, right, result: &right)
        let difference = vDSP.subtract(left, right)
        return Double(vDSP.sumOfSquares(difference))
    }
}

enum GPUTestSupport {
    static let context = GPUContext.shared
    static var isAvailable: Bool { context != nil }

    static func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "swift-ffmpeg-gpu-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
