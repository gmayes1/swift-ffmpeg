import AVFoundation
import CoreMedia
import Foundation

public enum RemuxPipeline {
    public static func remux(
        input: String,
        output: String,
        overwrite: Bool? = nil,
        maps: [String] = [],
        disableVideo: Bool = false,
        disableAudio: Bool = false,
        disableSubtitles: Bool = false,
        startTimeSeconds: Double? = nil,
        durationSeconds: Double? = nil,
        toTimeSeconds: Double? = nil,
        outputFormat: String? = nil
    ) async throws {
        let destination = URL(filePath: output)
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            switch overwrite {
            case false:
                return
            case nil:
                throw FFmpegError.outputAlreadyExists(output)
            case true:
                break
            }
        }

        let fileType = try resolveFileType(
            extensionName: outputFormat ?? destination.pathExtension
        )

        let source = makeAssetURL(from: input)
        let asset = AVURLAsset(
            url: source,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.load(.tracks)
        guard !tracks.isEmpty else {
            throw FFmpegError.mediaFailure("No tracks found in input: \(input)")
        }

        let selectedTracks = try selectTracks(
            from: tracks,
            maps: maps,
            disableVideo: disableVideo,
            disableAudio: disableAudio,
            disableSubtitles: disableSubtitles
        )

        let needsCustomTrackCopy = selectedTracks.count != tracks.count
            || startTimeSeconds != nil
            || durationSeconds != nil
            || toTimeSeconds != nil

        try await stageAndPublish(to: destination, overwrite: overwrite ?? false) { staged in
            if !needsCustomTrackCopy,
               let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
               session.supportedFileTypes.contains(fileType) {
                try await session.export(to: staged, as: fileType)
                let exportedTracks = try await AVURLAsset(url: staged).load(.tracks)
                guard tracks.map(\.mediaType.rawValue).sorted()
                    == exportedTracks.map(\.mediaType.rawValue).sorted() else {
                    throw FFmpegError.changedTrackInventory
                }
            } else {
                try await passthroughCopyWithReaderWriter(
                    asset: asset,
                    tracks: selectedTracks,
                    destination: staged,
                    fileType: fileType,
                    startTimeSeconds: startTimeSeconds,
                    durationSeconds: durationSeconds,
                    toTimeSeconds: toTimeSeconds
                )
            }
        }
    }

    /// Uses macOS 26+ `AVAssetReader.outputProvider(for:)` (`CMReadySampleBuffer`) and
    /// `AVAssetWriter.inputReceiver(for:)` (`SampleBufferReceiver`) for pure async/await
    /// zero-transcode packet passthrough.
    private static func passthroughCopyWithReaderWriter(
        asset: AVURLAsset,
        tracks: [AVAssetTrack],
        destination: URL,
        fileType: AVFileType,
        startTimeSeconds: Double?,
        durationSeconds: Double?,
        toTimeSeconds: Double?
    ) async throws {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)

        if let range = try await resolveTimeRange(
            asset: asset,
            start: startTimeSeconds,
            duration: durationSeconds,
            to: toTimeSeconds
        ) {
            reader.timeRange = range
        }

        struct TrackPipe: @unchecked Sendable {
            let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            let receiver: AVAssetWriterInput.SampleBufferReceiver
        }

        var pipes: [TrackPipe] = []
        for track in tracks {
            let descriptions = try await track.load(.formatDescriptions)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(
                mediaType: track.mediaType,
                outputSettings: nil,
                sourceFormatHint: descriptions.first
            )
            if track.mediaType == .video {
                input.transform = try await track.load(.preferredTransform)
            }
            let provider = reader.outputProvider(for: output)
            let receiver = writer.inputReceiver(for: input)
            pipes.append(TrackPipe(provider: provider, receiver: receiver))
        }

