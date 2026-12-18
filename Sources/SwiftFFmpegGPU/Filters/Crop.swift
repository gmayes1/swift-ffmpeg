import Metal

public struct Crop: GPUFilter {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int = 0, y: Int = 0, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        guard width > 0, height > 0, x >= 0, y >= 0, x + width <= input.width, y + height <= input.height else {
            throw GPUError.invalidArgument(
                "crop \(width)x\(height) at (\(x), \(y)) does not fit in \(input.width)x\(input.height)")
        }
        try input.pixelFormat.requireChromaAligned(
            filter: "crop", horizontal: [("x", x), ("width", width)], vertical: [("y", y), ("height", height)])
        var output = input
        output.width = width
        output.height = height
        return output
    }

    public func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws {
        let (sx, sy) = input.format.pixelFormat.chromaSubsampling
        for plane in input.planes.indices {
            let divisor = plane == 0 ? (1, 1) : (sx, sy)
            try pass.dispatch(
                Self.kernel,
                textures: [input.planes[plane], output.planes[plane]],
                parameters: Parameters(x: UInt32(x / divisor.0), y: UInt32(y / divisor.1)),
                grid: (output.planes[plane].width, output.planes[plane].height))
        }
    }

    struct Parameters: BitwiseCopyable {
        var x: UInt32
        var y: UInt32
    }

    static let kernel = GPUKernel(
        name: "crop_plane",
        source: """
            #include <metal_stdlib>
            using namespace metal;

            struct CropParams {
                uint x;
                uint y;
            };

            kernel void crop_plane(texture2d<float, access::read> src [[texture(0)]],
                                   texture2d<float, access::write> dst [[texture(1)]],
                                   constant CropParams& p [[buffer(0)]],
                                   uint2 gid [[thread_position_in_grid]]) {
                if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
                dst.write(src.read(gid + uint2(p.x, p.y)), gid);
            }
            """)
}

extension GPUPixelFormat {
    func requireChromaAligned(filter: String, horizontal: [(String, Int)], vertical: [(String, Int)]) throws {
        let (sx, sy) = chromaSubsampling
        let misaligned =
            horizontal.filter { $0.1 % sx != 0 }.map { ($0.0, sx) }
            + vertical.filter { $0.1 % sy != 0 }.map { ($0.0, sy) }
        guard let first = misaligned.first else { return }
        let names = misaligned.map(\.0).joined(separator: ", ")
        throw GPUError.invalidArgument(
            "\(filter) on \(self) needs \(names) to be multiples of \(first.1) to keep chroma aligned")
    }
}
