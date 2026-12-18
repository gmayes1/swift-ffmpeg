import CoreVideo
import Foundation
import Metal
import Synchronization
import os

public struct GPUKernel: Sendable, Hashable {
    public let name: String
    public let source: String

    public init(name: String, source: String) {
        self.name = name
        self.source = source
    }
}

public final class GPUContext: Sendable {
    public static let shared: GPUContext? = try? GPUContext()

    let device: any MTLDevice
    let queue: any MTL4CommandQueue
    let event: any MTLSharedEvent
    let listener: MTLSharedEventListener
    let submissionCounter = OSAllocatedUnfairLock(initialState: UInt64(0))
    let telemetry = GPUTelemetry()
    private let compiler: Mutex<KernelCompiler>
    private let slots = Mutex<[SubmissionSlot]>([])

    public var deviceName: String { device.name }

    public init(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) throws {
        guard let device else { throw GPUError.noMetalDevice }
        guard let queue = device.makeMTL4CommandQueue() else {
            throw GPUError.metalSetupFailed("makeMTL4CommandQueue")
        }
        guard let event = device.makeSharedEvent() else {
            throw GPUError.metalSetupFailed("makeSharedEvent")
        }
        self.device = device
        self.queue = queue
        self.event = event
        self.listener = MTLSharedEventListener(dispatchQueue: DispatchQueue(label: "SwiftFFmpegGPU.completion"))
        self.compiler = Mutex(try KernelCompiler(device: device))
    }

    func pipeline(for kernel: GPUKernel) throws -> PipelineHandle {
        try compiler.withLock { compiler in try compiler.pipeline(for: kernel) }
    }

    public func prepare(_ kernels: [GPUKernel]) throws {
        for kernel in kernels { _ = try pipeline(for: kernel) }
    }

    var compiledKernelNames: Set<String> {
        compiler.withLock { compiler in Set(compiler.pipelines.keys.map(\.name)) }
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

    private func takeSlot() throws -> SubmissionSlot {
        if let slot = slots.withLock({ $0.popLast() }) { return slot }
        return try SubmissionSlot(device: device)
    }

    private func returnSlot(_ slot: SubmissionSlot) {
        slot.reset()
        slots.withLock { $0.append(slot) }
    }

    func submit(
        label: String, resources: [any MTLAllocation], keepAlive: [AnyObject] = [],
        encode: (inout ComputePass) throws -> Void
    ) async throws {
        let start = ContinuousClock.now
        let signposter = GPUTelemetry.signposter
        let interval = signposter.beginInterval(
            "GPU submission", id: signposter.makeSignpostID(), "\(label, privacy: .public)")
        defer { signposter.endInterval("GPU submission", interval) }
        guard let commandBuffer = device.makeCommandBuffer() else {
            throw GPUError.metalSetupFailed("command buffer")
        }
        let slot = try takeSlot()
        commandBuffer.beginCommandBuffer(allocator: slot.allocator)
        commandBuffer.label = label
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            returnSlot(slot)
            throw GPUError.metalSetupFailed("compute encoder")
        }
        var pass = ComputePass(context: self, slot: slot, encoder: encoder)
        do {
            try encode(&pass)
        } catch {
            encoder.endEncoding()
            commandBuffer.endCommandBuffer()
            returnSlot(slot)
            throw error
        }
        encoder.endEncoding()
        slot.makeResident(resources)
        commandBuffer.useResidencySet(slot.residency)
        commandBuffer.endCommandBuffer()
        let value = submissionCounter.withLock { counter in
            counter += 1
            return counter
        }
        let retained = RetainedObjects(objects: keepAlive)
        queue.commit([commandBuffer])
        queue.signalEvent(event, value: value)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            event.notify(listener, atValue: value) { _, _ in
                _ = retained
                continuation.resume()
            }
        }
        returnSlot(slot)
        telemetry.recordGPUSubmission(label: label, duration: ContinuousClock.now - start)
    }
}

struct PipelineHandle: @unchecked Sendable {
    let state: any MTLComputePipelineState
}

struct KernelCompiler {
    let compiler: any MTL4Compiler
    var libraries: [String: any MTLLibrary] = [:]
    var pipelines: [GPUKernel: any MTLComputePipelineState] = [:]

    init(device: any MTLDevice) throws {
        compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    }

    mutating func pipeline(for kernel: GPUKernel) throws -> PipelineHandle {
        if let existing = pipelines[kernel] { return PipelineHandle(state: existing) }
        let library: any MTLLibrary
        if let cached = libraries[kernel.source] {
            library = cached
        } else {
            let descriptor = MTL4LibraryDescriptor()
            descriptor.source = kernel.source
            descriptor.name = "SwiftFFmpegGPU.\(kernel.name)"
            do {
                library = try compiler.makeLibrary(descriptor: descriptor)
            } catch {
                throw GPUError.metalSetupFailed("compiling kernel \(kernel.name): \(error)")
            }
            libraries[kernel.source] = library
        }
        let function = MTL4LibraryFunctionDescriptor()
        function.name = kernel.name
        function.library = library
        let descriptor = MTL4ComputePipelineDescriptor()
        descriptor.computeFunctionDescriptor = function
        let state: any MTLComputePipelineState
        do {
            state = try compiler.makeComputePipelineState(descriptor: descriptor)
        } catch {
            throw GPUError.metalSetupFailed("pipeline for kernel \(kernel.name): \(error)")
        }
        pipelines[kernel] = state
        return PipelineHandle(state: state)
    }
}

