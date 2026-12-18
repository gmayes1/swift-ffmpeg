import Foundation
import Testing

@testable import SwiftFFmpegGPU

enum GeometryParity {
    struct RawFormat: Sendable, CustomStringConvertible {
        let format: GPUPixelFormat
        let ffmpegName: String
        let bytesPerPixel: [Int]

        var description: String { ffmpegName }

        static let p010 = RawFormat(format: .yuv420p10, ffmpegName: "p010le", bytesPerPixel: [2, 4])
        static let p210 = RawFormat(format: .yuv422p10, ffmpegName: "p210le", bytesPerPixel: [2, 4])
        static let nv12 = RawFormat(format: .nv12, ffmpegName: "nv12", bytesPerPixel: [1, 2])
        static let rgba16f = RawFormat(format: .rgba16f, ffmpegName: "rgba64le", bytesPerPixel: [8])

        func planeSizes(width: Int, height: Int) -> [(width: Int, height: Int)] {
            bytesPerPixel.indices.map { format.planeSize($0, width: width, height: height) }
        }

        func frameBytes(width: Int, height: Int) -> Int {
            zip(planeSizes(width: width, height: height), bytesPerPixel).reduce(0) {
                $0 + $1.0.width * $1.0.height * $1.1
            }
        }
    }

    static func source(_ raw: RawFormat, width: Int, height: Int, in directory: URL) throws -> (url: URL, bytes: Data) {
        let url = directory.appending(path: "source-\(raw.ffmpegName)-\(width)x\(height).raw")
        let bytes = try FFmpegTool.run([
            "-f", "lavfi", "-i", "testsrc2=size=\(width)x\(height):rate=30", "-frames:v", "1",
            "-vf", "format=\(raw.ffmpegName)", "-f", "rawvideo", "-",
        ])
        try bytes.write(to: url)
        return (url, bytes)
    }

    static func reference(_ raw: RawFormat, source: URL, width: Int, height: Int, filterGraph: String) throws -> Data {
        try FFmpegTool.run([
            "-f", "rawvideo", "-pix_fmt", raw.ffmpegName, "-s", "\(width)x\(height)", "-i", source.path,
            "-frames:v", "1", "-vf", "\(filterGraph),format=\(raw.ffmpegName)", "-f", "rawvideo", "-",
        ])
    }

    static func frame(_ raw: RawFormat, bytes: Data, width: Int, height: Int, color: ColorDescription) throws
        -> GPUFrame
    {
        let source = raw.format == .rgba16f ? halves(fromRGBA64: bytes) : bytes
        let sizes = raw.planeSizes(width: width, height: height)
        let offsets = sizes.indices.map { plane in
            (0..<plane).reduce(0) { $0 + sizes[$1].width * sizes[$1].height * raw.bytesPerPixel[$1] }
        }
        return try GPUFrame(width: width, height: height, format: raw.format, color: color) { plane in
            let rowBytes = plane.width * raw.bytesPerPixel[plane.plane]
            source.withUnsafeBytes { input in
                for y in 0..<plane.height {
                    let start = offsets[plane.plane] + y * rowBytes
                    plane.bytes.baseAddress!.advanced(by: y * plane.bytesPerRow).copyMemory(
                        from: input.baseAddress!.advanced(by: start), byteCount: rowBytes)
                }
            }
        }
    }

    static func bytes(of frame: GPUFrame, _ raw: RawFormat) -> Data {
        var data = Data()
        for (index, plane) in frame.planeData().enumerated() {
            let rowBytes = plane.width * raw.bytesPerPixel[index]
            for y in 0..<plane.height {
                data.append(contentsOf: plane.bytes[(y * plane.bytesPerRow)..<(y * plane.bytesPerRow + rowBytes)])
            }
        }
        return data
    }

    static func comparable(_ reference: Data, _ raw: RawFormat) -> Data {
        raw.format == .rgba16f ? halves(fromRGBA64: reference) : reference
    }

    static func halves(fromRGBA64 data: Data) -> Data {
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
        let halves = values.map { Float16(Float($0) / 65535) }
        return halves.withUnsafeBytes { Data($0) }
    }

    static func samples10(_ data: Data) -> [UInt16] {
        data.withUnsafeBytes { $0.bindMemory(to: UInt16.self).map { $0 >> 6 } }
    }

    static func psnr10(_ lhs: [UInt16], _ rhs: [UInt16]) -> Double {
        let squared = zip(lhs, rhs).reduce(0.0) { $0 + pow(Double($1.0) - Double($1.1), 2) }
        let mse = squared / Double(lhs.count)
        return mse == 0 ? .infinity : 10 * log10(1023 * 1023 / mse)
    }

