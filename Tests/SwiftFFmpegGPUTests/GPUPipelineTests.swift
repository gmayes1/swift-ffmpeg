import CoreMedia
import Foundation
import Testing

@testable import SwiftFFmpegGPU

@Suite(.serialized, .enabled(if: GPUTestSupport.isAvailable))
struct GPUPipelineTests {
    let context: GPUContext

    init() throws {
        context = try #require(GPUTestSupport.context)
    }

    static func p010(width: Int, height: Int, luma: (Int, Int) -> UInt16, chroma: (Int, Int) -> (UInt16, UInt16))
        throws -> GPUFrame
    {
        try GPUFrame(width: width, height: height, format: .yuv420p10, color: .hdr10) { plane in
            for y in 0..<plane.height {
                let row = plane.row(y, as: UInt16.self)
                for x in 0..<plane.width {
                    if plane.plane == 0 {
                        row[x] = luma(x, y) << 6
                    } else {
                        let (cb, cr) = chroma(x, y)
                        row[2 * x] = cb << 6
                        row[2 * x + 1] = cr << 6
                    }
                }
            }
        }
    }

    static func codes(_ frame: GPUFrame) -> (luma: [UInt16], chroma: [UInt16]) {
        frame.planeData().enumerated().map { index, plane in
            let perRow = index == 0 ? plane.width : plane.width * 2
            return (0..<plane.height).flatMap { y in plane.row(y, as: UInt16.self).prefix(perRow).map { $0 >> 6 } }
        }.splat()
    }

    @Test func `every built-in kernel compiles`() throws {
        let kernels = [
            Scale.kernel, ConvertPixelFormat.ycbcrToRGBA, ConvertPixelFormat.rgbaToLuma,
            ConvertPixelFormat.rgbaToChroma, ConvertPixelFormat.copyPlane,
        ]
        try context.prepare(kernels)
        #expect(Set(kernels.map(\.name)).isSubset(of: context.compiledKernelNames))
    }

    @Test func `a chain of filters runs as one GPU submission`() async throws {
        let source = try Self.p010(width: 640, height: 360, luma: { x, _ in UInt16(200 + x % 400) }, chroma: { _, _ in (500, 520) })
        let chain = GPUFilterChain([
            Scale(width: 320, height: 180), ConvertPixelFormat(to: .rgba16f), ConvertPixelFormat(to: .yuv420p10),
        ])
        let before = context.telemetry.snapshot.gpuSubmissions
        let output = try await chain.apply(to: source, context: context)
        #expect(context.telemetry.snapshot.gpuSubmissions - before == 1)
        #expect(output.width == 320 && output.pixelFormat == .yuv420p10)
        #expect(output.color.matrix == .bt2020)
    }

