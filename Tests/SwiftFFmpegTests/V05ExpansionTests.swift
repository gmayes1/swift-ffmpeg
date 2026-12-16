import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v0.5 Containers, Pure-Swift Audio Codecs, Expanded Filters & Network Protocols")
struct V05ExpansionTests {
    @Test("OggContainer encodes, parses, and probes RFC 7845 Ogg/Opus streams")
    func oggOpusRoundTrip() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let oggURL = tempDir.appending(component: "sample.opus")
        let encoded = OggContainer.encodeOggOpus(
            channels: 2,
            inputSampleRate: 48_000,
            preSkip: 312,
            packets: [Data(repeating: 0xAA, count: 60), Data(repeating: 0xBB, count: 60)]
        )
        try encoded.write(to: oggURL)

        let parsed = try OggContainer.parseOpus(url: oggURL)
        #expect(parsed.channels == 2)
        #expect(parsed.packets.count == 2)
        #expect(PipeInputSpooler.sniffExtension(header: encoded.prefix(16)) == "ogg")

        let probe = try await MediaProbe.inspect(path: oggURL.path(percentEncoded: false))
        #expect(probe.format?.format_name == "ogg")
        #expect(probe.streams?.first?.codec_name == "opus")
    }

    @Test("AVIContainer and FLVContainer encode, parse, and probe cleanly")
    func aviAndFlvRoundTrip() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let aviURL = tempDir.appending(component: "clip.avi")
        let aviData = AVIContainer.encodeAVI(
            width: 320,
            height: 240,
            fps: 30.0,
            fourCC: "MJPG",
            videoFrames: [Data([0xFF, 0xD8, 0xFF, 0xD9]), Data([0xFF, 0xD8, 0xFF, 0xD9])]
        )
        try aviData.write(to: aviURL)
        let aviProbe = try await MediaProbe.inspect(path: aviURL.path(percentEncoded: false))
        #expect(aviProbe.format?.format_name == "avi")
        #expect(aviProbe.streams?.first?.width == 320)
        #expect(aviProbe.streams?.first?.height == 240)

        let flvURL = tempDir.appending(component: "clip.flv")
        let flvData = FLVContainer.encodeFLV(
            hasVideo: true,
            hasAudio: true,
            tags: [
                FLVContainer.Tag(type: 9, timestampMillis: 0, payload: Data([0x17, 0x00, 0x00, 0x00, 0x00])),
                FLVContainer.Tag(type: 8, timestampMillis: 40, payload: Data([0xAF, 0x00, 0x11, 0x90])),
            ]
        )
        try flvData.write(to: flvURL)
        #expect(PipeInputSpooler.sniffExtension(header: flvData.prefix(16)) == "flv")
        let flvProbe = try await MediaProbe.inspect(path: flvURL.path(percentEncoded: false))
        #expect(flvProbe.format?.format_name == "flv")
        #expect(flvProbe.streams?.count == 2)
    }

    @Test("PureSwiftAudioCodecs G.711 Mu-law, A-law, and IMA ADPCM round-trip accurately")
    func pureSwiftAudioCodecs() {
        let pcm: [Int16] = (0..<256).map { i in
            Int16((sin(Double(i) * 0.15) * 20_000.0).rounded())
        }

        let muEncoded = PureSwiftAudioCodecs.encodeMuLaw(pcm)
        let muDecoded = PureSwiftAudioCodecs.decodeMuLaw(muEncoded)
        #expect(muDecoded.count == pcm.count)
        let muMaxErr = zip(pcm, muDecoded).map { abs(Int($0) - Int($1)) }.max() ?? Int.max
        #expect(muMaxErr < 1024)

        let aEncoded = PureSwiftAudioCodecs.encodeALaw(pcm)
        let aDecoded = PureSwiftAudioCodecs.decodeALaw(aEncoded)
        #expect(aDecoded.count == pcm.count)
        let aMaxErr = zip(pcm, aDecoded).map { abs(Int($0) - Int($1)) }.max() ?? Int.max
        #expect(aMaxErr < 1024)

        let imaEncoded = PureSwiftAudioCodecs.encodeIMAADPCM(pcm)
        let imaDecoded = PureSwiftAudioCodecs.decodeIMAADPCM(imaEncoded, expectedSamples: pcm.count)
        #expect(imaDecoded.count == pcm.count)
        #expect(imaDecoded[0] == pcm[0])
    }

    @Test("Expanded v0.5 video & audio filters execute cleanly")
    func expandedFilters() throws {
        let vf = try VideoFilter.parseChain(
            "vignette=PI/4,colorkey=color=green:similarity=0.1:blend=0.05,curves=preset=vintage,lutrgb=r='clip(val*1.1,0,255)',edgedetect"
        )
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 16 && dims.1 == 16)

        let af = try AudioFilter.parseChain(
            "aecho=0.8:0.8:20:0.4,flanger=delay=2:depth=1:speed=0.5,dcshift=0.05,stereotools=balance_out=0.2:phaser=1"
        )
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.2, count: 4096)
        dsp.process(&samples)
        #expect(samples.count == 4096)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)
    }

    @Test("NetworkStreaming RTP packet codec, RTSP signaling, SDP parser, and HLS playlist parser")
    func networkStreamingProtocols() throws {
        let pkt = NetworkStreaming.RTPPacket(
            payloadType: 33,
            marker: true,
            sequenceNumber: 42,
            timestamp: 90_000,
            ssrc: 0x1234_5678,
            payload: Data(repeating: 0x47, count: 188)
        )
        let decoded = try NetworkStreaming.RTPPacket.decode(pkt.encode())
        #expect(decoded == pkt)

        let req = NetworkStreaming.buildRTSPRequest(method: "DESCRIBE", url: "rtsp://example.com/live", cseq: 2)
        let reqText = String(decoding: req, as: UTF8.self)
        #expect(reqText.contains("DESCRIBE rtsp://example.com/live RTSP/1.0"))
        #expect(reqText.contains("CSeq: 2"))

        let sdp = """
            v=0
            m=video 0 RTP/AVP 96
            a=rtpmap:96 H264/90000
            a=control:trackID=0
            m=audio 0 RTP/AVP 97
            a=rtpmap:97 MPEG4-GENERIC/48000
            a=control:trackID=1
            """
        let tracks = NetworkStreaming.parseSDP(sdp)
        #expect(tracks.count == 2)
        #expect(tracks[0].encodingName == "H264")
        #expect(tracks[0].clockRate == 90_000)
        #expect(tracks[1].controlURL == "trackID=1")

        let base = try #require(URL(string: "https://cdn.example.com/hls/master.m3u8"))
        let segs = NetworkStreaming.parseHLSPlaylist("#EXTM3U\n#EXTINF:2.0,\nseg0.ts\nseg1.ts\n", baseURL: base)
        #expect(
            segs.map(\.absoluteString) == [
                "https://cdn.example.com/hls/seg0.ts",
                "https://cdn.example.com/hls/seg1.ts",
            ])
    }

    @Test("CoreText drawtext renders visible text pixels and FilterComplex amerge/channelsplit execute")
    func drawtextAndAudioChannelComplex() async throws {
        let chain = try VideoFilter.parseChain("drawtext=text='Hi':x=4:y=4:fontsize=18:fontcolor=white")
        let proc = VideoFilterProcessor(filters: chain)
        let blackBG = vImage.PixelBuffer<vImage.Interleaved8x4>(width: 64, height: 32)
        blackBG.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            memset(base, 0, buf.rowBytes * 32)
            for y in 0..<32 {
                let row = base.advanced(by: y * buf.rowBytes)
                for x in 0..<64 {
                    row.storeBytes(of: 255, toByteOffset: x * 4 + 3, as: UInt8.self)
                }
            }
        }
        let rendered = proc.processBuffer(blackBG)
        var nonBlackPixels = 0
        rendered.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            for y in 0..<32 {
                let row = base.advanced(by: y * buf.rowBytes)
                for x in 0..<64 {
                    if row.load(fromByteOffset: x * 4 + 2, as: UInt8.self) > 10 {
                        nonBlackPixels += 1
                    }
                }
            }
        }
        #expect(nonBlackPixels > 10)

        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let mergedURL = tempDir.appending(component: "merged.wav")
        var mergeJob = TranscodeJob(
            inputPath: "sine=f=440:r=48000:c=2:d=0.1", outputPath: mergedURL.path(percentEncoded: false))
        mergeJob.inputs = [
            InputSpec(path: "sine=f=440:r=48000:c=2:d=0.1", format: "lavfi"),
            InputSpec(path: "sine=f=880:r=48000:c=2:d=0.1", format: "lavfi"),
        ]
        mergeJob.filterComplex = "[0:a][1:a]amerge=inputs=2[m];[m]channelsplit[left][right]"
        mergeJob.maps = ["[left]"]
        mergeJob.overwriteExisting = true
        try await TranscodePipeline.run(job: mergeJob)
        let probe = try await MediaProbe.inspect(path: mergedURL.path(percentEncoded: false))
        #expect(probe.streams?.first?.codec_type == "audio")
    }
}
