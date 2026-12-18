import CoreMedia
import CoreVideo

public struct PlaneBytes {
    public let plane: Int
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let bytes: UnsafeMutableRawBufferPointer

    public func row<T>(_ y: Int, as type: T.Type) -> UnsafeMutableBufferPointer<T> {
        let start = bytes.baseAddress!.advanced(by: y * bytesPerRow)
        let count = bytesPerRow / MemoryLayout<T>.stride
        return UnsafeMutableBufferPointer(start: start.assumingMemoryBound(to: T.self), count: count)
    }
}

extension GPUFrame {
    public init(
        width: Int, height: Int, format: GPUPixelFormat, color: ColorDescription,
        presentationTime: CMTime = .zero, duration: CMTime = .invalid,
        fill: (PlaneBytes) throws -> Void
    ) throws {
        let attributes: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        var created: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil, width, height, format.osType, attributes as CFDictionary, &created)
        guard status == kCVReturnSuccess, let created else {
            throw GPUError.poolAllocationFailed("CVPixelBufferCreate \(status)")
        }
        color.apply(to: created)
        GPUTelemetry.recordCPUPixelAccess()
        CVPixelBufferLockBaseAddress(created, [])
        do {
            defer { CVPixelBufferUnlockBaseAddress(created, []) }
            try Self.forEachPlane(of: created, format: format, body: fill)
        }
        nonisolated(unsafe) let owned = created
        try self.init(
            buffer: CVReadOnlyPixelBuffer(unsafeBuffer: owned), presentationTime: presentationTime,
            duration: duration)
    }

    public func planeData() -> [PlaneData] {
        GPUTelemetry.recordCPUPixelAccess()
        let format = pixelFormat
        return buffer.withUnsafeBuffer { pixelBuffer -> [PlaneData] in
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
            var planes: [PlaneData] = []
            try? Self.forEachPlane(of: pixelBuffer, format: format) { plane in
                planes.append(
                    PlaneData(
                        width: plane.width, height: plane.height, bytesPerRow: plane.bytesPerRow,
                        bytes: Array(UnsafeRawBufferPointer(plane.bytes))))
            }
            return planes
        }
    }

    private static func forEachPlane(
        of pixelBuffer: CVPixelBuffer, format: GPUPixelFormat, body: (PlaneBytes) throws -> Void
    ) throws {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        if CVPixelBufferIsPlanar(pixelBuffer) {
            for plane in 0..<CVPixelBufferGetPlaneCount(pixelBuffer) {
                let size = format.planeSize(plane, width: width, height: height)
                let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane)
                guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane) else { continue }
                try body(
                    PlaneBytes(
                        plane: plane, width: size.width, height: size.height, bytesPerRow: bytesPerRow,
                        bytes: UnsafeMutableRawBufferPointer(start: base, count: bytesPerRow * size.height)))
            }
        } else if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            try body(
                PlaneBytes(
                    plane: 0, width: width, height: height, bytesPerRow: bytesPerRow,
                    bytes: UnsafeMutableRawBufferPointer(start: base, count: bytesPerRow * height)))
        }
    }
}

public struct PlaneData: Sendable, Hashable {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let bytes: [UInt8]

    public func row<T: BitwiseCopyable>(_ y: Int, as type: T.Type) -> [T] {
        bytes.withUnsafeBytes { raw in
            let start = raw.baseAddress!.advanced(by: y * bytesPerRow)
            return Array(
                UnsafeBufferPointer(
                    start: start.assumingMemoryBound(to: T.self), count: bytesPerRow / MemoryLayout<T>.stride))
        }
    }
}
