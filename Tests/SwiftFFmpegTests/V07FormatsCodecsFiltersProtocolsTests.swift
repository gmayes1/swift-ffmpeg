import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v0.7 Additional Formats, Codecs, Filters & Protocols")
struct V07FormatsCodecsFiltersProtocolsTests {

    @Test("AdditionalFormats Y4M, AU, W64, NUT, Annex-B, ADTS, Concat, Hash, and LRC")
    func additionalFormatsRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v07-fmt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // YUV4MPEG2 (y4m)
        let y4mHeader = AdditionalFormats.Y4MHeader(width: 4, height: 4, fpsNum: 30, fpsDen: 1, colorspace: "420")
        let y4mFrame = Data(repeating: 0x80, count: y4mHeader.frameByteCount)
        let y4mData = AdditionalFormats.encodeY4M(header: y4mHeader, frames: [y4mFrame, y4mFrame])
        let (parsedY4M, frames) = try AdditionalFormats.parseY4M(y4mData)
        #expect(parsedY4M == y4mHeader)
        #expect(frames.count == 2)
        let y4mURL = dir.appendingPathComponent("clip.y4m")
        try y4mData.write(to: y4mURL)
        let y4mProbe = try await MediaProbe.inspect(path: y4mURL.path)
        #expect(y4mProbe.format?.format_name == "yuv4mpegpipe")
        #expect(y4mProbe.streams?.first?.width == 4)

        // Sun/NeXT AU
        let auHeader = AdditionalFormats.AUHeader(encoding: 3, sampleRate: 48_000, channels: 2)
        let auData = AdditionalFormats.encodeAU(header: auHeader, audioData: Data(repeating: 0, count: 64))
        let (parsedAU, auPayload) = try AdditionalFormats.parseAU(auData)
        #expect(parsedAU == auHeader)
        #expect(auPayload.count == 64)
        let auURL = dir.appendingPathComponent("clip.au")
        try auData.write(to: auURL)
        let auProbe = try await MediaProbe.inspect(path: auURL.path)
        #expect(auProbe.format?.format_name == "au")

        // Wave64
        let w64URL = dir.appendingPathComponent("clip.w64")
        let w64GUID: [UInt8] = [
            0x72, 0x69, 0x66, 0x66, 0x2E, 0x91, 0xCF, 0x11,
            0xA5, 0xD6, 0x28, 0xDB, 0x04, 0xC1, 0x00, 0x00,
        ]
        try Data(w64GUID + [UInt8](repeating: 0, count: 32)).write(to: w64URL)
        let w64Probe = try await MediaProbe.inspect(path: w64URL.path)
        #expect(w64Probe.format?.format_name == "w64")

        // NUT
        let nutURL = dir.appendingPathComponent("clip.nut")
        try Data("nut/multimedia container\0\0\0\0".utf8).write(to: nutURL)
        let nutProbe = try await MediaProbe.inspect(path: nutURL.path)
        #expect(nutProbe.format?.format_name == "nut")

