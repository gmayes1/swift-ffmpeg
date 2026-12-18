import CoreVideo
import Foundation
import Metal
import os

public final class GPUContext: Sendable {
    public static let shared: GPUContext? = try? GPUContext()

    let device: any MTLDevice
    let queue: any MTL4CommandQueue
    let pipelines: [String: any MTLComputePipelineState]
    let event: any MTLSharedEvent
    let listener: MTLSharedEventListener
    let submissionCounter = OSAllocatedUnfairLock(initialState: UInt64(0))
    let telemetry = GPUTelemetry()

    public var deviceName: String { device.name }

    public init(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) throws {
        guard let device else { throw GPUError.noMetalDevice }
        guard let queue = device.makeMTL4CommandQueue() else {
            throw GPUError.metalSetupFailed("makeMTL4CommandQueue")
        }
        let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
        let libraryDescriptor = MTL4LibraryDescriptor()
        libraryDescriptor.source = Shaders.source
        libraryDescriptor.name = "SwiftFFmpegGPU"
        let library = try compiler.makeLibrary(descriptor: libraryDescriptor)
        var pipelines: [String: any MTLComputePipelineState] = [:]
        for name in ["resample_pass", "ycbcr_to_rgba", "rgba_to_luma", "rgba_to_chroma"] {
            let function = MTL4LibraryFunctionDescriptor()
            function.name = name
            function.library = library
            let descriptor = MTL4ComputePipelineDescriptor()
            descriptor.computeFunctionDescriptor = function
            pipelines[name] = try compiler.makeComputePipelineState(descriptor: descriptor)
        }
        guard let event = device.makeSharedEvent() else {
            throw GPUError.metalSetupFailed("makeSharedEvent")
        }
        self.device = device
        self.queue = queue
        self.pipelines = pipelines
        self.event = event
        self.listener = MTLSharedEventListener(dispatchQueue: DispatchQueue(label: "SwiftFFmpegGPU.completion"))
    }

    func pipeline(_ name: String) -> any MTLComputePipelineState {
        guard let pipeline = pipelines[name] else { preconditionFailure("missing pipeline \(name)") }
        return pipeline
    }

    func makePool(width: Int, height: Int, format: GPUPixelFormat) throws -> CVMutablePixelBuffer.Pool {
        let attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: format.osType),
            size: CVImageSize(width: width, height: height),
            compatibility: [.metalTexture])
        do {
            return try CVMutablePixelBuffer.Pool(
                pixelBufferAttributes: attributes, configuration: .init(minimumBufferCount: 4))
        } catch {
            throw GPUError.poolAllocationFailed("\(width)x\(height) \(format): \(error)")
        }
    }

    func planeTextures(of pixelBuffer: CVPixelBuffer, format: GPUPixelFormat, writable: Bool) throws
        -> PlaneTextures
    {
        guard let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            throw GPUError.textureMappingFailed(kCVReturnPixelBufferNotMetalCompatible)
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let textures = try format.planeTextureFormats.enumerated().map { plane, metalFormat in
            let size = format.planeSize(plane, width: width, height: height)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: metalFormat, width: size.width, height: size.height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = writable ? [.shaderRead, .shaderWrite] : [.shaderRead]
            guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: plane) else {
                throw GPUError.textureMappingFailed(kCVReturnPixelBufferNotMetalCompatible)
            }
            return texture
        }
        return PlaneTextures(textures: textures)
    }

    func makeScratchTexture(width: Int, height: Int, format: MTLPixelFormat) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GPUError.metalSetupFailed("scratch texture \(width)x\(height)")
        }
        return texture
    }

    func submit(
        label: String, resources: [any MTLAllocation], keepAlive: [AnyObject] = [],
        encode: (inout ComputePass) throws -> Void
    ) async throws {
        let start = ContinuousClock.now
        let signposter = GPUTelemetry.signposter
        let interval = signposter.beginInterval("GPU submission", id: signposter.makeSignpostID(), "\(label, privacy: .public)")
        defer { signposter.endInterval("GPU submission", interval) }
        guard let allocator = device.makeCommandAllocator(), let commandBuffer = device.makeCommandBuffer() else {
            throw GPUError.metalSetupFailed("command allocator or buffer")
        }
        let residencyDescriptor = MTLResidencySetDescriptor()
        residencyDescriptor.initialCapacity = resources.count + 2
        let residency = try device.makeResidencySet(descriptor: residencyDescriptor)
        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.maxTextureBindCount = 4
        tableDescriptor.maxBufferBindCount = 2
        let parameterBuffer = device.makeBuffer(length: 4096, options: .storageModeShared)
        guard let parameterBuffer else { throw GPUError.metalSetupFailed("parameter buffer") }
        commandBuffer.beginCommandBuffer(allocator: allocator)
        commandBuffer.label = label
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw GPUError.metalSetupFailed("compute encoder")
        }
        var pass = ComputePass(
            context: self, encoder: encoder, parameterBuffer: parameterBuffer, tableDescriptor: tableDescriptor)
        try encode(&pass)
        encoder.endEncoding()
        for resource in resources { residency.addAllocation(resource) }
        for texture in pass.scratch { residency.addAllocation(texture) }
        residency.addAllocation(parameterBuffer)
        residency.commit()
        commandBuffer.useResidencySet(residency)
        commandBuffer.endCommandBuffer()
        let value = submissionCounter.withLock { counter in
            counter += 1
            return counter
        }
        let retained = RetainedObjects(
            objects: keepAlive + [allocator, residency, parameterBuffer] + pass.tables + pass.scratch)
        queue.commit([commandBuffer])
        queue.signalEvent(event, value: value)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            event.notify(listener, atValue: value) { _, _ in
                _ = retained
                continuation.resume()
            }
        }
        telemetry.recordGPUSubmission(label: label, duration: ContinuousClock.now - start)
    }
}