        try reader.start()
        try writer.start()
        let sessionStart = startTimeSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .zero
        writer.startSession(atSourceTime: sessionStart)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for pipe in pipes {
                group.addTask {
                    while let sample = try await pipe.provider.next() {
                        try await pipe.receiver.append(sample)
                    }
                    pipe.receiver.finish()
                }
            }
            try await group.waitForAll()
        }

        await writer.finishWriting()
        if writer.status == .failed {
            throw writer.error ?? FFmpegError.mediaFailure("AVAssetWriter failed while finalizing output.")
        }
        if reader.status == .failed {
            throw reader.error ?? FFmpegError.mediaFailure("AVAssetReader failed while reading input.")
        }
    }

    public static func selectTracks(
        from tracks: [AVAssetTrack],
        maps: [String],
        disableVideo: Bool,
        disableAudio: Bool,
        disableSubtitles: Bool
    ) throws -> [AVAssetTrack] {
        var selected: [AVAssetTrack]
        if maps.isEmpty {
            selected = tracks
        } else {
            selected = []
            for spec in maps {
                let matched = matchTracks(tracks: tracks, specifier: spec)
                if matched.isEmpty {
                    throw FFmpegError.noMatchingStream(spec)
                }
                for track in matched where !selected.contains(where: { $0.trackID == track.trackID }) {
                    selected.append(track)
                }
            }
        }

        return selected.filter { track in
            if disableVideo && track.mediaType == .video { return false }
            if disableAudio && track.mediaType == .audio { return false }
            if disableSubtitles && [.subtitle, .text, .closedCaption].contains(track.mediaType) { return false }
            return true
        }
    }

    private static func matchTracks(tracks: [AVAssetTrack], specifier: String) -> [AVAssetTrack] {
        // Supports "0", "0:0", "0:v", "0:v:0", "0:a", "0:a:0", "0:s:0"
        let parts = specifier.split(separator: ":").map(String.init)
        guard !parts.isEmpty else { return [] }
        if parts.count == 1 {
            return parts[0] == "0" ? tracks : []
        }
        guard parts[0] == "0" else { return [] }
        if let directIdx = Int(parts[1]) {
            return directIdx < tracks.count ? [tracks[directIdx]] : []
        }
        let mediaType: AVMediaType? = switch parts[1] {
        case "v": .video
        case "a": .audio
        case "s": .subtitle
        default: nil
        }
        guard let mediaType else { return [] }
        let matching = tracks.filter { $0.mediaType == mediaType }
        if parts.count >= 3, let subIdx = Int(parts[2]) {
            return subIdx < matching.count ? [matching[subIdx]] : []
        }
        return matching
    }

    public static func resolveTimeRange(
        asset: AVURLAsset,
        start: Double?,
        duration: Double?,
        to: Double?
    ) async throws -> CMTimeRange? {
        guard start != nil || duration != nil || to != nil else {
            return nil
        }
        let assetDuration = try await asset.load(.duration)
        let startCM = CMTime(seconds: start ?? 0.0, preferredTimescale: 600)
        let durCM: CMTime
        if let duration {
            durCM = CMTime(seconds: duration, preferredTimescale: 600)
        } else if let to {
            let endCM = CMTime(seconds: to, preferredTimescale: 600)
            durCM = max(.zero, endCM - startCM)
        } else {
            durCM = max(.zero, assetDuration - startCM)
        }
        return CMTimeRange(start: startCM, duration: durCM)
    }

    public static func resolveFileType(extensionName: String) throws(FFmpegError) -> AVFileType {
        switch extensionName.lowercased() {
        case "mov": .mov
        case "mp4": .mp4
        case "m4a": .m4a
        case "m4v": .m4v
        case "3gp": .mobile3GPP
        case "caf": .caf
        case "wav": .wav
        case "aif", "aiff": .aiff
        default:
            throw .unsupportedFormat(extensionName)
        }
    }

    public static func makeAssetURL(from input: String) -> URL {
        if input.hasPrefix("http://") || input.hasPrefix("https://"), let url = URL(string: input) {
            return url
        }
        return URL(filePath: input)
    }

    public static func stageAndPublish(
        to destination: URL,
        overwrite: Bool,
        body: (URL) async throws -> Void
    ) async throws {
        let files = FileManager.default
        let tempDir = destination.deletingLastPathComponent()
            .appending(component: ".swift-ffmpeg-" + UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: tempDir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: tempDir) }

        let staged = tempDir.appending(component: destination.lastPathComponent)
        try await body(staged)

        if overwrite && files.fileExists(atPath: destination.path(percentEncoded: false)) {
            _ = try files.replaceItemAt(destination, withItemAt: staged)
        } else {
            try files.linkItem(at: staged, to: destination)
        }
    }
}
