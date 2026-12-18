import Metal

public struct Transpose: GPUFilter {
    public enum Direction: UInt32, Sendable, Hashable, CaseIterable {
        case counterclockwiseFlip = 0
        case clockwise = 1
        case counterclockwise = 2
        case clockwiseFlip = 3
    }

    public let direction: Direction

    public init(_ direction: Direction) {
        self.direction = direction
    }

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        var output = input
        output.width = input.height
        output.height = input.width
        return output
    }

    public func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws {
        let format = input.format.pixelFormat
        let (sx, sy) = format.chromaSubsampling
        for plane in input.planes.indices {
            let destination = output.planes[plane]
            if plane > 0 && sx != sy {
                try pass.dispatch(
                    Self.chromaKernel,
                    textures: [input.planes[plane], destination],
                    parameters: ChromaParameters(
                        direction: direction.rawValue, lumaWidth: UInt32(input.format.width),
                        lumaHeight: UInt32(input.format.height),
                        codeScale: YCbCrParameters(color: input.format.color, format: format).codeScale),
                    grid: (destination.width, destination.height))
            } else {
                try pass.dispatch(
                    Self.kernel,
                    textures: [input.planes[plane], destination],
                    parameters: direction.rawValue,
                    grid: (destination.width, destination.height))
            }
        }
    }

    struct ChromaParameters: BitwiseCopyable {
        var direction: UInt32
        var lumaWidth: UInt32
        var lumaHeight: UInt32
        var codeScale: Float
    }

    static let kernel = GPUKernel(name: "transpose_plane", source: source)
    static let chromaKernel = GPUKernel(name: "transpose_chroma_422", source: source)

    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct TransposeChromaParams {
            uint direction;
            uint lumaWidth;
            uint lumaHeight;
            float codeScale;
        };

        inline int2 transposeSource(int2 out, uint direction, int sourceWidth, int sourceHeight) {
            int x = (direction == 2 || direction == 3) ? sourceWidth - 1 - out.y : out.y;
            int y = (direction == 1 || direction == 3) ? sourceHeight - 1 - out.x : out.x;
            return int2(x, y);
        }

        kernel void transpose_plane(texture2d<float, access::read> src [[texture(0)]],
                                    texture2d<float, access::write> dst [[texture(1)]],
                                    constant uint& direction [[buffer(0)]],
                                    uint2 gid [[thread_position_in_grid]]) {
            if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
            int2 from = transposeSource(int2(gid), direction, int(src.get_width()), int(src.get_height()));
            dst.write(src.read(uint2(from)), gid);
        }

        constant int halfPelTaps[3] = {157, -35, 6};
        constant int decimationTaps[6] = {128, 78, 0, -17, 0, 3};

        inline int2 chromaCode(texture2d<float, access::read> src, int k, int row, float codeScale) {
            int column = clamp(k, 0, int(src.get_width()) - 1);
            return int2(rint(src.read(uint2(uint(column), uint(row))).rg * codeScale));
        }

        inline int2 chromaColumn(texture2d<float, access::read> src, int u, int row, float codeScale) {
            if ((u & 1) == 0) { return chromaCode(src, u >> 1, row, codeScale) * 256; }
            int k = (u - 1) >> 1;
            int2 sum = 0;
            for (int j = 0; j < 3; ++j) {
                sum += halfPelTaps[j] * (chromaCode(src, k - j, row, codeScale) + chromaCode(src, k + 1 + j, row, codeScale));
            }
            return sum;
        }

        kernel void transpose_chroma_422(texture2d<float, access::read> src [[texture(0)]],
                                         texture2d<float, access::write> dst [[texture(1)]],
                                         constant TransposeChromaParams& p [[buffer(0)]],
                                         uint2 gid [[thread_position_in_grid]]) {
            if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
            int2 luma = transposeSource(int2(int(gid.x) * 2, int(gid.y)), p.direction, int(p.lumaWidth), int(p.lumaHeight));
            int lastRow = int(src.get_height()) - 1;
            int2 sum = decimationTaps[0] * chromaColumn(src, luma.x, luma.y, p.codeScale);
            for (int d = 1; d < 6; ++d) {
                if (decimationTaps[d] == 0) { continue; }
                int2 pair = chromaColumn(src, luma.x, clamp(luma.y - d, 0, lastRow), p.codeScale)
                    + chromaColumn(src, luma.x, clamp(luma.y + d, 0, lastRow), p.codeScale);
                sum += decimationTaps[d] * pair;
            }
            float maxCode = floor(p.codeScale);
            float2 code = clamp(float2((sum + 32768) >> 16), 0.0f, maxCode);
            dst.write(float4(code / p.codeScale, 0.0f, 0.0f), gid);
        }
        """
}
