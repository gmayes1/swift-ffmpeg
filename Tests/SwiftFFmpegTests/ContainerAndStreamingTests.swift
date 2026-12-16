import Foundation
import System
import Testing

@testable import SwiftFFmpegCore

@Suite("Matroska/WebM Lacing, MPEG-TS/fMP4 HLS & Streaming Pipe")
struct ContainerAndStreamingTests {
    @Test("MatroskaContainer OpusHead, Xiph/EBML lacing round-trip and WebM validation")
    func matroskaLacingOpusAndWebM() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let opusHead = MatroskaContainer.buildOpusHead(
            channels: 2, inputSampleRate: 48_000, preSkip: 312)
        #expect(opusHead.count == 19)
        #expect(String(decoding: opusHead.prefix(8), as: UTF8.self) == "OpusHead")

        // Build Xiph-laced SimpleBlock payload inside a full MKV via FFmpeg or unit-test laced EBML directly
        let mkvOpus = tempDir.appending(component: "opus.mkv")
        let unitData = MatroskaContainer.encodeMatroska(
            docType: "webm",
            durationMillis: 500,
            tracks: [
                MatroskaContainer.TrackInfo(
                    trackNumber: 1, trackType: 2, codecID: "A_OPUS",
                    codecPrivate: opusHead, width: nil, height: nil, sampleRate: 48_000, channels: 2
                )
            ],
            packets: [
                MatroskaContainer.Packet(
                    trackNumber: 1, ptsMillis: 0, isKeyframe: true, payload: Data(repeating: 0xAB, count: 40)),
                MatroskaContainer.Packet(
                    trackNumber: 1, ptsMillis: 20, isKeyframe: true, payload: Data(repeating: 0xCD, count: 40)
                ),
            ]
        )
        try unitData.write(to: mkvOpus)
        let probed = try await MediaProbe.inspect(path: mkvOpus.path(percentEncoded: false))
        #expect(probed.streams?.first?.codec_name == "opus")

        // WebM should reject H.264/AAC inputs
        let ffmpeg = try #require(TestFixtures.findFFmpeg())
        let h264MP4 = tempDir.appending(component: "av.mp4")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-v", "error",
                "-f", "lavfi", "-i", "testsrc=size=64x48:rate=25:d=0.4",
                "-f", "lavfi", "-i", "sine=frequency=440:r=48000:d=0.4",
                "-c:v", "libx264", "-c:a", "aac",
                h264MP4.path(percentEncoded: false),
            ])

        let badWebM = tempDir.appending(component: "bad.webm")
        var webmJob = TranscodeJob(
            inputPath: h264MP4.path(percentEncoded: false),
            outputPath: badWebM.path(percentEncoded: false))
        webmJob.videoCodec = "copy"
        webmJob.audioCodec = "copy"
        webmJob.overwriteExisting = true
        await #expect(throws: FFmpegError.self) {
            try await MatroskaContainer.muxFromAsset(job: webmJob)
        }

        // FFmpeg Xiph-laced Vorbis/Opus MKV parsing test
        let ffLacedMKV = tempDir.appending(component: "ff_laced.mkv")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=523:r=48000:d=0.3",
                "-c:a", "libopus", ffLacedMKV.path(percentEncoded: false),
            ])
        let parsedFF = try MatroskaContainer.parse(url: ffLacedMKV, includePackets: true)
        #expect(parsedFF.tracks.first?.codecID == "A_OPUS")
        #expect(parsedFF.packets.count >= 5)
    }

    @Test("MpegTSContainer handles ES demuxing and fMP4 HLS playlists")
    func mpegTSAndFmp4HLS() async throws {
        let ffmpeg = try #require(TestFixtures.findFFmpeg())
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcTS = tempDir.appending(component: "src.ts")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-v", "error",
                "-f", "lavfi", "-i", "testsrc=size=64x48:rate=25:d=0.8",
                "-f", "lavfi", "-i", "sine=frequency=440:r=48000:d=0.8",
                "-c:v", "libx264", "-g", "10", "-c:a", "aac",
                srcTS.path(percentEncoded: false),
            ])

        // Demux TS -> MP4
        let outMP4 = tempDir.appending(component: "demuxed.mp4")
        var demuxJob = TranscodeJob(
            inputPath: srcTS.path(percentEncoded: false), outputPath: outMP4.path(percentEncoded: false))
        demuxJob.overwriteExisting = true
        try await TranscodePipeline.run(job: demuxJob)
        let mp4Probe = try await MediaProbe.inspect(path: outMP4.path(percentEncoded: false))
        #expect(mp4Probe.streams?.contains(where: { $0.codec_name == "h264" }) == true)
        #expect(mp4Probe.streams?.contains(where: { $0.codec_name == "aac" }) == true)

        // Single-pass TS HLS with sliding list size
        let tsM3U8 = tempDir.appending(component: "ts.m3u8")
        var tsHLSJob = TranscodeJob(
            inputPath: outMP4.path(percentEncoded: false), outputPath: tsM3U8.path(percentEncoded: false))
        tsHLSJob.hlsSegmentSeconds = 0.4
        tsHLSJob.hlsListSize = 2
        tsHLSJob.overwriteExisting = true
        try await TranscodePipeline.run(job: tsHLSJob)
        let tsPlaylist = try String(contentsOf: tsM3U8, encoding: .utf8)
        #expect(tsPlaylist.contains("#EXTM3U"))
        #expect(tsPlaylist.contains("#EXT-X-ENDLIST"))

        // fMP4 HLS output (-hls_segment_type fmp4) on single-track audio (AVFoundation MPEG4AppleHLS passthrough)
        let aacOnly = tempDir.appending(component: "audio_only.m4a")
        try TestFixtures.runProcess(
            ffmpeg,
            args: [
                "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:r=48000:d=0.8",
                "-c:a", "aac", aacOnly.path(percentEncoded: false),
            ])
        let fmp4Dir = tempDir.appending(component: "fmp4_hls")
        try FileManager.default.createDirectory(at: fmp4Dir, withIntermediateDirectories: true)
        let fmp4M3U8 = fmp4Dir.appending(component: "master.m3u8")
        var fmp4Job = TranscodeJob(
            inputPath: aacOnly.path(percentEncoded: false),
            outputPath: fmp4M3U8.path(percentEncoded: false))
        fmp4Job.hlsSegmentType = "fmp4"
        fmp4Job.hlsSegmentSeconds = 0.4
        fmp4Job.overwriteExisting = true
        try await TranscodePipeline.run(job: fmp4Job)
        let fmp4Playlist = try String(contentsOf: fmp4M3U8, encoding: .utf8)
        #expect(fmp4Playlist.contains("#EXT-X-VERSION:7"))
        #expect(fmp4Playlist.contains("#EXT-X-MAP:URI=\"init.mp4\""))
        #expect(
            FileManager.default.fileExists(
                atPath: fmp4Dir.appending(component: "init.mp4").path(percentEncoded: false)))
    }

    @Test("PipeInputSpooler sniffs MP4, PNG, MKV, and MPEG-TS headers via streaming descriptors")
    func streamingSniffing() throws {
        #expect(
            PipeInputSpooler.sniffExtension(
                header: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])) == "mp4")
        #expect(
            PipeInputSpooler.sniffExtension(
                header: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) == "png")
        #expect(PipeInputSpooler.sniffExtension(header: Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F])) == "mkv")
        #expect(PipeInputSpooler.sniffExtension(header: Data([0x47, 0x40, 0x00, 0x10])) == "ts")
    }
}