struct PlaneTextures: @unchecked Sendable {
    let textures: [any MTLTexture]
}

final class RetainedObjects: @unchecked Sendable {
    let objects: [AnyObject]
    init(objects: [AnyObject]) { self.objects = objects }
}

final class SubmissionSlot: @unchecked Sendable {
    struct ScratchKey: Hashable {
        let width: Int
        let height: Int
        let format: MTLPixelFormat
    }

    let device: any MTLDevice
    let allocator: any MTL4CommandAllocator
    let residency: any MTLResidencySet
    let parameterBuffer: any MTLBuffer
    let tableDescriptor: MTL4ArgumentTableDescriptor
    var tables: [any MTL4ArgumentTable] = []
    var scratch: [ScratchKey: [any MTLTexture]] = [:]
    var scratchInUse: [ScratchKey: Int] = [:]
    var tablesInUse = 0

    init(device: any MTLDevice) throws {
        guard let allocator = device.makeCommandAllocator() else {
            throw GPUError.metalSetupFailed("command allocator")
        }
        guard let parameterBuffer = device.makeBuffer(length: 64 * 1024, options: .storageModeShared) else {
            throw GPUError.metalSetupFailed("parameter buffer")
        }
        let residencyDescriptor = MTLResidencySetDescriptor()
        residencyDescriptor.initialCapacity = 32
        self.device = device
        self.allocator = allocator
        self.residency = try device.makeResidencySet(descriptor: residencyDescriptor)
        self.parameterBuffer = parameterBuffer
        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.maxTextureBindCount = 8
        tableDescriptor.maxBufferBindCount = 2
        self.tableDescriptor = tableDescriptor
    }

    func argumentTable() throws -> any MTL4ArgumentTable {
        if tablesInUse == tables.count {
            tables.append(try device.makeArgumentTable(descriptor: tableDescriptor))
        }
        defer { tablesInUse += 1 }
        return tables[tablesInUse]
    }

    func scratchTexture(width: Int, height: Int, format: MTLPixelFormat) throws -> any MTLTexture {
        let key = ScratchKey(width: width, height: height, format: format)
        let index = scratchInUse[key, default: 0]
        scratchInUse[key] = index + 1
        if let existing = scratch[key], index < existing.count { return existing[index] }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GPUError.metalSetupFailed("scratch texture \(width)x\(height)")
        }
        scratch[key, default: []].append(texture)
        return texture
    }

    func makeResident(_ resources: [any MTLAllocation]) {
        residency.removeAllAllocations()
        for resource in resources { residency.addAllocation(resource) }
        for textures in scratch.values {
            for texture in textures { residency.addAllocation(texture) }
        }
        residency.addAllocation(parameterBuffer)
        residency.commit()
    }

    func reset() {
        allocator.reset()
        tablesInUse = 0
        scratchInUse = [:]
    }
}

public struct ComputePass: ~Copyable {
    let context: GPUContext
    let slot: SubmissionSlot
    let encoder: any MTL4ComputeCommandEncoder
    var parameterOffset = 0
    var dispatchCount = 0

    init(context: GPUContext, slot: SubmissionSlot, encoder: any MTL4ComputeCommandEncoder) {
        self.context = context
        self.slot = slot
        self.encoder = encoder
    }

    public mutating func scratchTexture(width: Int, height: Int, format: MTLPixelFormat) throws -> any MTLTexture {
        try slot.scratchTexture(width: width, height: height, format: format)
    }

    public mutating func dispatch<Parameters: BitwiseCopyable>(
        _ kernel: GPUKernel, textures: [any MTLTexture], parameters: Parameters, grid: (width: Int, height: Int)
    ) throws {
        let pipeline = try context.pipeline(for: kernel).state
        if dispatchCount > 0 {
            encoder.barrier(
                afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch, visibilityOptions: .device)
        }
        let size = MemoryLayout<Parameters>.stride
        let aligned = (parameterOffset + 255) & ~255
        guard aligned + size <= slot.parameterBuffer.length else {
            throw GPUError.invalidArgument("too many dispatches in one pass for the parameter buffer")
        }
        withUnsafeBytes(of: parameters) { bytes in
            slot.parameterBuffer.contents().advanced(by: aligned).copyMemory(
                from: bytes.baseAddress!, byteCount: bytes.count)
        }
        parameterOffset = aligned + size
        let table = try slot.argumentTable()
        for (index, texture) in textures.enumerated() {
            table.setTexture(texture.gpuResourceID, index: index)
        }
        table.setAddress(slot.parameterBuffer.gpuAddress + UInt64(aligned), index: 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setArgumentTable(table)
        let width = pipeline.threadExecutionWidth
        let height = max(1, pipeline.maxTotalThreadsPerThreadgroup / width)
        encoder.dispatchThreads(
            threadsPerGrid: MTLSize(width: grid.width, height: grid.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        dispatchCount += 1
    }
}
