import Metal

public struct Flip: GPUFilter {
    public let horizontal: Bool
    public let vertical: Bool

    public init(horizontal: Bool, vertical: Bool) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    public static let horizontal = Flip(horizontal: true, vertical: false)
    public static let vertical = Flip(horizontal: false, vertical: true)

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        input
    }

    public func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws {
        for plane in input.planes.indices {
            try pass.dispatch(
                Self.kernel,
                textures: [input.planes[plane], output.planes[plane]],
                parameters: Parameters(horizontal: horizontal ? 1 : 0, vertical: vertical ? 1 : 0),
                grid: (output.planes[plane].width, output.planes[plane].height))
        }
    }

    struct Parameters: BitwiseCopyable {
        var horizontal: UInt32
        var vertical: UInt32
    }

    static let kernel = GPUKernel(
        name: "flip_plane",
        source: """
            #include <metal_stdlib>
            using namespace metal;

            struct FlipParams {
                uint horizontal;
                uint vertical;
            };

            kernel void flip_plane(texture2d<float, access::read> src [[texture(0)]],
                                   texture2d<float, access::write> dst [[texture(1)]],
                                   constant FlipParams& p [[buffer(0)]],
                                   uint2 gid [[thread_position_in_grid]]) {
                uint w = dst.get_width();
                uint h = dst.get_height();
                if (gid.x >= w || gid.y >= h) { return; }
                uint2 from = uint2(p.horizontal ? w - 1 - gid.x : gid.x, p.vertical ? h - 1 - gid.y : gid.y);
                dst.write(src.read(from), gid);
            }
            """)
}
