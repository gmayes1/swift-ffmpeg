import CoreMedia
import CoreVideo
import Metal
import Synchronization

public struct FrameFormat: Sendable, Hashable {
    public var width: Int
    public var height: Int
    public var pixelFormat: GPUPixelFormat
    public var color: ColorDescription

    public init(width: Int, height: Int, pixelFormat: GPUPixelFormat, color: ColorDescription) {
        self.width = width
        self.height = height
        self.pixelFormat = pixelFormat
        self.color = color
    }

    public init(_ frame: GPUFrame) {
        self.init(width: frame.width, height: frame.height, pixelFormat: frame.pixelFormat, color: frame.color)
    }
}

public struct FrameTextures {
    public let format: FrameFormat
    public let planes: [any MTLTexture]
}

public protocol GPUFilter: Sendable {
    func outputFormat(for input: FrameFormat) throws -> FrameFormat
    func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws
}

extension GPUFilter {
    public func apply(to frame: GPUFrame, context: GPUContext) async throws -> GPUFrame {
        try await GPUFilterChain([self]).apply(to: frame, context: context)
    }
}

public struct GPUFilterChain: Sendable {
    public let filters: [any GPUFilter]
    private let pools = OutputPools()

    public init(_ filters: [any GPUFilter]) {
        self.filters = filters
    }

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        try filters.reduce(input) { try $1.outputFormat(for: $0) }
    }

    public func apply(to frame: GPUFrame, context: GPUContext) async throws -> GPUFrame {
        guard !filters.isEmpty else { return frame }
        var formats = [FrameFormat(frame)]
        for filter in filters {
            let next = try filter.outputFormat(for: formats.last!)
            guard next.width > 0, next.height > 0 else {
                throw GPUError.invalidArgument("\(type(of: filter)) produced an empty frame")
            }
            formats.append(next)
        }
        let final = formats.last!
        let output = try pools.makeBuffer(
            context: context, width: final.width, height: final.height, format: final.pixelFormat)
        let outputPlanes = try output.withUnsafeBuffer { pixelBuffer in
            final.color.apply(to: pixelBuffer)
            return try context.planeTextures(of: pixelBuffer, format: final.pixelFormat, writable: true)
        }
        let inputPlanes = try frame.buffer.withUnsafeBuffer { pixelBuffer in
            try context.planeTextures(of: pixelBuffer, format: frame.pixelFormat, writable: false)
        }
        let filters = self.filters
        let label = filters.map { String(describing: type(of: $0)) }.joined(separator: "→")
        try await context.submit(
            label: label, resources: inputPlanes.textures + outputPlanes.textures, keepAlive: [frame.buffer]
        ) { pass in
            var current = FrameTextures(format: formats[0], planes: inputPlanes.textures)
            for (index, filter) in filters.enumerated() {
                let format = formats[index + 1]
                let target: FrameTextures
                if index == filters.count - 1 {
                    target = FrameTextures(format: format, planes: outputPlanes.textures)
                } else {
                    let planes = try format.pixelFormat.planeTextureFormats.enumerated().map { plane, metalFormat in
                        let size = format.pixelFormat.planeSize(plane, width: format.width, height: format.height)
                        return try pass.scratchTexture(width: size.width, height: size.height, format: metalFormat)
                    }
                    target = FrameTextures(format: format, planes: planes)
                }
                try filter.encode(current, into: target, pass: &pass)
                current = target
            }
        }
        return try GPUFrame(
            buffer: CVReadOnlyPixelBuffer(output), presentationTime: frame.presentationTime,
            duration: frame.duration, color: final.color)
    }
}

final class OutputPools: Sendable {
    private struct Key: Hashable {
        let width: Int
        let height: Int
        let format: GPUPixelFormat
    }

    private let pools = Mutex<[Key: CVMutablePixelBuffer.Pool]>([:])

    func makeBuffer(context: GPUContext, width: Int, height: Int, format: GPUPixelFormat) throws
        -> CVMutablePixelBuffer
    {
        let key = Key(width: width, height: height, format: format)
        let pool = try pools.withLock { pools in
            if let existing = pools[key] { return existing }
            let created = try context.makePool(width: width, height: height, format: format)
            pools[key] = created
            return created
        }
        do {
            return try pool.makeMutablePixelBuffer()
        } catch {
            throw GPUError.poolAllocationFailed("\(error)")
        }
    }
}
