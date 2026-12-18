import CoreVideo
import Metal

public enum GPUPixelFormat: Sendable, Hashable, CaseIterable, CustomStringConvertible {
    case yuv420p10
    case yuv422p10
    case nv12
    case rgba16f
    case bgra8

    public var osType: OSType {
        switch self {
        case .yuv420p10: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case .yuv422p10: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        case .nv12: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case .rgba16f: kCVPixelFormatType_64RGBAHalf
        case .bgra8: kCVPixelFormatType_32BGRA
        }
    }

    public init?(osType: OSType) {
        guard let match = Self.allCases.first(where: { $0.osType == osType }) else { return nil }
        self = match
    }

    public var description: String {
        switch self {
        case .yuv420p10: "p010"
        case .yuv422p10: "p210"
        case .nv12: "nv12"
        case .rgba16f: "rgba64le-half"
        case .bgra8: "bgra"
        }
    }

    public var isYCbCr: Bool {
        switch self {
        case .yuv420p10, .yuv422p10, .nv12: true
        case .rgba16f, .bgra8: false
        }
    }

    public var bitDepth: Int {
        switch self {
        case .yuv420p10, .yuv422p10: 10
        case .nv12, .bgra8: 8
        case .rgba16f: 16
        }
    }

    public var chromaSubsampling: (horizontal: Int, vertical: Int) {
        switch self {
        case .yuv420p10, .nv12: (2, 2)
        case .yuv422p10: (2, 1)
        case .rgba16f, .bgra8: (1, 1)
        }
    }

    var planeTextureFormats: [MTLPixelFormat] {
        switch self {
        case .yuv420p10, .yuv422p10: [.r16Unorm, .rg16Unorm]
        case .nv12: [.r8Unorm, .rg8Unorm]
        case .rgba16f: [.rgba16Float]
        case .bgra8: [.bgra8Unorm]
        }
    }

    func planeSize(_ plane: Int, width: Int, height: Int) -> (width: Int, height: Int) {
        guard plane > 0 else { return (width, height) }
        let (sx, sy) = chromaSubsampling
        return ((width + sx - 1) / sx, (height + sy - 1) / sy)
    }
}