    static func report(_ line: String) {
        print("GEOMETRY-PARITY \(line)")
    }
}

extension GPUPipelineTests {
    fileprivate static let geometryColor = ColorDescription.hdr10

    fileprivate func p010Parity(_ chain: GPUFilterChain, filterGraph: String, label: String, frames: Int = 4)
        async throws
        -> PlanePSNR
    {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try FFmpegParity.fixture(in: directory, width: 1280, height: 720, frames: frames)
        let reference = try FFmpegParity.reference(source: source, filterGraph: filterGraph, frames: frames)
        let ours = try await FFmpegParity.ours(source: source, chain: chain, frames: frames, context: context)
        let psnr = try FFmpegParity.psnr(
            ours.data, reference, width: ours.format.width, height: ours.format.height)
        GeometryParity.report("p010 \(label) [\(filterGraph)] \(ours.format.width)x\(ours.format.height): \(psnr)")
        return psnr
    }

    fileprivate func rawParity(
        _ raw: GeometryParity.RawFormat, filter: any GPUFilter, filterGraph: String, width: Int = 640,
        height: Int = 360
    ) async throws -> (ours: Data, reference: Data, format: FrameFormat) {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try GeometryParity.source(raw, width: width, height: height, in: directory)
        let input = try GeometryParity.frame(
            raw, bytes: source.bytes, width: width, height: height, color: Self.geometryColor)
        let output = try await filter.apply(to: input, context: context)
        let reference = try GeometryParity.reference(
            raw, source: source.url, width: width, height: height, filterGraph: filterGraph)
        let ours = GeometryParity.bytes(of: output, raw)
        return (ours, GeometryParity.comparable(reference, raw), FrameFormat(output))
    }

    @Test func `every geometry kernel compiles`() throws {
        let kernels = [Crop.kernel, Pad.kernel, Flip.kernel, Transpose.kernel, Transpose.chromaKernel]
        try context.prepare(kernels)
        #expect(Set(kernels.map(\.name)).isSubset(of: context.compiledKernelNames))
    }

    @Test(.enabled(if: FFmpegTool.isAvailable))
    func `cropping P010 matches ffmpeg crop bit for bit`() async throws {
        let psnr = try await p010Parity(
            GPUFilterChain([Crop(x: 100, y: 50, width: 640, height: 360)]), filterGraph: "crop=640:360:100:50",
            label: "Crop")
        #expect(psnr.minimum == .infinity, "\(psnr)")
    }