struct PlaneTextures: @unchecked Sendable {
    let textures: [any MTLTexture]
}

final class RetainedObjects: @unchecked Sendable {
    let objects: [AnyObject]
    init(objects: [AnyObject]) { self.objects = objects }
}

struct ComputePass {
    let context: GPUContext
    let encoder: any MTL4ComputeCommandEncoder
    let parameterBuffer: any MTLBuffer
    let tableDescriptor: MTL4ArgumentTableDescriptor
    var parameterOffset = 0
    var tables: [any MTL4ArgumentTable] = []
    var scratch: [any MTLTexture] = []
    var dispatchCount = 0

    init(
        context: GPUContext, encoder: any MTL4ComputeCommandEncoder, parameterBuffer: any MTLBuffer,
        tableDescriptor: MTL4ArgumentTableDescriptor
    ) {
        self.context = context
        self.encoder = encoder
        self.parameterBuffer = parameterBuffer
        self.tableDescriptor = tableDescriptor
    }

    mutating func scratchTexture(width: Int, height: Int, format: MTLPixelFormat) throws -> any MTLTexture {
        let texture = try context.makeScratchTexture(width: width, height: height, format: format)
        scratch.append(texture)
        return texture
    }

    mutating func dispatch<Parameters: BitwiseCopyable>(
        _ pipelineName: String, textures: [any MTLTexture], parameters: Parameters, grid: (Int, Int)
    ) throws {
        if dispatchCount > 0 {
            encoder.barrier(
                afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch, visibilityOptions: .device)
        }
        let size = MemoryLayout<Parameters>.stride
        let aligned = (parameterOffset + 255) & ~255
        precondition(aligned + size <= parameterBuffer.length, "parameter buffer overflow")
        withUnsafeBytes(of: parameters) { bytes in
            parameterBuffer.contents().advanced(by: aligned).copyMemory(
                from: bytes.baseAddress!, byteCount: bytes.count)
        }
        parameterOffset = aligned + size
        let table = try context.device.makeArgumentTable(descriptor: tableDescriptor)
        for (index, texture) in textures.enumerated() {
            table.setTexture(texture.gpuResourceID, index: index)
        }
        table.setAddress(parameterBuffer.gpuAddress + UInt64(aligned), index: 0)
        tables.append(table)
        let pipeline = context.pipeline(pipelineName)
        encoder.setComputePipelineState(pipeline)
        encoder.setArgumentTable(table)
        let width = pipeline.threadExecutionWidth
        let height = max(1, pipeline.maxTotalThreadsPerThreadgroup / width)
        encoder.dispatchThreads(
            threadsPerGrid: MTLSize(width: grid.0, height: grid.1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        dispatchCount += 1
    }
}
