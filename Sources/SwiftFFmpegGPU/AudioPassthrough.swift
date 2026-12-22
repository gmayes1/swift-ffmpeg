import AVFoundation
import CoreMedia

public enum AudioMode: Sendable, Hashable {
    case passthrough
    case discard
}

struct AudioPassthrough {
    struct Track {
        let id: CMPersistentTrackID
        let formatDescription: CMFormatDescription
        let start: CMTime
        let timescale: CMTimeScale
        let isEnabled: Bool
        let languageCode: String?
        let extendedLanguageTag: String?
    }

    let asset: AVURLAsset
    let tracks: [Track]

    var timescale: CMTimeScale? { tracks.map(\.timescale).max() }
    var earliestStart: CMTime? { tracks.map(\.start).min() }

    init(url: URL) async throws {
        asset = AVURLAsset(url: url)
        var loaded: [Track] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let (descriptions, segments, timescale, isEnabled, languageCode, languageTag) = try await track.load(
                .formatDescriptions, .segments, .naturalTimeScale, .isEnabled, .languageCode, .extendedLanguageTag)
            guard let description = descriptions.first, let shown = segments.first(where: { !$0.isEmpty }) else {
                continue
            }
            loaded.append(
                Track(
                    id: track.trackID, formatDescription: description, start: shown.timeMapping.target.start,
                    timescale: timescale, isEnabled: isEnabled,
                    languageCode: languageCode, extendedLanguageTag: languageTag))
        }
        tracks = loaded
    }

    func makeInput(for track: Track) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(
            mediaType: .audio, outputSettings: nil, sourceFormatHint: track.formatDescription)
        input.marksOutputTrackAsEnabled = track.isEnabled
        input.languageCode = track.languageCode
        input.extendedLanguageTag = track.extendedLanguageTag
        return input
    }
}

actor TrackWriter {
    typealias Sample = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>

    private let receiver: AVAssetWriterInput.SampleBufferReceiver

    init(_ receiver: sending AVAssetWriterInput.SampleBufferReceiver) {
        self.receiver = receiver
    }

    func copyTrack(_ id: CMPersistentTrackID, of asset: AVURLAsset) async throws {
        guard let track = try await asset.loadTrack(withTrackID: id) else {
            throw GPUError.readerFailed("audio track \(id) disappeared from \(asset.url.lastPathComponent)")
        }
        let reader = try AVAssetReader(asset: asset)
        let provider = reader.outputProvider(for: AVAssetReaderTrackOutput(track: track, outputSettings: nil))
        try reader.start()
        while let sample = try await provider.next() {
            try Task.checkCancellation()
            try await receiver.append(sample)
        }
        receiver.finish()
    }

    func write(_ first: Sample, then channel: BoundedChannel<Sample>) async throws {
        try await receiver.append(first)
        while let sample = try await channel.receive() {
            try await receiver.append(sample)
        }
        receiver.finish()
    }
}
