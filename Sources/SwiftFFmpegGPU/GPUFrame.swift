import CoreMedia
import CoreVideo

public struct GPUFrame: Sendable {
    public let buffer: CVReadOnlyPixelBuffer
    public let presentationTime: CMTime
    public let duration: CMTime
    public let width: Int
    public let height: Int
    public let pixelFormat: GPUPixelFormat
    public let color: ColorDescription

    public init(buffer: CVReadOnlyPixelBuffer, presentationTime: CMTime, duration: CMTime) throws {
        try self.init(buffer: buffer, presentationTime: presentationTime, duration: duration, color: nil)
    }

    init(buffer: CVReadOnlyPixelBuffer, presentationTime: CMTime, duration: CMTime, color override: ColorDescription?)
        throws
    {
        let info = buffer.withUnsafeBuffer { pixelBuffer in
            (
                CVPixelBufferGetWidth(pixelBuffer),
                CVPixelBufferGetHeight(pixelBuffer),
                CVPixelBufferGetPixelFormatType(pixelBuffer)
            )
        }
        guard let format = GPUPixelFormat(osType: info.2) else {
            throw GPUError.unsupportedPixelFormat(info.2)
        }
        let color = override ?? buffer.withUnsafeBuffer { ColorDescription(reading: $0, pixelFormat: format) }
        self.buffer = buffer
        self.presentationTime = presentationTime
        self.duration = duration
        self.width = info.0
        self.height = info.1
        self.pixelFormat = format
        self.color = color
    }
}

public enum GPUError: Error, Sendable, CustomStringConvertible {
    case noMetalDevice
    case metalSetupFailed(String)
    case unsupportedPixelFormat(OSType)
    case textureMappingFailed(CVReturn)
    case poolAllocationFailed(String)
    case decoderFailed(String, OSStatus)
    case encoderFailed(String, OSStatus)
    case readerFailed(String)
    case writerFailed(String)
    case invalidArgument(String)

    public var description: String {
        switch self {
        case .noMetalDevice: "no Metal device"
        case .metalSetupFailed(let detail): "Metal setup failed: \(detail)"
        case .unsupportedPixelFormat(let type): "unsupported pixel format \(fourCC(type))"
        case .textureMappingFailed(let code): "CVMetalTextureCache mapping failed (\(code))"
        case .poolAllocationFailed(let detail): "pixel buffer pool allocation failed: \(detail)"
        case .decoderFailed(let detail, let status): "VideoToolbox decode failed: \(detail) (\(status))"
        case .encoderFailed(let detail, let status): "VideoToolbox encode failed: \(detail) (\(status))"
        case .readerFailed(let detail): "asset reader failed: \(detail)"
        case .writerFailed(let detail): "asset writer failed: \(detail)"
        case .invalidArgument(let detail): detail
        }
    }
}

func fourCC(_ type: OSType) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((type >> $0) & 0xFF) }
    return String(decoding: bytes, as: UTF8.self)
}
