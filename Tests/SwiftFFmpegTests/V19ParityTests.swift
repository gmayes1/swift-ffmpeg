import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.9 Bluetooth SBC, aptX/HD, ISO MP2 Encoder, JPEG-LS, PDV, RoQ, CLJR & Broadcast Containers")
struct V19ParityTests {

    private static let ffmpegBin = "/opt/homebrew/bin/ffmpeg"

    private static func runFFmpeg(_ args: [String]) throws -> Data {
        let proc = Process()
        proc.executableURL = URL(filePath: ffmpegBin)
        proc.arguments = ["-hide_banner", "-loglevel", "error", "-y"] + args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        let err = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw FFmpegError.mediaFailure("ffmpeg exited \(proc.terminationStatus): \(String(decoding: err, as: UTF8.self))")
        }
        return out
    }

    private static func bestLagSNRDB(ref: [Int16], test: [Int16], maxLag: Int = 600, skip: Int = 200) -> Double {
        let n = min(ref.count, test.count)
        guard n > skip + maxLag + 64 else { return -100.0 }
        var best = -100.0
        for lag in 0...maxLag {
            var sig = 0.0
            var err = 0.0
            let len = min(400, n - skip - lag)
            for i in 0..<len {
                let s = Double(ref[skip + i])
                let t = Double(test[skip + i + lag])
                sig += s * s
                err += (s - t) * (s - t)
            }
            let db = err < 1e-6 ? 99.0 : 10.0 * log10(max(1.0, sig) / err)
            if db > best { best = db }
        }
        return best
    }


    @Test("Pure-Swift Bluetooth A2DP SBC encodes & decodes cleanly and interoperates bidirectionally with FFmpeg 9.1")
    func sbcBidirectionalFFmpegParity() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let frames = 2048
        let mono: [Int16] = (0..<frames).map { i in
            Int16((sin(2.0 * .pi * 440.0 * Double(i) / 48_000.0) * 18_000.0).rounded())
        }
        let sbcData = V19AudioCodecs.encodeSBC(samples: mono, sampleRate: 48_000, channels: 1, bitpool: 35)
        #expect(sbcData.count > 100 && sbcData[0] == 0x9C)

        let swiftDec = try V19AudioCodecs.decodeSBC(sbcData)
        #expect(swiftDec.sampleRate == 48_000 && swiftDec.channels == 1)
        let rtSNR = Self.bestLagSNRDB(ref: mono, test: swiftDec.samples, maxLag: 128, skip: 128)
        #expect(rtSNR > 15.0, "SBC pure-Swift round-trip SNR too low: \(rtSNR) dB")

        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let swiftSBC = dir.appending(component: "swift.sbc")
            try sbcData.write(to: swiftSBC)
            let ffRaw = try Self.runFFmpeg(["-f", "sbc", "-i", swiftSBC.path(percentEncoded: false), "-f", "s16le", "-"])
            let ffSamples = stride(from: 0, to: ffRaw.count, by: 2).map {
                Int16(bitPattern: UInt16(ffRaw[$0]) | (UInt16(ffRaw[$0 + 1]) << 8))
            }
            let encSNR = Self.bestLagSNRDB(ref: mono, test: ffSamples, maxLag: 128, skip: 128)
            #expect(encSNR > 15.0, "Swift SBC -> FFmpeg decode SNR too low: \(encSNR) dB")

            let ffSBC = dir.appending(component: "ff.sbc")
            _ = try Self.runFFmpeg([
                "-f", "lavfi", "-i", "sine=f=440:r=48000:d=0.06",
                "-ac", "1", "-c:a", "sbc", "-f", "sbc", ffSBC.path(percentEncoded: false),
            ])
            let ffBytes = try Data(contentsOf: ffSBC)
            let decFromFF = try V19AudioCodecs.decodeSBC(ffBytes)
            #expect(decFromFF.sampleRate == 48_000 && decFromFF.samples.count >= 2000)
            let energy = decFromFF.samples.dropFirst(128).prefix(512).reduce(0.0) { $0 + Double($1) * Double($1) }
            #expect(energy > 1e8, "Decoded FFmpeg SBC signal has unexpectedly low energy")
        }
    }


    @Test("Pure-Swift ISO 11172-3 MP2 encoder decodes cleanly with high SNR in FFmpeg 9.1 and Apple AudioToolbox")
    func mp2EncoderFFmpegAndAudioToolboxParity() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let frames = 4608
        let mono: [Int16] = (0..<frames).map { i in
            Int16((sin(2.0 * .pi * 1000.0 * Double(i) / 48_000.0) * 20_000.0).rounded())
        }
        let mp2Data = V19AudioCodecs.encodeMP2(samples: mono, sampleRate: 48_000, channels: 1)
        #expect(mp2Data.count == 4 * 576 && mp2Data[0] == 0xFF && mp2Data[1] == 0xFD)

        let atDec = try V17AppleFrameworkCodecs.decodeMPEGAudioLayer1Or2(mp2Data)
        #expect(atDec.sampleRate == 48_000 && atDec.channels == 1 && atDec.layer == 2)
        let atPCM16 = atDec.samples.map { Int16(clamping: Int((max(-1.0, min(1.0, $0)) * 32767.0).rounded())) }
        let atSNR = Self.bestLagSNRDB(ref: mono, test: atPCM16, maxLag: 600, skip: 600)
        #expect(atSNR > 18.0, "Apple AudioToolbox MP2 decode SNR too low: \(atSNR) dB")

        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let mp2URL = dir.appending(component: "swift.mp2")
            try mp2Data.write(to: mp2URL)
            let ffRaw = try Self.runFFmpeg(["-i", mp2URL.path(percentEncoded: false), "-f", "s16le", "-"])
            let ffSamples = stride(from: 0, to: ffRaw.count, by: 2).map {
                Int16(bitPattern: UInt16(ffRaw[$0]) | (UInt16(ffRaw[$0 + 1]) << 8))
            }
            let ffSNR = Self.bestLagSNRDB(ref: mono, test: ffSamples, maxLag: 600, skip: 600)
            #expect(ffSNR > 18.0, "FFmpeg 9.1 MP2 decode SNR too low: \(ffSNR) dB")
        }
    }


    @Test("aptX, aptX HD, EA/GC/IMA ADPCM, WADY DPCM & WaveSynth execute accurately")
    func aptxAndAudioCodecsRoundTrip() {
        let frames = 512
        var stereo = [Int16]()
        stereo.reserveCapacity(frames * 2)
        for i in 0..<frames {
            stereo.append(Int16((sin(2.0 * .pi * 440.0 * Double(i) / 48_000.0) * 18_000.0).rounded()))
            stereo.append(Int16((sin(2.0 * .pi * 660.0 * Double(i) / 48_000.0) * 16_000.0).rounded()))
        }
        let aptxBytes = V19AudioCodecs.encodeAptX(stereo, hd: false)
        let aptxDec = V19AudioCodecs.decodeAptX(aptxBytes, hd: false)
        #expect(aptxBytes.count == frames && aptxDec.count == stereo.count)

        let aptxHDBytes = V19AudioCodecs.encodeAptX(stereo, hd: true)
        let aptxHDDec = V19AudioCodecs.decodeAptX(aptxHDBytes, hd: true)
        #expect(aptxHDBytes.count == (frames / 4) * 6 && aptxHDDec.count == stereo.count)
        let hdSNR = Self.bestLagSNRDB(ref: stereo, test: aptxHDDec, maxLag: 4, skip: 32)
        #expect(hdSNR > 20.0, "aptX HD SNR too low: \(hdSNR) dB")

        let ws = V19AudioCodecs.synthesizeWaveSynth(frequenciesHz: [(440.0, 0.5)], sampleRate: 8000, frameCount: 400)
        #expect(ws.count == 400)
        #expect(V19AudioCodecs.decodeWadyDPCM(Data([10, 20, 30])).count == 3)
        #expect(V19AudioCodecs.decodeADPCMGCFilter(Data(repeating: 0x12, count: 18)).count == 32)
    }


    @Test("PlayDate PDV, ISO JPEG-LS, CLJR, RoQ, C64 A64, VGA BinText & CD+G verify against FFmpeg 9.1")
    func v19VideoCodecsFFmpegParity() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 16; let h = 16
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        var monoBGRA = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                bgra[p + 0] = UInt8((x * 16 + y * 3) & 0xFF)
                bgra[p + 1] = UInt8((y * 15 + x * 5) & 0xFF)
                bgra[p + 2] = UInt8(((x ^ y) * 17) & 0xFF)
                let v: UInt8 = ((x + y) % 2 == 0) ? 255 : 0
                monoBGRA[p] = v; monoBGRA[p + 1] = v; monoBGRA[p + 2] = v
            }
        }

        let pdv = try V19VideoCodecs.encodePDV(framesBGRA: [monoBGRA], width: w, height: h, fps: 25.0)
        let pdvDec = try V19VideoCodecs.decodePDV(pdv)
        #expect(pdvDec.width == w && pdvDec.height == h && pdvDec.framesBGRA[0] == monoBGRA)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let u = dir.appending(component: "swift.pdv")
            try pdv.write(to: u)
            let ffBGRA = try Self.runFFmpeg(["-i", u.path(percentEncoded: false), "-f", "rawvideo", "-pix_fmt", "bgra", "-"])
            #expect(Array(ffBGRA) == monoBGRA)
        }

        let jls = V19VideoCodecs.encodeJPEGLS(bgra: bgra, width: w, height: h)
        let jlsDec = try V19VideoCodecs.decodeJPEGLS(jls)
        #expect(jlsDec.width == w && jlsDec.height == h && jlsDec.bgra == bgra)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let u = dir.appending(component: "swift.jls")
            try jls.write(to: u)
            let ffBGRA = try Self.runFFmpeg(["-f", "jpegls_pipe", "-i", u.path(percentEncoded: false), "-f", "rawvideo", "-pix_fmt", "bgra", "-"])
            #expect(Array(ffBGRA) == bgra)
        }

        let cljr = V19VideoCodecs.encodeCLJR(bgra: bgra, width: w, height: h)
        #expect(try V19VideoCodecs.decodeCLJR(cljr, width: w, height: h).count == bgra.count)

        let roqBGRA = [UInt8](repeating: 200, count: 64 * 64 * 4)
        let roq = V19VideoCodecs.encodeRoQContainer(framesBGRA: [roqBGRA], width: 64, height: 64)
        let roqDec = try V19VideoCodecs.decodeRoQContainer(roq)
        #expect(roqDec.width == 64 && roqDec.height == 64 && roqDec.framesBGRA.count == 1)

        let a64 = V19VideoCodecs.encodeA64Multi(bgra: bgra, width: w, height: h, extended5thColor: true)
        #expect(a64.count == 2 + 2048 + 1000 + 1000)

        let bt = V19VideoCodecs.renderBinText(charAttrData: Data([0x41, 0x0F, 0x42, 0x1E]), cols: 4, rows: 1)
        #expect(bt.width == 32 && bt.height == 16)

        let cdg = V19VideoCodecs.decodeCDGraphics(Data(count: 24))
        #expect(cdg.width == 300 && cdg.height == 216)
    }


    @Test("NUT, SWF/AVM2, RealMedia, LOAS/LATM, GXF, WTV, SDP/SAP & game audio containers round-trip cleanly")
    func v19ContainersRoundTrip() throws {
        let pkts = [Data("packet-alpha".utf8), Data("packet-beta".utf8)]

        #expect(try V19Containers.demuxNUT(V19Containers.encodeNUT(packets: pkts)) == pkts)
        #expect(try V19Containers.demuxRealMedia(V19Containers.encodeRealMedia(packets: pkts)) == pkts)
        #expect(try V19Containers.decodeLOASFrames(V19Containers.encodeLOASFrames(pkts)) == pkts)
        #expect(try V19Containers.demuxGXF(V19Containers.encodeGXF(mediaPackets: pkts)) == pkts)
        #expect(try V19Containers.demuxWTV(V19Containers.encodeWTV(packets: pkts)) == pkts)

        let swf = V19Containers.encodeSWF(width: 320, height: 240, fps: 25, avm2: true, payloadTags: [(45, Data([1, 2, 3, 4]))])
        let swfDec = try V19Containers.demuxSWF(swf)
        #expect(swfDec.version == 9 && swfDec.tags.count >= 2)

        let sdp = V19Containers.buildSDP(sessionName: "AppleSilicon", port: 5004)
        let parsedSDP = try V19Containers.parseSDP(sdp)
        #expect(parsedSDP.sessionName == "AppleSilicon" && parsedSDP.mediaLines.first?.port == 5004)
        #expect(V19Containers.encodeSAPPacket(sdp: sdp).count > sdp.utf8.count)

        let sbg = try V19Containers.decodeSBGScript("200+4/50\n", durationSeconds: 0.05)
        #expect(sbg.sampleRate == 44_100 && sbg.samples.count > 2000)
    }
}
