import CoreMedia
import CoreVideo
import Metal
import Synchronization

public protocol GPUFilter: Sendable {
    func apply(to frame: GPUFrame, context: GPUContext) async throws -> GPUFrame
}

public enum ResampleKernel: Sendable, Hashable {
    case lanczos(taps: Int = 3)
    case bicubic(sharpness: Float = 0.6)
    case bilinear

    var kind: UInt32 {
        switch self {
        case .lanczos: 0
        case .bicubic: 1
        case .bilinear: 2
        }
    }

    var parameter: Float {
        switch self {
        case .lanczos(let taps): Float(taps)
        case .bicubic(let sharpness): sharpness
        case .bilinear: 1
        }
    }
}

struct ResampleParams: BitwiseCopyable {
    var scale: Float
    var phase: Float
    var axis: UInt32
    var sourceLength: UInt32
    var kernelKind: UInt32
    var kernelParameter: Float
}

struct YCbCrParams: BitwiseCopyable {
    var kr: Float
    var kb: Float
    var codeScale: Float
    var lumaOffset: Float
    var lumaRange: Float
    var chromaOffset: Float
    var chromaRange: Float
    var chromaShiftX: UInt32
    var chromaShiftY: UInt32

    init(color: ColorDescription, format: GPUPixelFormat) {
        let coefficients = color.lumaCoefficients
        kr = coefficients.kr
        kb = coefficients.kb
        let depthScale = Float(1 << (format.bitDepth - 8))
        codeScale = format.bitDepth == 10 ? 65535.0 / 64.0 : 255.0
        if color.range == .video {
            lumaOffset = 16 * depthScale
            lumaRange = 219 * depthScale
            chromaRange = 224 * depthScale
        } else {
            let maxCode = Float((1 << format.bitDepth) - 1)
            lumaOffset = 0
            lumaRange = maxCode
            chromaRange = maxCode
        }
        chromaOffset = 128 * depthScale
        let subsampling = format.chromaSubsampling
        chromaShiftX = subsampling.horizontal == 2 ? 1 : 0
        chromaShiftY = subsampling.vertical == 2 ? 1 : 0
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

struct FrameRender {
    let inputTextures: [any MTLTexture]
    let outputTextures: [any MTLTexture]
}

extension GPUContext {
    func render(
        _ frame: GPUFrame, label: String, width: Int, height: Int, format: GPUPixelFormat, color: ColorDescription,
        pools: OutputPools, encode: (inout ComputePass, FrameRender) throws -> Void
    ) async throws -> GPUFrame {
        let output = try pools.makeBuffer(context: self, width: width, height: height, format: format)
        let outputTextures = try output.withUnsafeBuffer { pixelBuffer in
            color.apply(to: pixelBuffer)
            return try planeTextures(of: pixelBuffer, format: format, writable: true)
        }
        let inputTextures = try frame.buffer.withUnsafeBuffer { pixelBuffer in
            try planeTextures(of: pixelBuffer, format: frame.pixelFormat, writable: false)
        }
        let render = FrameRender(inputTextures: inputTextures.textures, outputTextures: outputTextures.textures)
        try await submit(label: label, resources: render.inputTextures + render.outputTextures, keepAlive: [frame.buffer]) {
            pass in
            try encode(&pass, render)
        }
        return try GPUFrame(
            buffer: CVReadOnlyPixelBuffer(output), presentationTime: frame.presentationTime,
            duration: frame.duration)
    }
}

public struct Scale: GPUFilter {
    public let width: Int
    public let height: Int
    public let kernel: ResampleKernel
    private let pools = OutputPools()

    public init(width: Int, height: Int, kernel: ResampleKernel = .lanczos()) {
        self.width = width
        self.height = height
        self.kernel = kernel
    }

    public func apply(to frame: GPUFrame, context: GPUContext) async throws -> GPUFrame {
        guard width > 0, height > 0 else { throw GPUError.invalidArgument("scale size must be positive") }
        let format = frame.pixelFormat
        return try await context.render(
            frame, label: "scale", width: width, height: height, format: format, color: frame.color, pools: pools
        ) { pass, render in
            for plane in 0..<format.planeTextureFormats.count {
                let source = render.inputTextures[plane]
                let destination = render.outputTextures[plane]
                let horizontalPhase: Float = plane > 0 && format.chromaSubsampling.horizontal == 2 ? 0.25 : 0.5
                let intermediate = try pass.scratchTexture(
                    width: destination.width, height: source.height,
                    format: destination.pixelFormat == .rg16Unorm || destination.pixelFormat == .rg8Unorm
                        ? .rg32Float : (format.isYCbCr ? .r32Float : .rgba32Float))
                try pass.dispatch(
                    "resample_pass", textures: [source, intermediate],
                    parameters: ResampleParams(
                        scale: Float(source.width) / Float(destination.width), phase: horizontalPhase, axis: 0,
                        sourceLength: UInt32(source.width), kernelKind: kernel.kind,
                        kernelParameter: kernel.parameter),
                    grid: (intermediate.width, intermediate.height))
                try pass.dispatch(
                    "resample_pass", textures: [intermediate, destination],
                    parameters: ResampleParams(
                        scale: Float(source.height) / Float(destination.height), phase: 0.5, axis: 1,
                        sourceLength: UInt32(source.height), kernelKind: kernel.kind,
                        kernelParameter: kernel.parameter),
                    grid: (destination.width, destination.height))
            }
        }
    }
}

public struct ConvertPixelFormat: GPUFilter {
    public let target: GPUPixelFormat
    private let pools = OutputPools()

    public init(to target: GPUPixelFormat) {
        self.target = target
    }

    public func apply(to frame: GPUFrame, context: GPUContext) async throws -> GPUFrame {
        if frame.pixelFormat == target { return frame }
        switch (frame.pixelFormat.isYCbCr, target.isYCbCr) {
        case (true, false):
            guard target == .rgba16f else { throw GPUError.invalidArgument("RGB output must be rgba16f") }
            let parameters = YCbCrParams(color: frame.color, format: frame.pixelFormat)
            var color = frame.color
            color.range = .full
            return try await context.render(
                frame, label: "ycbcr_to_rgba", width: frame.width, height: frame.height, format: target,
                color: color, pools: pools
            ) { pass, render in
                try pass.dispatch(
                    "ycbcr_to_rgba",
                    textures: [render.inputTextures[0], render.inputTextures[1], render.outputTextures[0]],
                    parameters: parameters, grid: (frame.width, frame.height))
            }
        case (false, true):
            guard frame.pixelFormat == .rgba16f else {
                throw GPUError.invalidArgument("YCbCr conversion expects rgba16f input")
            }
            var color = frame.color
            color.range = .video
            let parameters = YCbCrParams(color: color, format: target)
            return try await context.render(
                frame, label: "rgba_to_ycbcr", width: frame.width, height: frame.height, format: target,
                color: color, pools: pools
            ) { pass, render in
                let luma = render.outputTextures[0]
                let chroma = render.outputTextures[1]
                try pass.dispatch(
                    "rgba_to_luma", textures: [render.inputTextures[0], luma], parameters: parameters,
                    grid: (luma.width, luma.height))
                try pass.dispatch(
                    "rgba_to_chroma", textures: [render.inputTextures[0], chroma], parameters: parameters,
                    grid: (chroma.width, chroma.height))
            }
        default:
            throw GPUError.invalidArgument("conversion \(frame.pixelFormat) -> \(target) is not supported")
        }
    }
}
