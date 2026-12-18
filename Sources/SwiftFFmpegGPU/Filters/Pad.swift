import Metal

public enum PadColor: Sendable, Hashable {
    case rgb(red: Float, green: Float, blue: Float)
    case ycbcr(y: Float, cb: Float, cr: Float)
    case codes(y: Int, cb: Int, cr: Int)

    public static let black = PadColor.rgb(red: 0, green: 0, blue: 0)

    func planeValues(for format: FrameFormat) -> [SIMD4<Float>] {
        let (kr, kb) = format.color.lumaCoefficients
        let kg = 1 - kr - kb
        if format.pixelFormat.isYCbCr {
            let parameters = YCbCrParameters(color: format.color, format: format.pixelFormat)
            let maxCode = Float((1 << format.pixelFormat.bitDepth) - 1)
            let codes: SIMD3<Float>
            switch self {
            case .codes(let y, let cb, let cr):
                codes = SIMD3(Float(y), Float(cb), Float(cr))
            case .ycbcr(let y, let cb, let cr):
                codes = Self.encode(y: y, cb: cb, cr: cr, parameters)
            case .rgb(let r, let g, let b):
                let y = kr * r + kg * g + kb * b
                codes = Self.encode(y: y, cb: (b - y) / (2 * (1 - kb)), cr: (r - y) / (2 * (1 - kr)), parameters)
            }
            let clamped = codes.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: maxCode))
            let values = clamped / parameters.codeScale
            return [SIMD4(values.x, 0, 0, 0), SIMD4(values.y, values.z, 0, 0)]
        }
        let rgb: SIMD3<Float>
        switch self {
        case .rgb(let r, let g, let b):
            rgb = SIMD3(r, g, b)
        case .ycbcr(let y, let cb, let cr):
            rgb = Self.decode(y: y, cb: cb, cr: cr, kr: kr, kb: kb)
        case .codes(let y, let cb, let cr):
            let reference = YCbCrParameters(color: format.color, format: .yuv420p10)
            rgb = Self.decode(
                y: (Float(y) - reference.lumaOffset) / reference.lumaRange,
                cb: (Float(cb) - reference.chromaOffset) / reference.chromaRange,
                cr: (Float(cr) - reference.chromaOffset) / reference.chromaRange, kr: kr, kb: kb)
        }
        return [SIMD4(rgb, 1)]
    }

    private static func encode(y: Float, cb: Float, cr: Float, _ parameters: YCbCrParameters) -> SIMD3<Float> {
        SIMD3(
            (y * parameters.lumaRange + parameters.lumaOffset).rounded(),
            (cb * parameters.chromaRange + parameters.chromaOffset).rounded(),
            (cr * parameters.chromaRange + parameters.chromaOffset).rounded())
    }

    private static func decode(y: Float, cb: Float, cr: Float, kr: Float, kb: Float) -> SIMD3<Float> {
        let r = y + 2 * (1 - kr) * cr
        let b = y + 2 * (1 - kb) * cb
        let g = (y - kr * r - kb * b) / (1 - kr - kb)
        return SIMD3(r, g, b)
    }
}

public struct Pad: GPUFilter {
    public let width: Int
    public let height: Int
    public let x: Int
    public let y: Int
    public let color: PadColor

    public init(width: Int, height: Int, x: Int = 0, y: Int = 0, color: PadColor = .black) {
        self.width = width
        self.height = height
        self.x = x
        self.y = y
        self.color = color
    }

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        guard x >= 0, y >= 0, x + input.width <= width, y + input.height <= height else {
            throw GPUError.invalidArgument(
                "pad \(width)x\(height) at (\(x), \(y)) cannot hold \(input.width)x\(input.height)")
        }
        try input.pixelFormat.requireChromaAligned(
            filter: "pad", horizontal: [("x", x), ("width", width), ("input width", input.width)],
            vertical: [("y", y), ("height", height), ("input height", input.height)])
        var output = input
        output.width = width
        output.height = height
        return output
    }

    public func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws {
        let (sx, sy) = input.format.pixelFormat.chromaSubsampling
        let fills = color.planeValues(for: output.format)
        for plane in input.planes.indices {
            let divisor = plane == 0 ? (1, 1) : (sx, sy)
            try pass.dispatch(
                Self.kernel,
                textures: [input.planes[plane], output.planes[plane]],
                parameters: Parameters(x: Int32(x / divisor.0), y: Int32(y / divisor.1), fill: fills[plane]),
                grid: (output.planes[plane].width, output.planes[plane].height))
        }
    }

    struct Parameters: BitwiseCopyable {
        var x: Int32
        var y: Int32
        var fill: SIMD4<Float>
    }

    static let kernel = GPUKernel(
        name: "pad_plane",
        source: """
            #include <metal_stdlib>
            using namespace metal;

            struct PadParams {
                int x;
                int y;
                float4 fill;
            };

            kernel void pad_plane(texture2d<float, access::read> src [[texture(0)]],
                                  texture2d<float, access::write> dst [[texture(1)]],
                                  constant PadParams& p [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
                if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
                int2 from = int2(gid) - int2(p.x, p.y);
                bool inside = from.x >= 0 && from.y >= 0 && from.x < int(src.get_width()) && from.y < int(src.get_height());
                dst.write(inside ? src.read(uint2(from)) : p.fill, gid);
            }
            """)
}