        // Annex-B H.264
        let h264URL = dir.appendingPathComponent("stream.h264")
        let annexB = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E, 0x00, 0x00, 0x01, 0x68, 0xCE])
        try annexB.write(to: h264URL)
        let nals = AdditionalFormats.splitAnnexBNALUnits(annexB)
        #expect(nals.count == 2)
        let h264Probe = try await MediaProbe.inspect(path: h264URL.path)
        #expect(h264Probe.format?.format_name == "h264")

        // ADTS AAC (48kHz stereo LC, frame length 7)
        let adtsURL = dir.appendingPathComponent("stream.aac")
        let adts = Data([0xFF, 0xF1, 0x4C, 0x80, 0x00, 0xE0, 0xFC])
        try adts.write(to: adtsURL)
        let adtsProbe = try await MediaProbe.inspect(path: adtsURL.path)
        #expect(adtsProbe.format?.format_name == "aac")
        #expect(adtsProbe.streams?.first?.sample_rate == "48000")

        // Concat script
        let script = """
            ffconcat version 1.0
            file 'a.mp4'
            duration 2.5
            file 'b.mp4'
            inpoint 1.0
            outpoint 4.0
            """
        let entries = AdditionalFormats.parseConcatScript(script)
        #expect(entries.count == 2)
        #expect(entries[0].path == "a.mp4")
        #expect(entries[0].duration == 2.5)
        #expect(entries[1].outpoint == 4.0)

        // Hash & LRC
        #expect(AdditionalFormats.computeHash(Data("abc".utf8), algorithm: "md5").hasPrefix("MD5="))
        #expect(AdditionalFormats.computeHash(Data("abc".utf8), algorithm: "sha256").hasPrefix("SHA256="))
        let lrc = AdditionalFormats.parseLRC("[00:12.50]Hello Swift\n[01:05.00]Second line\n")
        #expect(lrc.count == 2)
        #expect(abs(lrc[0].timestampSeconds - 12.5) < 0.01)
        #expect(AdditionalFormats.serializeLRC(lrc).contains("Hello Swift"))
    }

    @Test("AdditionalCodecs MS-ADPCM, PCM U16LE, MPEG Audio, FLAC, AC-3, and Exp-Golomb")
    func additionalCodecs() throws {
        // MS-ADPCM round-trip
        let pcm: [Int16] = [0, 1000, 2000, 3000, 2500, 1500, 500, -500]
        let encoded = AdditionalCodecs.encodeMSADPCMMono(pcm)
        let decoded = try AdditionalCodecs.decodeMSADPCMMono(encoded)
        #expect(decoded.count >= pcm.count)

        // Unsigned 16-bit PCM round-trip
        let u16 = AdditionalCodecs.encodeU16LE(pcm)
        #expect(AdditionalCodecs.decodeU16LE(u16) == pcm)

        // MPEG Audio Layer 3 header (MPEG1 Layer 3, 128 kbps, 44.1kHz, stereo)
        let mp3Hdr = try AdditionalCodecs.parseMPEGAudioHeader(Data([0xFF, 0xFB, 0x90, 0x00]))
        #expect(mp3Hdr.version == 1)
        #expect(mp3Hdr.layer == 3)
        #expect(mp3Hdr.bitrateKbps == 128)
        #expect(mp3Hdr.sampleRate == 44_100)
        #expect(mp3Hdr.channels == 2)

        // FLAC STREAMINFO
        var flac = Data([0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22])
        flac.append(Data(repeating: 0, count: 10))
        // 44100 Hz (0x0AC44), 2 ch (1), 16 bps (15)
        flac.append(contentsOf: [0x0A, 0xC4, 0x42, 0xF0, 0x00, 0x00, 0x01, 0x00])
        flac.append(Data(repeating: 0, count: 16))
        let flacInfo = try AdditionalCodecs.parseFLACStreamInfo(flac)
        #expect(flacInfo.sampleRate == 44_100)
        #expect(flacInfo.channels == 2)
        #expect(flacInfo.bitsPerSample == 16)

        // AC-3 header
        let ac3 = try AdditionalCodecs.parseAC3Header(Data([0x0B, 0x77, 0x00, 0x00, 0x00, 0x40]))
        #expect(ac3.sampleRate == 48_000)
        #expect(!ac3.isEAC3)

        // Exp-Golomb
        var br = AdditionalCodecs.BitReader(data: Data([0b010_011_10]))
        #expect(br.readUE() == 1)
        #expect(br.readUE() == 2)
    }

    @Test("v0.7 video and audio filters execute cleanly")
    func v07Filters() throws {
        let vf = try VideoFilter.parseChain(
            "colorbalance=rs=0.1:gs=-0.05:bs=0.05,colorlevels=rimin=0.05:rimax=0.95,histeq,avgblur=sizeX=1,extractplanes=y,fillborders=left=1:right=1:top=1:bottom=1,deband=thr=0.05,shuffleplanes=0:1:2:3"
        )
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 16 && dims.1 == 16)

        let af = try AudioFilter.parseChain(
            "pan=stereo|c0=c0|c1=c1,tremolo=f=5:d=0.5,extrastereo=m=1.5,crossfeed=strength=0.2,acrusher=bits=8,agate=threshold=0.05:ratio=2,asubboost=dry=1:wet=0.5"
        )
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.25, count: 4096)
        dsp.process(&samples)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)
    }

    @Test("AdditionalProtocols data:, subfile:, concat:, and RTMP framing")
    func additionalProtocols() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v07-proto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // data: URI
        let (mime, payload) = try AdditionalProtocols.decodeDataURI("data:text/plain;base64,SGVsbG8=")
        #expect(mime == "text/plain")
        #expect(String(decoding: payload, as: UTF8.self) == "Hello")

        // subfile: & concat:
        let f1 = dir.appendingPathComponent("f1.bin")
        let f2 = dir.appendingPathComponent("f2.bin")
        try Data("ABCDEF".utf8).write(to: f1)
        try Data("1234".utf8).write(to: f2)
        let slice = try AdditionalProtocols.readSubfile(path: f1.path, start: 2, end: 5)
        #expect(String(decoding: slice, as: UTF8.self) == "CDE")
        let joined = try AdditionalProtocols.readConcatProtocol("concat:\(f1.path)|\(f2.path)")
        #expect(String(decoding: joined, as: UTF8.self) == "ABCDEF1234")

        // RTMP
        let c0c1 = AdditionalProtocols.buildRTMPC0C1(timestamp: 100)
        #expect(c0c1.count == 1537)
        #expect(c0c1[0] == 0x03)
        let hdr = AdditionalProtocols.encodeRTMPChunkBasicHeader(fmt: 0, chunkStreamID: 3)
        #expect(hdr == Data([0x03]))
    }
}