    @Test func `reading or filling pixels on the CPU is counted`() throws {
        let before = context.telemetry.snapshot.cpuPixelAccesses
        let frame = try Self.p010(width: 64, height: 64, luma: { _, _ in 512 }, chroma: { _, _ in (512, 512) })
        _ = frame.planeData()
        #expect(context.telemetry.snapshot.cpuPixelAccesses - before == 2)
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), arguments: [(1920, 1080), (960, 540), (2560, 1440)])
    func `Lanczos scaling matches ffmpeg's software Lanczos`(size: (Int, Int)) async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try FFmpegParity.fixture(in: directory, width: 1280, height: 720, frames: 4)
        let reference = try FFmpegParity.reference(
            source: source, filterGraph: "scale=\(size.0):\(size.1):flags=lanczos+accurate_rnd+full_chroma_int",
            frames: 4)
        let ours = try await FFmpegParity.ours(
            source: source, chain: GPUFilterChain([Scale(width: size.0, height: size.1)]), frames: 4, context: context)
        let psnr = try FFmpegParity.psnr(ours.data, reference, width: size.0, height: size.1)
        #expect(psnr.minimum >= 55, "\(psnr)")
    }

    @Test(arguments: [ResampleKernel.lanczos(), .bicubic(), .bilinear])
    func `scaling a flat frame keeps every code value`(kernel: ResampleKernel) async throws {
        let source = try Self.p010(width: 640, height: 360, luma: { _, _ in 700 }, chroma: { _, _ in (400, 600) })
        let scaled = try await Scale(width: 320, height: 180, kernel: kernel).apply(to: source, context: context)
        #expect(scaled.width == 320 && scaled.height == 180)
        #expect(scaled.pixelFormat == .yuv420p10)
        #expect(scaled.color == .hdr10)
        let (luma, chroma) = Self.codes(scaled)
        #expect(luma.allSatisfy { $0 == 700 })
        #expect(stride(from: 0, to: chroma.count, by: 2).allSatisfy { chroma[$0] == 400 && chroma[$0 + 1] == 600 })
    }

    @Test func `upscaling a horizontal ramp stays monotonic and in range`() async throws {
        let source = try Self.p010(
            width: 256, height: 64, luma: { x, _ in UInt16(64 + x * 3) }, chroma: { _, _ in (512, 512) })
        let scaled = try await Scale(width: 1024, height: 128).apply(to: source, context: context)
        let (luma, _) = Self.codes(scaled)
        let row = Array(luma[(64 * 1024)..<(65 * 1024)])
        #expect(row.first! >= 63 && row.first! <= 66)
        #expect(row.last! >= 826 && row.last! <= 830)
        let interior = row[8..<(row.count - 8)]
        #expect(zip(interior, interior.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func `in-gamut YCbCr to RGB and back is within one luma code value`() async throws {
        let source = try Self.p010(
            width: 128, height: 64,
            luma: { x, y in UInt16(300 + (x * 7 + y * 3) % 400) },
            chroma: { x, y in (UInt16(462 + (x * 5) % 100), UInt16(462 + (y * 11) % 100)) })
        let rgb = try await ConvertPixelFormat(to: .rgba16f).apply(to: source, context: context)
        #expect(rgb.pixelFormat == .rgba16f)
        let back = try await ConvertPixelFormat(to: .yuv420p10).apply(to: rgb, context: context)
        let original = Self.codes(source)
        let roundTrip = Self.codes(back)
        let lumaError = zip(original.luma, roundTrip.luma).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(lumaError <= 1)
    }

    @Test func `a 10-bit HDR10 encode decodes back as 10-bit HDR10 with every frame`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "round-trip.mov")
        var color = ColorDescription.hdr10
        color.contentLightLevel = Data([0x03, 0xE8, 0x01, 0x90])
        let encoder = try HardwareEncoder(
            outputURL: url, width: 1280, height: 720, color: color, bitDepth: 10,
            settings: EncoderSettings(rateControl: .averageBitRate(8_000_000)), context: context)
        let frameCount = 30
        for index in 0..<frameCount {
            let frame = try GPUFrame(
                width: 1280, height: 720, format: .yuv420p10, color: color,
                presentationTime: CMTime(value: CMTimeValue(index), timescale: 30),
                duration: CMTime(value: 1, timescale: 30)
            ) { plane in
                for y in 0..<plane.height {
                    let row = plane.row(y, as: UInt16.self)
                    for x in 0..<(plane.plane == 0 ? plane.width : plane.width * 2) {
                        row[x] = UInt16(64 + (x + y + index * 8) % 876) << 6
                    }
                }
            }
            try await encoder.encode(frame)
        }
        try await encoder.finish()

        let decoder = HardwareDecoder(url: url)
        let info = try await decoder.info()
        #expect(info.width == 1280 && info.height == 720)
        #expect(info.codec == kCMVideoCodecType_HEVC)
        var decoded: [GPUFrame] = []
        for try await frame in decoder.frames(context: context) { decoded.append(frame) }
        #expect(decoded.count == frameCount)
        #expect(decoded.allSatisfy { $0.pixelFormat == .yuv420p10 })
        #expect(decoded.first?.color.primaries == .bt2020)
        #expect(decoded.first?.color.transfer == .pq)
        #expect(decoded.first?.color.matrix == .bt2020)
        #expect(decoded.first?.color.contentLightLevel == color.contentLightLevel)
        let times = decoded.map(\.presentationTime.seconds)
        #expect(times == times.sorted())
    }

    @Test func `untagged input stays untagged instead of gaining invented BT.709 tags`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "untagged.mov")
        let encoder = try HardwareEncoder(
            outputURL: url, width: 640, height: 360, color: .unspecified, bitDepth: 10, context: context)
        for index in 0..<5 {
            let frame = try GPUFrame(
                width: 640, height: 360, format: .yuv420p10, color: .unspecified,
                presentationTime: CMTime(value: CMTimeValue(index), timescale: 30),
                duration: CMTime(value: 1, timescale: 30)
            ) { plane in
                for y in 0..<plane.height { plane.row(y, as: UInt16.self).update(repeating: 512 << 6) }
            }
            #expect(frame.color.primaries == nil && frame.color.transfer == nil)
            try await encoder.encode(frame)
        }
        try await encoder.finish()
        var decoded: [GPUFrame] = []
        for try await frame in HardwareDecoder(url: url).frames(context: context) { decoded.append(frame) }
        #expect(decoded.count == 5)
        #expect(decoded.allSatisfy { $0.color.primaries == nil && $0.color.transfer == nil })
    }

    @Test func `the transcoder scales 4K-shaped input on the GPU without CPU pixel access`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mov")
        let encoder = try HardwareEncoder(
            outputURL: source, width: 1920, height: 1080, color: .hdr10, bitDepth: 10,
            settings: EncoderSettings(rateControl: .averageBitRate(20_000_000)), context: context)
        for index in 0..<20 {
            let frame = try Self.p010(
                width: 1920, height: 1080, luma: { x, y in UInt16(64 + (x / 4 + y / 4 + index) % 876) },
                chroma: { _, _ in (512, 512) })
            try await encoder.encode(
                GPUFrame(
                    buffer: frame.buffer, presentationTime: CMTime(value: CMTimeValue(index), timescale: 24),
                    duration: CMTime(value: 1, timescale: 24)))
        }
        try await encoder.finish()

        let output = directory.appending(path: "scaled.mov")
        let report = try await GPUTranscoder(
            input: source, output: output, filters: [Scale(width: 960, height: 540)]
        ).run(context: context)
        #expect(report.frames == 20)
        #expect(report.telemetry.cpuPixelAccesses == 0)
        #expect(report.telemetry.gpuSubmissions == 20)
        let info = try await HardwareDecoder(url: output).info()
        #expect(info.width == 960 && info.height == 540)
    }
}

extension Array where Element == [UInt16] {
    fileprivate func splat() -> (luma: [UInt16], chroma: [UInt16]) {
        (self.first ?? [], self.dropFirst().first ?? [])
    }
}
