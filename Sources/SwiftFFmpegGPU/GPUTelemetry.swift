import Foundation
import Synchronization
import os

public struct GPUTelemetrySnapshot: Sendable, Codable {
    public var gpuSubmissions: Int
    public var gpuSubmissionSeconds: Double
    public var framesDecoded: Int
    public var framesEncoded: Int
    public var cpuPixelAccesses: Int
}

public final class GPUTelemetry: Sendable {
    static let cpuPixelAccessCount = Atomic<Int>(0)
    static let signposter = OSSignposter(subsystem: "SwiftFFmpegGPU", category: .pointsOfInterest)

    private let state = OSAllocatedUnfairLock(
        initialState: GPUTelemetrySnapshot(
            gpuSubmissions: 0, gpuSubmissionSeconds: 0, framesDecoded: 0, framesEncoded: 0, cpuPixelAccesses: 0))

    public var snapshot: GPUTelemetrySnapshot {
        var snapshot = state.withLock { $0 }
        snapshot.cpuPixelAccesses = Self.cpuPixelAccessCount.load(ordering: .relaxed)
        return snapshot
    }

    func recordGPUSubmission(label: String, duration: Duration) {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
        state.withLock {
            $0.gpuSubmissions += 1
            $0.gpuSubmissionSeconds += seconds
        }
    }

    func recordDecodedFrame() { state.withLock { $0.framesDecoded += 1 } }
    func recordEncodedFrame() { state.withLock { $0.framesEncoded += 1 } }
    static func recordCPUPixelAccess() { cpuPixelAccessCount.add(1, ordering: .relaxed) }
}
