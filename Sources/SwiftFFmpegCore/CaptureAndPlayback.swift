import AVFoundation
import Foundation

public enum CaptureAndPlayback {
    public static func renderCaptureDeviceList() -> String {
        let videoSession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video,
            position: .unspecified
        )
        let audioSession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )

        var lines = ["[AVFoundation indev] AVFoundation video devices:"]
        for (idx, dev) in videoSession.devices.enumerated() {
            lines.append("[AVFoundation indev] [\(idx)] \(dev.localizedName)")
        }
        lines.append("[AVFoundation indev] AVFoundation audio devices:")
        for (idx, dev) in audioSession.devices.enumerated() {
            lines.append("[AVFoundation indev] [\(idx)] \(dev.localizedName)")
        }
        return lines.joined(separator: "\n")
    }

    public static func captureFromAVFoundation(job: TranscodeJob) async throws {
        let spec = job.inputPath
        let parts = spec.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(
            String.init)
        let videoIdx = parts.first.flatMap(Int.init)
        let audioIdx = parts.count > 1 ? Int(parts[1]) : nil

        let session = AVCaptureSession()
        session.beginConfiguration()

        if let vIdx = videoIdx {
            let devices = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .external],
                mediaType: .video,
                position: .unspecified
            ).devices
            guard vIdx >= 0, vIdx < devices.count else {
                throw FFmpegError.inputNotFound("AVFoundation video device [\(vIdx)]")
            }
            let input = try AVCaptureDeviceInput(device: devices[vIdx])
            if session.canAddInput(input) { session.addInput(input) }
        }

        if let aIdx = audioIdx {
            let devices = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone, .external],
                mediaType: .audio,
                position: .unspecified
            ).devices
            guard aIdx >= 0, aIdx < devices.count else {
                throw FFmpegError.inputNotFound("AVFoundation audio device [\(aIdx)]")
            }
            let input = try AVCaptureDeviceInput(device: devices[aIdx])
            if session.canAddInput(input) { session.addInput(input) }
        }

        let movieOutput = AVCaptureMovieFileOutput()
        guard session.canAddOutput(movieOutput) else {
            throw FFmpegError.mediaFailure("AVCaptureSession cannot record movie output.")
        }
        session.addOutput(movieOutput)
        session.commitConfiguration()

        let delegate = CaptureDelegate()
        guard
            let outURL = try OutputStaging.prepareDestination(
                path: job.outputPath,
                overwrite: job.overwriteExisting,
                allowPipe: false
            )
        else {
            throw FFmpegError.outputCancelledExisting(job.outputPath)
        }
        if job.overwriteExisting == true {
            try? FileManager.default.removeItem(at: outURL)
        }

        session.startRunning()
        let dur = job.durationSeconds ?? 5.0
        movieOutput.maxRecordedDuration = CMTime(seconds: dur, preferredTimescale: 600)
        try await delegate.record(output: movieOutput, to: outURL)
        session.stopRunning()
    }

    public static func playMedia(path: String) async throws {
        let url = RemuxPipeline.makeAssetURL(from: path)
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.play()

        let seconds = duration.seconds.isFinite && duration.seconds > 0 ? duration.seconds : 1.0
        try await Task.sleep(for: .seconds(seconds))
        player.pause()
    }
}

private final class CaptureDelegate: NSObject, AVCaptureFileOutputRecordingDelegate,
    @unchecked Sendable
{
    private var continuation: CheckedContinuation<Void, any Error>?

    func record(output: AVCaptureMovieFileOutput, to url: URL) async throws {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            output.startRecording(to: url, recordingDelegate: self)
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: (any Error)?
    ) {
        if let error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
