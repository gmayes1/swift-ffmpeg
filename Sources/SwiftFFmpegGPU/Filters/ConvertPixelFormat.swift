import Metal

public struct ConvertPixelFormat: GPUFilter {
    public let target: GPUPixelFormat

    public init(to target: GPUPixelFormat) {
        self.target = target
    }

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        var output = input
        output.pixelFormat = target
        switch (input.pixelFormat.isYCbCr, target.isYCbCr) {
        case (true, false):
            guard target == .rgba16f else { throw GPUError.invalidArgument("RGB output must be rgba16f") }
            output.color.range = .full
        case (false, true):
            guard input.pixelFormat == .rgba16f else {
                throw GPUError.invalidArgument("YCbCr conversion expects rgba16f input")
            }
            output.color.range = .video
        default:
            guard input.pixelFormat == target else {
                throw GPUError.invalidArgument("conversion \(input.pixelFormat) -> \(target) is not supported")
            }
        }
        return output
    }

    public func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws {
        if input.format.pixelFormat.isYCbCr && !target.isYCbCr {
            try pass.dispatch(
                Self.ycbcrToRGBA,
                textures: [input.planes[0], input.planes[1], output.planes[0]],
                parameters: YCbCrParameters(color: input.format.color, format: input.format.pixelFormat),
                grid: (output.format.width, output.format.height))
        } else if !input.format.pixelFormat.isYCbCr && target.isYCbCr {
            let parameters = YCbCrParameters(color: output.format.color, format: target)
            try pass.dispatch(
                Self.rgbaToLuma, textures: [input.planes[0], output.planes[0]], parameters: parameters,
                grid: (output.planes[0].width, output.planes[0].height))
            try pass.dispatch(
                Self.rgbaToChroma, textures: [input.planes[0], output.planes[1]], parameters: parameters,
                grid: (output.planes[1].width, output.planes[1].height))
        } else {
            try pass.dispatch(
                Self.copyPlane, textures: [input.planes[0], output.planes[0]], parameters: UInt32(0),
                grid: (output.planes[0].width, output.planes[0].height))
            for plane in input.planes.indices.dropFirst() {
                try pass.dispatch(
                    Self.copyPlane, textures: [input.planes[plane], output.planes[plane]], parameters: UInt32(0),
                    grid: (output.planes[plane].width, output.planes[plane].height))
            }
        }
    }

    static let ycbcrToRGBA = GPUKernel(name: "ycbcr_to_rgba", source: source)
    static let rgbaToLuma = GPUKernel(name: "rgba_to_luma", source: source)
    static let rgbaToChroma = GPUKernel(name: "rgba_to_chroma", source: source)
    static let copyPlane = GPUKernel(name: "copy_plane", source: source)

    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct YCbCrParams {
            float kr;
            float kb;
            float codeScale;
            float lumaOffset;
            float lumaRange;
            float chromaOffset;
            float chromaRange;
            uint chromaShiftX;
            uint chromaShiftY;
        };

        constexpr sampler linearClamp(coord::pixel, filter::linear, address::clamp_to_edge);

        kernel void copy_plane(texture2d<float, access::read> src [[texture(0)]],
                               texture2d<float, access::write> dst [[texture(1)]],
                               uint2 gid [[thread_position_in_grid]]) {
            if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
            dst.write(src.read(gid), gid);
        }

        kernel void ycbcr_to_rgba(texture2d<float, access::read> luma [[texture(0)]],
                                  texture2d<float, access::sample> chroma [[texture(1)]],
                                  texture2d<float, access::write> dst [[texture(2)]],
                                  constant YCbCrParams& p [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
            if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
            float yCode = luma.read(gid).r * p.codeScale;
            float sx = p.chromaShiftX == 1 ? float(gid.x) * 0.5f + 0.5f : float(gid.x) + 0.5f;
            float sy = p.chromaShiftY == 1 ? (float(gid.y) + 0.5f) * 0.5f : float(gid.y) + 0.5f;
            float2 cCode = chroma.sample(linearClamp, float2(sx, sy)).rg * p.codeScale;
            float y = (yCode - p.lumaOffset) / p.lumaRange;
            float cb = (cCode.x - p.chromaOffset) / p.chromaRange;
            float cr = (cCode.y - p.chromaOffset) / p.chromaRange;
            float kg = 1.0f - p.kr - p.kb;
            float r = y + 2.0f * (1.0f - p.kr) * cr;
            float b = y + 2.0f * (1.0f - p.kb) * cb;
            float g = (y - p.kr * r - p.kb * b) / kg;
            dst.write(float4(r, g, b, 1.0f), gid);
        }

        inline float lumaOf(float3 rgb, constant YCbCrParams& p) {
            return p.kr * rgb.r + (1.0f - p.kr - p.kb) * rgb.g + p.kb * rgb.b;
        }

        kernel void rgba_to_luma(texture2d<float, access::read> src [[texture(0)]],
                                 texture2d<float, access::write> luma [[texture(1)]],
                                 constant YCbCrParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
            if (gid.x >= luma.get_width() || gid.y >= luma.get_height()) { return; }
            float y = lumaOf(clamp(src.read(gid).rgb, 0.0f, 1.0f), p);
            float code = rint(y * p.lumaRange + p.lumaOffset);
            luma.write(float4(code / p.codeScale), gid);
        }

        kernel void rgba_to_chroma(texture2d<float, access::read> src [[texture(0)]],
                                   texture2d<float, access::write> chroma [[texture(1)]],
                                   constant YCbCrParams& p [[buffer(0)]],
                                   uint2 gid [[thread_position_in_grid]]) {
            if (gid.x >= chroma.get_width() || gid.y >= chroma.get_height()) { return; }
            int w = int(src.get_width()) - 1;
            int h = int(src.get_height()) - 1;
            float3 acc = 0.0f;
            float total = 0.0f;
            int baseX = int(gid.x << p.chromaShiftX);
            int baseY = int(gid.y << p.chromaShiftY);
            int rows = p.chromaShiftY == 1 ? 2 : 1;
            for (int dy = 0; dy < rows; ++dy) {
                for (int dx = -1; dx <= 1; ++dx) {
                    if (p.chromaShiftX == 0 && dx != 0) { continue; }
                    float wx = p.chromaShiftX == 1 ? (dx == 0 ? 0.5f : 0.25f) : 1.0f;
                    uint2 pos = uint2(clamp(baseX + dx, 0, w), clamp(baseY + dy, 0, h));
                    acc += wx * clamp(src.read(pos).rgb, 0.0f, 1.0f);
                    total += wx;
                }
            }
            float3 rgb = acc / total;
            float y = lumaOf(rgb, p);
            float cb = (rgb.b - y) / (2.0f * (1.0f - p.kb));
            float cr = (rgb.r - y) / (2.0f * (1.0f - p.kr));
            float2 code = rint(float2(cb, cr) * p.chromaRange + p.chromaOffset);
            chroma.write(float4(code / p.codeScale, 0.0f, 0.0f), gid);
        }
        """
}

public struct YCbCrParameters: BitwiseCopyable {
    var kr: Float
    var kb: Float
    var codeScale: Float
    var lumaOffset: Float
    var lumaRange: Float
    var chromaOffset: Float
    var chromaRange: Float
    var chromaShiftX: UInt32
    var chromaShiftY: UInt32

    public init(color: ColorDescription, format: GPUPixelFormat) {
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