    @Test(.enabled(if: FFmpegTool.isAvailable))
    func `padding P010 matches ffmpeg pad bit for bit`() async throws {
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try FFmpegParity.fixture(in: directory, width: 1280, height: 720, frames: 1)
        let graph = "pad=1440:900:80:90:color=0x3366CC"
        let reference = try FFmpegParity.reference(source: source, filterGraph: graph, frames: 1)
        let samples = GeometryParity.samples10(reference)
        let ffmpegCodes = (y: Int(samples[0]), cb: Int(samples[1440 * 900]), cr: Int(samples[1440 * 900 + 1]))
        let psnr = try await p010Parity(
            GPUFilterChain([
                Pad(
                    width: 1440, height: 900, x: 80, y: 90,
                    color: .codes(y: ffmpegCodes.y, cb: ffmpegCodes.cb, cr: ffmpegCodes.cr))
            ]), filterGraph: graph, label: "Pad(codes)", frames: 1)
        #expect(psnr.minimum == .infinity, "\(psnr)")

        let format = FrameFormat(width: 1440, height: 900, pixelFormat: .yuv420p10, color: Self.geometryColor)
        let ours = PadColor.rgb(red: 0x33 / 255, green: 0x66 / 255, blue: 0xCC / 255).planeValues(for: format)
        let scale = YCbCrParameters(color: Self.geometryColor, format: .yuv420p10).codeScale
        let ourCodes = (
            Int((ours[0].x * scale).rounded()), Int((ours[1].x * scale).rounded()), Int((ours[1].y * scale).rounded())
        )
        let rgbPSNR = try await p010Parity(
            GPUFilterChain([
                Pad(
                    width: 1440, height: 900, x: 80, y: 90,
                    color: .rgb(red: 0x33 / 255, green: 0x66 / 255, blue: 0xCC / 255))
            ]),
            filterGraph: graph, label: "Pad(rgb)", frames: 1)
        GeometryParity.report(
            "pad fill 0x3366CC BT.2020 video range: ffmpeg Y/Cb/Cr \(ffmpegCodes.y)/\(ffmpegCodes.cb)/\(ffmpegCodes.cr), ours \(ourCodes.0)/\(ourCodes.1)/\(ourCodes.2), whole frame \(rgbPSNR)"
        )
        #expect(
            abs(ourCodes.0 - ffmpegCodes.y) <= 3 && abs(ourCodes.1 - ffmpegCodes.cb) <= 4
                && abs(ourCodes.2 - ffmpegCodes.cr) <= 4)
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), arguments: Transpose.Direction.allCases)
    func `transposing P010 matches ffmpeg transpose bit for bit`(direction: Transpose.Direction) async throws {
        let psnr = try await p010Parity(
            GPUFilterChain([Transpose(direction)]), filterGraph: "transpose=\(direction.rawValue)",
            label: "Transpose(\(direction))")
        #expect(psnr.minimum == .infinity, "\(psnr)")
    }

    @Test(
        .enabled(if: FFmpegTool.isAvailable),
        arguments: [
            (Flip.horizontal, "hflip"), (Flip.vertical, "vflip"),
            (Flip(horizontal: true, vertical: true), "hflip,vflip"),
        ])
    func `flipping P010 matches ffmpeg hflip and vflip bit for bit`(flip: Flip, graph: String) async throws {
        let psnr = try await p010Parity(GPUFilterChain([flip]), filterGraph: graph, label: "Flip")
        #expect(psnr.minimum == .infinity, "\(psnr)")
    }

    @Test(
        .enabled(if: FFmpegTool.isAvailable),
        arguments: [
            (Rotate.Angle.degrees90, "transpose=clock"), (.degrees180, "hflip,vflip"),
            (.degrees270, "transpose=cclock"),
        ])
    func `rotating P010 matches ffmpeg bit for bit`(angle: Rotate.Angle, graph: String) async throws {
        let psnr = try await p010Parity(GPUFilterChain([Rotate(angle)]), filterGraph: graph, label: "Rotate(\(angle))")
        #expect(psnr.minimum == .infinity, "\(psnr)")
    }

    @Test(.enabled(if: FFmpegTool.isAvailable))
    func `crop then scale then transpose runs as one submission and matches ffmpeg`() async throws {
        let chain = GPUFilterChain([
            Crop(x: 160, y: 90, width: 960, height: 540), Scale(width: 640, height: 360), Transpose(.clockwise),
        ])
        let source = try Self.p010(
            width: 1280, height: 720, luma: { x, y in UInt16(64 + (x + y) % 800) }, chroma: { _, _ in (500, 520) })
        let before = context.telemetry.snapshot.gpuSubmissions
        let output = try await chain.apply(to: source, context: context)
        #expect(context.telemetry.snapshot.gpuSubmissions - before == 1)
        #expect(output.width == 360 && output.height == 640 && output.pixelFormat == .yuv420p10)
        let psnr = try await p010Parity(
            chain,
            filterGraph: "crop=960:540:160:90,scale=640:360:flags=lanczos+accurate_rnd+full_chroma_int,transpose=clock",
            label: "Crop→Scale→Transpose")
        #expect(psnr.minimum >= 55, "\(psnr)")
    }

    @Test(
        .enabled(if: FFmpegTool.isAvailable),
        arguments: [
            GeometryParity.RawFormat.p210, .nv12, .rgba16f,
        ])
    func `crop pad and flip match ffmpeg bit for bit in every format`(raw: GeometryParity.RawFormat) async throws {
        let cropX = raw.format == .rgba16f ? 33 : 34
        let cropY = raw.format.chromaSubsampling.vertical == 2 ? 20 : 21
        let fill = raw.format == .rgba16f ? "0x3366CC" : "black"
        let cases: [(any GPUFilter, String)] = [
            (Crop(x: cropX, y: cropY, width: 320, height: 180), "crop=320:180:\(cropX):\(cropY)"),
            (Flip.horizontal, "hflip"), (Flip.vertical, "vflip"),
            (Rotate(.degrees180), "hflip,vflip"),
        ]
        for (filter, graph) in cases {
            let result = try await rawParity(raw, filter: filter, filterGraph: graph)
            let exact = result.ours == result.reference
            GeometryParity.report("\(raw) \(type(of: filter)) [\(graph)]: \(exact ? "bit-exact" : "DIFFERS")")
            #expect(exact, "\(raw) \(graph)")
        }
        let padGraph = "pad=720:400:40:20:color=\(fill)"
        let referencePad = try await rawParity(
            raw, filter: Pad(width: 720, height: 400, x: 40, y: 20), filterGraph: padGraph)
        let padColor: PadColor
        switch raw.format {
        case .rgba16f:
            padColor = .rgb(red: 0x33 / 255, green: 0x66 / 255, blue: 0xCC / 255)
        default:
            let bytes = [UInt8](referencePad.reference)
            let lumaCount = 720 * 400
            if raw.format.bitDepth == 10 {
                let value = { (offset: Int) in Int(UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8) >> 6 }
                padColor = .codes(y: value(0), cb: value(lumaCount * 2), cr: value(lumaCount * 2 + 2))
            } else {
                padColor = .codes(y: Int(bytes[0]), cb: Int(bytes[lumaCount]), cr: Int(bytes[lumaCount + 1]))
            }
        }
        let pad = try await rawParity(
            raw, filter: Pad(width: 720, height: 400, x: 40, y: 20, color: padColor), filterGraph: padGraph)
        let exact =
            raw.format.bitDepth == 10
            ? GeometryParity.samples10(pad.ours) == GeometryParity.samples10(pad.reference) : pad.ours == pad.reference
        let containerNote =
            pad.ours == pad.reference
            ? "" : " (10-bit codes equal; ffmpeg leaves non-zero low padding bits in the fill)"
        GeometryParity.report(
            "\(raw) Pad(\(padColor)) [\(padGraph)]: \(exact ? "bit-exact" : "DIFFERS")\(containerNote)")
        #expect(exact, "\(raw) \(padGraph)")
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), arguments: [GeometryParity.RawFormat.nv12, .rgba16f])
    func `transpose and rotate match ffmpeg bit for bit for NV12 and RGBA16F`(raw: GeometryParity.RawFormat)
        async throws
    {
        for direction in Transpose.Direction.allCases {
            let result = try await rawParity(
                raw, filter: Transpose(direction), filterGraph: "transpose=\(direction.rawValue)")
            let exact = result.ours == result.reference
            GeometryParity.report("\(raw) Transpose(\(direction)): \(exact ? "bit-exact" : "DIFFERS")")
            #expect(exact, "\(raw) transpose=\(direction.rawValue)")
        }
        for (angle, graph) in [(Rotate.Angle.degrees90, "transpose=clock"), (.degrees270, "transpose=cclock")] {
            let result = try await rawParity(raw, filter: Rotate(angle), filterGraph: graph)
            let exact = result.ours == result.reference
            GeometryParity.report("\(raw) Rotate(\(angle)): \(exact ? "bit-exact" : "DIFFERS")")
            #expect(exact, "\(raw) \(graph)")
        }
    }

    @Test(.enabled(if: FFmpegTool.isAvailable), arguments: Transpose.Direction.allCases)
    func `transposing P210 keeps luma exact and resamples chroma back to 4-2-2`(direction: Transpose.Direction)
        async throws
    {
        let (width, height) = (640, 360)
        let result = try await rawParity(
            .p210, filter: Transpose(direction), filterGraph: "transpose=\(direction.rawValue)", width: width,
            height: height)
        #expect(result.format.width == height && result.format.height == width)
        let ours = GeometryParity.samples10(result.ours)
        let reference = GeometryParity.samples10(result.reference)
        let lumaCount = width * height
        let lumaPSNR = GeometryParity.psnr10(Array(ours[..<lumaCount]), Array(reference[..<lumaCount]))
        let chromaPSNR = GeometryParity.psnr10(Array(ours[lumaCount...]), Array(reference[lumaCount...]))
        GeometryParity.report(
            String(
                format: "p210le Transpose(\(direction)): luma %@, chroma %.2f dB vs ffmpeg's auto-scaled path",
                lumaPSNR.isInfinite ? "bit-exact" : String(format: "%.2f dB", lumaPSNR), chromaPSNR))
        #expect(lumaPSNR == .infinity)
        #expect(chromaPSNR >= 32)

        let sited =
            "scale=in_chroma_loc=left:flags=lanczos+accurate_rnd+full_chroma_int+full_chroma_inp,format=yuv444p10le,"
            + "transpose=\(direction.rawValue),scale=out_chroma_loc=left:flags=lanczos+accurate_rnd+full_chroma_int"
        let matched = try await rawParity(
            .p210, filter: Transpose(direction), filterGraph: sited, width: width, height: height)
        let matchedReference = GeometryParity.samples10(matched.reference)
        let matchedPSNR = GeometryParity.psnr10(Array(ours[lumaCount...]), Array(matchedReference[lumaCount...]))
        GeometryParity.report(
            String(
                format:
                    "p210le Transpose(\(direction)): chroma %.2f dB vs ffmpeg Lanczos via yuv444p10 with left chroma siting",
                matchedPSNR))
        #expect(matchedPSNR >= 60)

        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try GeometryParity.source(.p210, width: width, height: height, in: directory)
        let input = GeometryParity.samples10(source.bytes)
        let expected = Self.cositedTranspose422Chroma(
            input: Array(input[lumaCount...]), width: width, height: height, direction: direction)
        #expect(Array(ours[lumaCount...]) == expected)
    }

    @Test(arguments: [Rotate.Angle.degrees90, .degrees270])
    func `rotating P210 by a quarter turn equals the matching transpose`(angle: Rotate.Angle) async throws {
        let source = try GPUFrame(width: 64, height: 36, format: .yuv422p10, color: .hdr10) { plane in
            for y in 0..<plane.height {
                let row = plane.row(y, as: UInt16.self)
                for x in 0..<(plane.bytesPerRow / 2) { row[x] = UInt16((x * 37 + y * 101) % 1024) << 6 }
            }
        }
        let rotated = try await Rotate(angle).apply(to: source, context: context)
        let transposed = try await Transpose(angle == .degrees90 ? .clockwise : .counterclockwise)
            .apply(to: source, context: context)
        #expect(GeometryParity.bytes(of: rotated, .p210) == GeometryParity.bytes(of: transposed, .p210))
    }

    @Test(.enabled(if: FFmpegTool.isAvailable))
    func `transposing P210 twice keeps chroma at least as close to the source as ffmpeg does`() async throws {
        let (width, height) = (640, 360)
        let lumaCount = width * height
        let directory = try GPUTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try GeometryParity.source(.p210, width: width, height: height, in: directory)
        let input = try GeometryParity.frame(
            .p210, bytes: source.bytes, width: width, height: height, color: Self.geometryColor)
        let roundTrip = try await GPUFilterChain([Transpose(.counterclockwiseFlip), Transpose(.counterclockwiseFlip)])
            .apply(to: input, context: context)
        let original = GeometryParity.samples10(source.bytes)
        let ours = GeometryParity.samples10(GeometryParity.bytes(of: roundTrip, .p210))
        let ffmpeg = GeometryParity.samples10(
            try GeometryParity.reference(
                .p210, source: source.url, width: width, height: height, filterGraph: "transpose=0,transpose=0"))
        #expect(Array(ours[..<lumaCount]) == Array(original[..<lumaCount]))
        let oursPSNR = GeometryParity.psnr10(Array(ours[lumaCount...]), Array(original[lumaCount...]))
        let ffmpegPSNR = GeometryParity.psnr10(Array(ffmpeg[lumaCount...]), Array(original[lumaCount...]))
        GeometryParity.report(
            String(
                format: "p210le transpose round trip chroma vs source: ours %.2f dB, ffmpeg %.2f dB", oursPSNR,
                ffmpegPSNR))
        #expect(oursPSNR >= ffmpegPSNR)
    }

    fileprivate static func cositedTranspose422Chroma(
        input: [UInt16], width: Int, height: Int, direction: Transpose.Direction
    )
        -> [UInt16]
    {
        let halfPel = [157, -35, 6]
        let decimation = [128, 78, 0, -17, 0, 3]
        let inputChromaWidth = (width + 1) / 2
        let outputChromaWidth = (height + 1) / 2
        let outputHeight = width
        func code(_ k: Int, _ row: Int, _ component: Int) -> Int {
            Int(input[(row * inputChromaWidth + min(max(k, 0), inputChromaWidth - 1)) * 2 + component])
        }
        func column(_ u: Int, _ row: Int, _ component: Int) -> Int {
            if u % 2 == 0 { return code(u / 2, row, component) * 256 }
            let k = (u - 1) / 2
            return (0..<3).reduce(0) {
                $0 + halfPel[$1] * (code(k - $1, row, component) + code(k + 1 + $1, row, component))
            }
        }
        var output = [UInt16](repeating: 0, count: outputChromaWidth * outputHeight * 2)
        for cy in 0..<outputHeight {
            for cx in 0..<outputChromaWidth {
                let ox = cx * 2
                let u = (direction == .counterclockwise || direction == .clockwiseFlip) ? width - 1 - cy : cy
                let v = (direction == .clockwise || direction == .clockwiseFlip) ? height - 1 - ox : ox
                for component in 0..<2 {
                    var sum = decimation[0] * column(u, v, component)
                    for d in 1..<6 where decimation[d] != 0 {
                        sum +=
                            decimation[d]
                            * (column(u, max(v - d, 0), component) + column(u, min(v + d, height - 1), component))
                    }
                    output[(cy * outputChromaWidth + cx) * 2 + component] = UInt16(
                        min(max((sum + 32768) >> 16, 0), 1023))
                }
            }
        }
        return output
    }

    @Test func `crop and pad reject offsets and sizes that split a chroma sample`() throws {
        func format(_ pixelFormat: GPUPixelFormat, _ width: Int = 640, _ height: Int = 360) -> FrameFormat {
            FrameFormat(width: width, height: height, pixelFormat: pixelFormat, color: .sdr709)
        }
        #expect(throws: GPUError.self) {
            try Crop(x: 1, y: 0, width: 320, height: 180).outputFormat(for: format(.yuv420p10))
        }
        #expect(throws: GPUError.self) {
            try Crop(x: 0, y: 1, width: 320, height: 180).outputFormat(for: format(.nv12))
        }
        #expect(throws: GPUError.self) {
            try Crop(x: 0, y: 0, width: 321, height: 180).outputFormat(for: format(.yuv422p10))
        }
        #expect(throws: GPUError.self) {
            try Crop(x: 400, y: 0, width: 320, height: 180).outputFormat(for: format(.rgba16f))
        }
        #expect(throws: Never.self) {
            try Crop(x: 0, y: 1, width: 320, height: 181).outputFormat(for: format(.yuv422p10))
        }
        #expect(throws: Never.self) {
            try Crop(x: 1, y: 1, width: 321, height: 181).outputFormat(for: format(.rgba16f))
        }
        #expect(throws: GPUError.self) {
            try Pad(width: 700, height: 400, x: 1, y: 0).outputFormat(for: format(.yuv420p10))
        }
        #expect(throws: GPUError.self) { try Pad(width: 700, height: 401, x: 0, y: 0).outputFormat(for: format(.nv12)) }
        #expect(throws: GPUError.self) {
            try Pad(width: 700, height: 400).outputFormat(for: format(.yuv420p10, 639, 360))
        }
        #expect(throws: GPUError.self) { try Pad(width: 600, height: 400).outputFormat(for: format(.yuv420p10)) }
        #expect(throws: Never.self) {
            try Pad(width: 700, height: 401, x: 2, y: 1).outputFormat(for: format(.yuv422p10))
        }
    }

    @Test func `pad colours follow the frame's matrix and range`() {
        func codes(_ color: PadColor, _ description: ColorDescription, _ pixelFormat: GPUPixelFormat = .yuv420p10)
            -> [Int]
        {
            let format = FrameFormat(width: 2, height: 2, pixelFormat: pixelFormat, color: description)
            let values = color.planeValues(for: format)
            let scale = YCbCrParameters(color: description, format: pixelFormat).codeScale
            return [values[0].x, values[1].x, values[1].y].map { Int(($0 * scale).rounded()) }
        }
        var full = ColorDescription.hdr10
        full.range = .full
        #expect(codes(.black, .hdr10) == [64, 512, 512])
        #expect(codes(.black, full) == [0, 512, 512])
        #expect(codes(.rgb(red: 1, green: 1, blue: 1), .sdr709) == [940, 512, 512])
        #expect(codes(.rgb(red: 1, green: 1, blue: 1), .sdr709, .nv12) == [235, 128, 128])
        #expect(codes(.rgb(red: 1, green: 0, blue: 0), .sdr709) == [250, 409, 960])
        #expect(codes(.rgb(red: 1, green: 0, blue: 0), .hdr10) == [294, 387, 960])
        #expect(codes(.ycbcr(y: 0.5, cb: 0, cr: 0), .hdr10) == [502, 512, 512])
        let rgb = PadColor.codes(y: 940, cb: 512, cr: 512).planeValues(
            for: FrameFormat(width: 2, height: 2, pixelFormat: .rgba16f, color: .sdr709))
        #expect(abs(rgb[0].x - 1) < 1e-6 && abs(rgb[0].y - 1) < 1e-6 && abs(rgb[0].z - 1) < 1e-6 && rgb[0].w == 1)
    }
}
