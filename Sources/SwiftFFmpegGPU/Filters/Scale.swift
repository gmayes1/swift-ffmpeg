import Metal

public enum ResampleKernel: Sendable, Hashable {
    case lanczos(taps: Int = 3)
    case bicubic(sharpness: Float = 0.6)
    case bilinear

    var kind: UInt32 {
        switch self {
        case .lanczos: 0
        case .bicubic: 1
        case .bilinear: 2
        }
    }

    var parameter: Float {
        switch self {
        case .lanczos(let taps): Float(taps)
        case .bicubic(let sharpness): sharpness
        case .bilinear: 1
        }
    }
}

public struct Scale: GPUFilter {
    public let width: Int
    public let height: Int
    public let kernel: ResampleKernel

    public init(width: Int, height: Int, kernel: ResampleKernel = .lanczos()) {
        self.width = width
        self.height = height
        self.kernel = kernel
    }

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        guard width > 0, height > 0 else { throw GPUError.invalidArgument("scale size must be positive") }
        var output = input
        output.width = width
        output.height = height
        return output
    }

    public func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws {
        let format = input.format.pixelFormat
        for plane in input.planes.indices {
            let source = input.planes[plane]
            let destination = output.planes[plane]
            let horizontalPhase: Float = plane > 0 && format.chromaSubsampling.horizontal == 2 ? 0.25 : 0.5
            let intermediate = try pass.scratchTexture(
                width: destination.width, height: source.height,
                format: Self.intermediateFormat(for: destination.pixelFormat))
            try pass.dispatch(
                Self.kernel,
                textures: [source, intermediate],
                parameters: Parameters(
                    scale: Float(source.width) / Float(destination.width), phase: horizontalPhase, axis: 0,
                    sourceLength: UInt32(source.width), kernelKind: kernel.kind, kernelParameter: kernel.parameter),
                grid: (intermediate.width, intermediate.height))
            try pass.dispatch(
                Self.kernel,
                textures: [intermediate, destination],
                parameters: Parameters(
                    scale: Float(source.height) / Float(destination.height), phase: 0.5, axis: 1,
                    sourceLength: UInt32(source.height), kernelKind: kernel.kind, kernelParameter: kernel.parameter),
                grid: (destination.width, destination.height))
        }
    }

    static func intermediateFormat(for destination: MTLPixelFormat) -> MTLPixelFormat {
        switch destination {
        case .r8Unorm, .r16Unorm, .r16Float, .r32Float: .r32Float
        case .rg8Unorm, .rg16Unorm, .rg16Float, .rg32Float: .rg32Float
        default: .rgba32Float
        }
    }

    struct Parameters: BitwiseCopyable {
        var scale: Float
        var phase: Float
        var axis: UInt32
        var sourceLength: UInt32
        var kernelKind: UInt32
        var kernelParameter: Float
    }

    static let kernel = GPUKernel(
        name: "resample_pass",
        source: """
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
            """)
}
