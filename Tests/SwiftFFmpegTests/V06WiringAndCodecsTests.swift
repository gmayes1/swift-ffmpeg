import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v0.6 End-to-End Wiring, Extended Containers & Software Codecs")
struct V06WiringAndCodecsTests {

    @Test("AudioPipeline decodes to mulaw, alaw, and adpcm_ima_wav raw outputs")
    func rawPCMEncodedAudioFormats() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v06-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appendingPathComponent("tone.wav")
        let wavJob = try CLIParser.parse(arguments: [
            "swift-ffmpeg", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=0.25",
            "-c:a", "pcm_s16le", wavURL.path,
        ])
        guard case .transcode(let tWav) = wavJob else {
            Issue.record("Expected transcode job")
            return
        }
        try await TranscodePipeline.run(job: tWav)

        for fmt in [AudioSampleFormat.mulaw, .alaw, .imaAdpcm] {
            let outURL = dir.appendingPathComponent("out.\(fmt.rawValue)")
            let pcmJob = try CLIParser.parse(arguments: [
                "swift-ffmpeg", "-y", "-i", wavURL.path,
                "-f", fmt.rawValue, "-ar", "8000", "-ac", "1", outURL.path,
            ])
            guard case .transcode(let tPcm) = pcmJob else {
                Issue.record("Expected transcode job")
                return
            }
            try await AudioPipeline.decodeToRawPCM(job: tPcm)
            let data = try Data(contentsOf: outURL)
            #expect(!data.isEmpty)
        }
    }

    @Test("TranscodePipeline muxes AVI and FLV containers end-to-end and probes them")
    func aviAndFlvEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v06-containers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        await withKnownIssue(
            "VideoToolbox/IOSurface XPC services are unavailable inside the sandbox",
            isIntermittent: true
        ) {
            let aviURL = dir.appendingPathComponent("out.avi")
            let aviCmd = try CLIParser.parse(arguments: [
                "swift-ffmpeg", "-y", "-f", "lavfi", "-i",
                "testsrc=size=160x120:rate=10:duration=0.3",
                aviURL.path,
            ])
            guard case .transcode(let tAvi) = aviCmd else {
                Issue.record("Expected transcode job")
                return
            }
            try await TranscodePipeline.run(job: tAvi)
            let aviProbe = try await MediaProbe.inspect(path: aviURL.path)
            #expect(aviProbe.format?.format_name == "avi")
            #expect(aviProbe.streams?.isEmpty == false)

            let flvURL = dir.appendingPathComponent("out.flv")
            let flvCmd = try CLIParser.parse(arguments: [
                "swift-ffmpeg", "-y", "-f", "lavfi", "-i",
                "testsrc=size=160x120:rate=10:duration=0.3",
                flvURL.path,
            ])
            guard case .transcode(let tFlv) = flvCmd else {
                Issue.record("Expected transcode job")
                return
            }
            try await TranscodePipeline.run(job: tFlv)
            let flvProbe = try await MediaProbe.inspect(path: flvURL.path)
            #expect(flvProbe.format?.format_name == "flv")
            #expect(flvProbe.streams?.isEmpty == false)
        }
    }

    @Test("ExtendedContainers build/probe DASH, MPEG-PS, MXF, and ASF")
    func extendedContainersRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v06-ext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // DASH MPD
        let mpdURL = dir.appendingPathComponent("manifest.mpd")
        let mpd = ExtendedContainers.buildDASHManifest(
            durationSeconds: 12.5,
            segmentDurationSeconds: 2.0,
            width: 1280,
            height: 720
        )
        try mpd.write(to: mpdURL, atomically: true, encoding: .utf8)
        let dashProbe = try await MediaProbe.inspect(path: mpdURL.path)
        #expect(dashProbe.format?.format_name == "dash")
        #expect(dashProbe.streams?.count == 1)

        // MPEG-PS
        let mpgURL = dir.appendingPathComponent("sample.mpg")
        var ps = Data([0x00, 0x00, 0x01, 0xBA, 0x44, 0x00, 0x04, 0x00, 0x04, 0x01, 0x00, 0x00, 0x03, 0xF8])
        ps.append(contentsOf: [0x00, 0x00, 0x01, 0xE0, 0x00, 0x04, 0x80, 0x00, 0x00, 0x00])
        ps.append(contentsOf: [0x00, 0x00, 0x01, 0xC0, 0x00, 0x04, 0x80, 0x00, 0x00, 0x00])
        try ps.write(to: mpgURL)
        let psProbe = try await MediaProbe.inspect(path: mpgURL.path)
        #expect(psProbe.format?.format_name == "mpeg")
        #expect(psProbe.streams?.count == 2)

        // MXF
        let mxfURL = dir.appendingPathComponent("sample.mxf")
        let mxfKey: [UInt8] = [
            0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01,
            0x0D, 0x01, 0x02, 0x01, 0x01, 0x02, 0x04, 0x00,
        ]
        try Data(mxfKey + [0x00, 0x00, 0x00, 0x00]).write(to: mxfURL)
        let mxfProbe = try await MediaProbe.inspect(path: mxfURL.path)
        #expect(mxfProbe.format?.format_name == "mxf")

        // ASF / WMV
        let asfURL = dir.appendingPathComponent("sample.wmv")
        let asfGuid: [UInt8] = [
            0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
            0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
        ]
        try Data(asfGuid + [UInt8](repeating: 0, count: 16)).write(to: asfURL)
        let asfProbe = try await MediaProbe.inspect(path: asfURL.path)
        #expect(asfProbe.format?.format_name == "asf")
    }

    @Test("SoftwareCodecs IVF, VP8, AV1 OBU, Vorbis, Theora, DTS, and TrueHD parsers")
    func softwareCodecParsers() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v06-codecs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // IVF round-trip + probe
        let ivfHeader = SoftwareCodecs.IVFHeader(
            fourCC: "VP80", width: 320, height: 240, timebaseDen: 30, timebaseNum: 1, frameCount: 2)
        let vp8Key = Data([0x10, 0x00, 0x00, 0x9D, 0x01, 0x2A, 0x40, 0x01, 0xF0, 0x00])
        let ivfData = SoftwareCodecs.encodeIVF(
            header: ivfHeader,
            frames: [
                (pts: 0, data: vp8Key),
                (pts: 1, data: Data([0x11, 0x00, 0x00])),
            ])
        let ivfURL = dir.appendingPathComponent("clip.ivf")
        try ivfData.write(to: ivfURL)
        let (parsedHeader, parsedFrames) = try SoftwareCodecs.parseIVF(url: ivfURL)
        #expect(parsedHeader.fourCC == "VP80")
        #expect(parsedHeader.width == 320)
        #expect(parsedHeader.height == 240)
        #expect(parsedFrames == 2)

        let ivfProbe = try await MediaProbe.inspect(path: ivfURL.path)
        #expect(ivfProbe.format?.format_name == "ivf")
        #expect(ivfProbe.streams?.first?.codec_name == "vp8")

        // VP8 keyframe header
        let vp8Info = try SoftwareCodecs.parseVP8KeyframeHeader(vp8Key)
        #expect(vp8Info.width == 320)
        #expect(vp8Info.height == 240)

        // AV1 OBU parser: Temporal Delimiter (type 2, has_size=1, size=0) + Sequence Header (type 1, has_size=1, size=2)
        let av1Stream = Data([0x12, 0x00, 0x0A, 0x02, 0xAA, 0xBB])
        let obus = try SoftwareCodecs.parseAV1OBUs(av1Stream)
        #expect(obus.count == 2)
        #expect(obus[0].type == 2)
        #expect(obus[1].type == 1)
        #expect(obus[1].payload == Data([0xAA, 0xBB]))

        // Vorbis ID header
        var vorbis = Data([0x01])
        vorbis.append(contentsOf: "vorbis".utf8)
        vorbis.append(contentsOf: [0, 0, 0, 0])  // version 0
        vorbis.append(2)  // stereo
        vorbis.append(contentsOf: [0x80, 0xBB, 0x00, 0x00])  // 48000 Hz
        vorbis.append(contentsOf: [UInt8](repeating: 0, count: 14))
        let vorbisInfo = try SoftwareCodecs.parseVorbisIDHeader(vorbis)
        #expect(vorbisInfo.channels == 2)
        #expect(vorbisInfo.sampleRate == 48_000)

        // Theora ID header
        var theora = Data([0x80])
        theora.append(contentsOf: "theora".utf8)
        theora.append(contentsOf: [3, 2, 1])  // v3.2.1
        theora.append(contentsOf: [0x00, 0x14, 0x00, 0x0F])  // 20x15 macroblocks -> 320x240
        theora.append(contentsOf: [UInt8](repeating: 0, count: 28))
        let theoraInfo = try SoftwareCodecs.parseTheoraIDHeader(theora)
        #expect(theoraInfo.frameWidth == 320)
        #expect(theoraInfo.frameHeight == 240)

        // DTS & TrueHD sync
        #expect(SoftwareCodecs.detectDTSSync(Data([0x7F, 0xFE, 0x80, 0x01, 0x00])))
        #expect(SoftwareCodecs.detectTrueHDSync(Data([0x00, 0x00, 0x00, 0x00, 0xF8, 0x72, 0x6F, 0xBA])))
    }

    @Test("v0.6 video and audio filters: lenscorrection, chromashift, speechnorm, afftdn")
    func v06Filters() throws {
        // Video filters
        let vf = try VideoFilter.parseChain("lenscorrection=k1=0.1:k2=-0.05,chromashift=cbh=2:crh=-2")
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 32, height: 32)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 32 && dims.1 == 32)

        // Audio filters
        let af = try AudioFilter.parseChain("speechnorm=p=0.9:e=4,afftdn=nf=-30")
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 1)
        var samples = [Float](repeating: 0, count: 4096)
        for i in 0..<samples.count {
            samples[i] = 0.2 * sinf(2 * .pi * 440 * Float(i) / 48_000)
        }
        dsp.process(&samples)
        #expect(samples.count == 4096)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)
    }
}
