import Metal

public struct Rotate: GPUFilter {
    public enum Angle: Sendable, Hashable, CaseIterable {
        case degrees90
        case degrees180
        case degrees270
    }

    public let angle: Angle

    public init(_ angle: Angle) {
        self.angle = angle
    }

    public func outputFormat(for input: FrameFormat) throws -> FrameFormat {
        switch angle {
        case .degrees90: try Transpose(.clockwise).outputFormat(for: input)
        case .degrees180: try Flip(horizontal: true, vertical: true).outputFormat(for: input)
        case .degrees270: try Transpose(.counterclockwise).outputFormat(for: input)
        }
    }

    public func encode(_ input: FrameTextures, into output: FrameTextures, pass: inout ComputePass) throws {
        switch angle {
        case .degrees90: try Transpose(.clockwise).encode(input, into: output, pass: &pass)
        case .degrees180: try Flip(horizontal: true, vertical: true).encode(input, into: output, pass: &pass)
        case .degrees270: try Transpose(.counterclockwise).encode(input, into: output, pass: &pass)
        }
    }
}
