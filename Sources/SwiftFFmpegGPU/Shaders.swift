enum Shaders {
    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct ResampleParams {
            float scale;
            float phase;
            uint axis;
            uint sourceLength;
            uint kernelKind;
            float kernelParameter;
        };

        inline float sinc(float x) {
            if (fabs(x) < 1e-6f) { return 1.0f; }
            float px = M_PI_F * x;
            return sin(px) / px;
        }

        inline float kernelWeight(float x, uint kind, float a) {
            x = fabs(x);
            if (kind == 0) {
                return x < a ? sinc(x) * sinc(x / a) : 0.0f;
            }
            if (kind == 1) {
                float b = 0.0f;
                float c = a;
                if (x < 1.0f) {
                    return ((12.0f - 9.0f * b - 6.0f * c) * x * x * x + (-18.0f + 12.0f * b + 6.0f * c) * x * x + (6.0f - 2.0f * b)) / 6.0f;
                }
                if (x < 2.0f) {
                    return ((-b - 6.0f * c) * x * x * x + (6.0f * b + 30.0f * c) * x * x + (-12.0f * b - 48.0f * c) * x + (8.0f * b + 24.0f * c)) / 6.0f;
                }
                return 0.0f;
            }
            return x < 1.0f ? 1.0f - x : 0.0f;
        }

        inline float kernelRadius(uint kind, float a) {
            return kind == 0 ? a : (kind == 1 ? 2.0f : 1.0f);
        }

        kernel void resample_pass(texture2d<float, access::read> src [[texture(0)]],
                                  texture2d<float, access::write> dst [[texture(1)]],
                                  constant ResampleParams& p [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
            if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
            bool horizontal = p.axis == 0;
            float outCoord = float(horizontal ? gid.x : gid.y);
            float center = outCoord * p.scale + p.phase * (p.scale - 1.0f);
            float stretch = max(p.scale, 1.0f);
            float radius = kernelRadius(p.kernelKind, p.kernelParameter) * stretch;
            int first = int(ceil(center - radius));
            int last = int(floor(center + radius));
            int limit = int(p.sourceLength) - 1;
            float4 sum = 0.0f;
            float weightSum = 0.0f;
            for (int i = first; i <= last; ++i) {
                float w = kernelWeight((float(i) - center) / stretch, p.kernelKind, p.kernelParameter);
                if (w == 0.0f) { continue; }
                int c = clamp(i, 0, limit);
                uint2 pos = horizontal ? uint2(uint(c), gid.y) : uint2(gid.x, uint(c));
                sum += w * src.read(pos);
                weightSum += w;
            }
            dst.write(sum / weightSum, gid);
        }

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
