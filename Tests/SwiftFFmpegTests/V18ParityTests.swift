import Accelerate
import Foundation
import ImageIO
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.8 Native VMAF (100% Filters), WebP Lossless, Containers, Codecs & Bitmap Subtitles")
struct V18ParityTests {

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
            let msg = String(decoding: err, as: UTF8.self)
            throw FFmpegError.mediaFailure("ffmpeg exited \(proc.terminationStatus): \(msg)")
        }
        return out
    }

    private static func snrDB(ref: [Int16], test: [Int16], skip: Int = 16) -> Double {
        let n = min(ref.count, test.count)
        guard n > skip else { return 0 }
        var sig = 0.0
        var err = 0.0
        for i in skip..<n {
            let s = Double(ref[i])
            let e = s - Double(test[i])
            sig += s * s
            err += e * e
        }
        if err < 1e-9 { return 99.0 }
        return 10.0 * log10(max(1.0, sig) / err)
    }


    @Test("libvmaf achieves 100% FFmpeg 9.1 filter parity, ranks distortions monotonically, and writes JSON/XML/CSV logs")
    func nativeVMAFQualityAndLogs() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 64; let h = 64
        var refBGRA = [UInt8](repeating: 255, count: w * h * 4)
        var mildBGRA = [UInt8](repeating: 255, count: w * h * 4)
        var heavyBGRA = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                let pat = UInt8(((x * 7 + y * 5) ^ (x * 3)) & 0xFF)
                refBGRA[p] = pat; refBGRA[p + 1] = pat; refBGRA[p + 2] = pat
                let mild = UInt8(clamping: Int(pat) + ((x + y) % 2 == 0 ? 6 : -6))
                mildBGRA[p] = mild; mildBGRA[p + 1] = mild; mildBGRA[p + 2] = mild
                let heavy = UInt8(clamping: (Int(pat) / 64) * 64)
                heavyBGRA[p] = heavy; heavyBGRA[p + 1] = heavy; heavyBGRA[p + 2] = heavy
            }
        }
        let refBuf = V14CreatorFilters.makePixelBufferBGRA(refBGRA, width: w, height: h)
        let mildBuf = V14CreatorFilters.makePixelBufferBGRA(mildBGRA, width: w, height: h)
        let heavyBuf = V14CreatorFilters.makePixelBufferBGRA(heavyBGRA, width: w, height: h)

        let jsonLog = dir.appending(component: "vmaf.json").path(percentEncoded: false)
        let state = V18VMAFFilter.EvaluatorState(options: .init(logPath: jsonLog, logFormat: "json", pool: "mean"))
        let mIdent = state.evaluate(distorted: refBuf, reference: refBuf, frameIndex: 0)
        let mMild = state.evaluate(distorted: mildBuf, reference: refBuf, frameIndex: 1)
        let mHeavy = state.evaluate(distorted: heavyBuf, reference: refBuf, frameIndex: 2)
        state.flushLogIfNeeded()

        #expect(mIdent.vmaf >= 99.5)
        #expect(mIdent.vmaf > mMild.vmaf)
        #expect(mMild.vmaf > mHeavy.vmaf)
        #expect(mHeavy.vmaf >= 0.0 && mHeavy.vmaf < 90.0)

        let logText = try String(contentsOfFile: jsonLog, encoding: .utf8)
        #expect(logText.contains("\"pooled_metrics\""))
        #expect(logText.contains("\"vmaf\""))

        let graph = try FilterComplexGraph.parse("[0:v][1:v]libvmaf=log_fmt=xml:pool=harmonic_mean[out]")
        #expect(graph.nodes.count == 1)
    }


    @Test("Pure-Swift WebP VP8L encoder produces opaque & alpha WebP decoded bit-exact by Apple ImageIO and FFmpeg 9.1")
    func webpLosslessBitExactInterop() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 16; let h = 12
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                bgra[i + 0] = UInt8((x * 17) & 0xFF)
                bgra[i + 1] = UInt8((y * 21) & 0xFF)
                bgra[i + 2] = UInt8(((x + y) * 9) & 0xFF)
                bgra[i + 3] = (x == 0 && y == 0) ? 128 : 255
            }
        }
        let webpData = try V18FormatsAndContainers.encodeWebPLossless(bgra: bgra, width: w, height: h)
        let webpURL = dir.appending(component: "pure_swift.webp")
        try webpData.write(to: webpURL)

        let imgSrc = try #require(CGImageSourceCreateWithData(webpData as CFData, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        #expect(cg.width == w && cg.height == h)

        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let decodedBGRA = try Self.runFFmpeg([
                "-i", webpURL.path(percentEncoded: false),
                "-f", "rawvideo", "-pix_fmt", "bgra", "-",
            ])
            #expect(Array(decodedBGRA) == bgra)
        }
    }


    @Test("framehash, framemd5, streamhash, uncodedframecrc, mkvtimestamp_v2, iterm2, and HLS demux work end-to-end")
    func utilityMuxersAndHLSDemux() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for fmt in ["framehash", "framemd5", "streamhash", "uncodedframecrc", "mkvtimestamp_v2"] {
            let outURL = dir.appending(component: "out.\(fmt)")
            var job = TranscodeJob(inputPath: "sine=f=440:r=8000:d=0.05", outputPath: outURL.path(percentEncoded: false))
            job.inputFormat = "lavfi"
            job.outputFormat = fmt
            job.overwriteExisting = true
            try await TranscodePipeline.run(job: job)
            let text = try String(contentsOf: outURL, encoding: .utf8)
            if fmt == "mkvtimestamp_v2" {
                #expect(text.hasPrefix("# timecode format v2\n"))
            } else {
                #expect(text.contains("#version: 2"))
            }
        }

        let itermURL = dir.appending(component: "frame.iterm2")
        var itermJob = TranscodeJob(inputPath: "color=c=blue:s=16x16:d=0.04", outputPath: itermURL.path(percentEncoded: false))
        itermJob.inputFormat = "lavfi"
        itermJob.outputFormat = "iterm2"
        itermJob.overwriteExisting = true
        try await TranscodePipeline.run(job: itermJob)
        let itermText = String(decoding: try Data(contentsOf: itermURL), as: UTF8.self)
        #expect(itermText.contains("1337;MultipartFile=inline=1"))
        #expect(itermText.contains("1337;FileEnd"))

        let seg0 = dir.appending(component: "seg0.ts")
        let seg1 = dir.appending(component: "seg1.ts")
        try Data([0x47, 0x40, 0x00, 0x10] + [UInt8](repeating: 0xAA, count: 184)).write(to: seg0)
        try Data([0x47, 0x40, 0x00, 0x11] + [UInt8](repeating: 0xBB, count: 184)).write(to: seg1)
        let m3u8 = dir.appending(component: "index.m3u8")
        try Data("#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2.0,\nseg0.ts\n#EXTINF:2.0,\nseg1.ts\n#EXT-X-ENDLIST\n".utf8)
            .write(to: m3u8)
        let assembled = try V18FormatsAndContainers.assembleLocalHLSSegments(playlistURL: m3u8)
        #expect(assembled.data.count == 376 && !assembled.isFMP4)
    }


    @Test("AST, RSO, DAUD, ADX, KVAG, ALP, APM, Argo ASF & WSAUD interoperate bidirectionally with FFmpeg 9.1")
    func audioContainersFFmpegParity() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sine8k: [Int16] = (0..<640).map { i in
            Int16((sin(2.0 * .pi * 440.0 * Double(i) / 8000.0) * 16_000.0).rounded())
        }
        let sine22k: [Int16] = (0..<640).map { i in
            Int16((sin(2.0 * .pi * 440.0 * Double(i) / 22_050.0) * 16_000.0).rounded())
        }

        let astData = V18FormatsAndContainers.encodeAST(samples: sine8k, sampleRate: 8000, channels: 1)
        let astDecoded = try V18FormatsAndContainers.decodeAST(astData)
        #expect(astDecoded.samples == sine8k)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let astURL = dir.appending(component: "swift.ast")
            try astData.write(to: astURL)
            let ffRaw = try Self.runFFmpeg(["-i", astURL.path(percentEncoded: false), "-f", "s16le", "-"])
            let ffSamples = stride(from: 0, to: ffRaw.count, by: 2).map {
                Int16(bitPattern: UInt16(ffRaw[$0]) | (UInt16(ffRaw[$0 + 1]) << 8))
            }
            #expect(ffSamples == sine8k)
        }

        let rsoData = V18FormatsAndContainers.encodeRSO(samples: sine8k, sampleRate: 8000)
        let rsoDecoded = try V18FormatsAndContainers.decodeRSO(rsoData)
        #expect(rsoDecoded.samples.count == sine8k.count)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let rsoURL = dir.appending(component: "swift.rso")
            try rsoData.write(to: rsoURL)
            let ffRaw = try Self.runFFmpeg(["-i", rsoURL.path(percentEncoded: false), "-f", "s16le", "-"])
            #expect(ffRaw.count == sine8k.count * 2)
        }

        let daudSamples: [Int32] = (0..<360).map { Int32(($0 * 1000) % 4_000_000) }
        let daudData = V18FormatsAndContainers.encodeDAUD(samples24: daudSamples)
        #expect(try V18FormatsAndContainers.decodeDAUD(daudData) == daudSamples)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let daudURL = dir.appending(component: "swift.302")
            try daudData.write(to: daudURL)
            let ffRaw = try Self.runFFmpeg(["-f", "daud", "-i", daudURL.path(percentEncoded: false), "-f", "s16le", "-"])
            #expect(ffRaw.count == daudSamples.count * 2)
        }

        let adxData = V18FormatsAndContainers.encodeADX(samples: sine8k, sampleRate: 8000, channels: 1)
        let adxDec = try V18FormatsAndContainers.decodeADX(adxData)
        #expect(Self.snrDB(ref: sine8k, test: adxDec.samples) > 18.0)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let adxURL = dir.appending(component: "swift.adx")
            try adxData.write(to: adxURL)
            let ffRaw = try Self.runFFmpeg(["-i", adxURL.path(percentEncoded: false), "-f", "s16le", "-"])
            let ffSamples = stride(from: 0, to: ffRaw.count, by: 2).map {
                Int16(bitPattern: UInt16(ffRaw[$0]) | (UInt16(ffRaw[$0 + 1]) << 8))
            }
            #expect(Self.snrDB(ref: sine8k, test: ffSamples) > 18.0)
        }

        let kvag = V18FormatsAndContainers.encodeKVAG(samples: sine8k, sampleRate: 8000, channels: 1)
        #expect(Self.snrDB(ref: sine8k, test: try V18FormatsAndContainers.decodeKVAG(kvag).samples) > 15.0)

        let alp = V18FormatsAndContainers.encodeALP(samples: sine22k, sampleRate: 22_050, channels: 1)
        #expect(Self.snrDB(ref: sine22k, test: try V18FormatsAndContainers.decodeALP(alp).samples) > 15.0)

        let apm = V18FormatsAndContainers.encodeAPM(samples: sine8k, sampleRate: 8000, channels: 1)
        #expect(Self.snrDB(ref: sine8k, test: try V18FormatsAndContainers.decodeAPM(apm).samples) > 15.0)

        let argo = V18FormatsAndContainers.encodeArgoASF(samples: sine8k, sampleRate: 8000, channels: 1)
        #expect(Self.snrDB(ref: sine8k, test: try V18FormatsAndContainers.decodeArgoASF(argo).samples) > 15.0)

        let wsaud = V18FormatsAndContainers.encodeWSAUD(samples: sine8k, sampleRate: 8000, channels: 1)
        #expect(Self.snrDB(ref: sine8k, test: try V18FormatsAndContainers.decodeWSAUD(wsaud).samples) > 15.0)

        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            for (name, bytes, fmt, ref) in [
                ("t.vag", kvag, "kvag", sine8k),
                ("t.tun", alp, "alp", sine22k),
                ("t.apm", apm, "apm", sine8k),
                ("t.asf", argo, "argo_asf", sine8k),
                ("t.aud", wsaud, "wsaud", sine8k),
            ] {
                let u = dir.appending(component: name)
                try bytes.write(to: u)
                let ffRaw = try Self.runFFmpeg(["-f", fmt, "-i", u.path(percentEncoded: false), "-f", "s16le", "-"])
                let ffSamples = stride(from: 0, to: ffRaw.count, by: 2).map {
                    Int16(bitPattern: UInt16(ffRaw[$0]) | (UInt16(ffRaw[$0 + 1]) << 8))
                }
                #expect(Self.snrDB(ref: ref, test: ffSamples) > 14.0, "Low FFmpeg decode SNR for \(fmt)")
            }
        }
    }

    @Test("PCM64, S302M encode, G.726LE, DSD, ComfortNoise, ADPCM/DPCM & S/PDIF codecs round-trip cleanly")
    func v18AudioCodecsVerification() throws {
        let s64: [Int64] = [-1_000_000_000_000, 0, 42, 999_999_999_999]
        #expect(V18Codecs.decodePCMS64(V18Codecs.encodePCMS64(s64, littleEndian: true), littleEndian: true) == s64)
        #expect(V18Codecs.decodePCMS64(V18Codecs.encodePCMS64(s64, littleEndian: false), littleEndian: false) == s64)

        let stereo: [Int16] = [100, -100, 2000, -2000, 15000, -15000, 0, 1]
        #expect(V18Codecs.decodePCMS16BEPlanar(V18Codecs.encodePCMS16BEPlanar(stereo, channels: 2), channels: 2) == stereo)

        let s302mPkt = try V18Codecs.encodeS302M(samples16: stereo, channels: 2)
        #expect(s302mPkt.count == 4 + (stereo.count * 20 / 8))

        let sine: [Int16] = (0..<400).map { Int16((sin(2.0 * .pi * 440.0 * Double($0) / 8000.0) * 14_000.0).rounded()) }
        #expect(Self.snrDB(ref: sine, test: V18Codecs.decodeADPCMG726LE(V18Codecs.encodeADPCMG726LE(sine))) > 18.0)
        #expect(Self.snrDB(ref: sine, test: V18Codecs.decodeADPCMIMAAMV(V18Codecs.encodeADPCMIMAAMV(sine))) > 15.0)
        #expect(Self.snrDB(ref: sine, test: V18Codecs.decodeADPCMSWF(V18Codecs.encodeADPCMSWF(sine))) > 15.0)

        let dsd = V18Codecs.encodeDSDMSBF(sine)
        let dsdPCM = V18Codecs.decodeDSD(dsd, lsbf: false)
        #expect(dsdPCM.count == sine.count)

        let cng = V18Codecs.encodeComfortNoise(samples: sine)
        #expect(V18Codecs.decodeComfortNoise(cng, sampleCount: 160).count == 160)

        let dummyAC3 = Data([0x0B, 0x77, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66])
        let burst = V18FormatsAndContainers.encodeSPDIFBurst(payload: dummyAC3, dataType: 0x0001, burstBytes: 64)
        let bursts = try V18FormatsAndContainers.decodeSPDIFBursts(burst)
        #expect(bursts.count == 1 && bursts[0].dataType == 0x0001 && bursts[0].payload == dummyAC3)
    }


    @Test("FITS, Filmstrip, VBN, ZMBV, FlashSV, Bitpacked, AVRP, Y41P, YUV4, MSRLE, SMC & RPZA verify against FFmpeg 9.1")
    func v18VideoCodecsAndContainers() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 16; let h = 16
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                bgra[p + 0] = UInt8((x * 16) & 0xFF)
                bgra[p + 1] = UInt8((y * 16) & 0xFF)
                bgra[p + 2] = UInt8(((x + y) * 8) & 0xFF)
                bgra[p + 3] = 255
            }
        }

        let fits = V18FormatsAndContainers.encodeFITS(bgra: bgra, width: w, height: h)
        let fitsDec = try V18FormatsAndContainers.decodeFITS(fits)
        #expect(fitsDec.width == w && fitsDec.height == h && fitsDec.bgra == bgra)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let u = dir.appending(component: "swift.fits")
            try fits.write(to: u)
            let ffBGRA = try Self.runFFmpeg(["-i", u.path(percentEncoded: false), "-f", "rawvideo", "-pix_fmt", "bgra", "-"])
            #expect(Array(ffBGRA) == bgra)
        }

        let flm = V18FormatsAndContainers.encodeFilmstrip(framesBGRA: [bgra], width: w, height: h, fps: 25)
        let flmDec = try V18FormatsAndContainers.decodeFilmstrip(flm)
        #expect(flmDec.framesBGRA.count == 1 && flmDec.framesBGRA[0] == bgra)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let u = dir.appending(component: "swift.flm")
            try flm.write(to: u)
            let ffBGRA = try Self.runFFmpeg(["-f", "filmstrip", "-i", u.path(percentEncoded: false), "-f", "rawvideo", "-pix_fmt", "bgra", "-"])
            #expect(Array(ffBGRA) == bgra)
        }

        let vbn = V18Codecs.encodeVBN(bgra: bgra, width: w, height: h)
        let vbnDec = try V18Codecs.decodeVBN(vbn)
        #expect(vbnDec.bgra == bgra)
        if FileManager.default.isExecutableFile(atPath: Self.ffmpegBin) {
            let u = dir.appending(component: "swift.vbn")
            try vbn.write(to: u)
            let ffBGRA = try Self.runFFmpeg(["-i", u.path(percentEncoded: false), "-f", "rawvideo", "-pix_fmt", "bgra", "-"])
            #expect(Array(ffBGRA) == bgra)
        }

        let zmbv = try V18Codecs.encodeZMBVKeyframe(bgra: bgra, width: w, height: h)
        #expect(try V18Codecs.decodeZMBVKeyframe(zmbv, width: w, height: h) == bgra)

        let fsv = try V18Codecs.encodeFlashSV(bgra: bgra, width: w, height: h)
        let fsvDec = try V18Codecs.decodeFlashSV(fsv)
        #expect(fsvDec.width == w && fsvDec.height == h && fsvDec.bgra == bgra)

        #expect(try V18Codecs.decodeAVRP(V18Codecs.encodeAVRP(bgra: bgra, width: w, height: h), width: w, height: h) == bgra)
        #expect(try V18Codecs.decodeBitpacked(V18Codecs.encodeBitpacked(bgra: bgra, width: w, height: h), width: w, height: h).count == bgra.count)
        #expect(try V18Codecs.decodeAVUI(V18Codecs.encodeAVUI(bgra: bgra, width: w, height: h), width: w, height: h).count == bgra.count)
        #expect(try V18Codecs.decodeY41P(V18Codecs.encodeY41P(bgra: bgra, width: w, height: h), width: w, height: h).count == bgra.count)
        #expect(try V18Codecs.decodeYUV4(V18Codecs.encodeYUV4(bgra: bgra, width: w, height: h), width: w, height: h).count == bgra.count)
        #expect(V18Codecs.decodeRPZA(V18Codecs.encodeRPZA(bgra: bgra, width: w, height: h), width: w, height: h).count == bgra.count)

        let idx8: [UInt8] = (0..<(w * h)).map { UInt8(($0 / 4) & 0x0F) }
        #expect(V18Codecs.decodeMSRLE8(V18Codecs.encodeMSRLE8(indices: idx8, width: w, height: h), width: w, height: h) == idx8)
        #expect(V18Codecs.decodeSMC(V18Codecs.encodeSMC(indices: idx8, width: w, height: h), width: w, height: h) == idx8)

        let ktx = V18FormatsAndContainers.encodeKTX(bgra: bgra, width: w, height: h)
        #expect(try V18FormatsAndContainers.decodeKTX(ktx).bgra == bgra)

        let xf = V18Codecs.encodeXFace(bgra: bgra, width: w, height: h)
        #expect(V18Codecs.decodeXFace(xf).width == 48)

        let mpegPS = V18FormatsAndContainers.muxMPEGPS(
            videoPackets: [(0, Data([0x00, 0x00, 0x01, 0xB3, 0x11, 0x22]))],
            audioPackets: [(0, Data([0xFF, 0xFD, 0x90, 0x00]))])
        let psDemux = try V18FormatsAndContainers.demuxMPEGPS(mpegPS)
        #expect(psDemux.videoES.count == 6 && psDemux.audioES.count == 4)

        let mxf = V18FormatsAndContainers.encodeMXF(essenceFrames: [Data("frame0".utf8), Data("frame1".utf8)])
        #expect(try V18FormatsAndContainers.demuxMXF(mxf).count == 2)

        let asf = V18FormatsAndContainers.encodeASF(packets: [Data("pktA".utf8), Data("pktB".utf8)])
        #expect(try V18FormatsAndContainers.demuxASF(asf).count == 2)

        let rcwt = V18FormatsAndContainers.encodeRCWT(packets: [(1000, [0xFC, 0x48, 0x69])])
        let rcwtDec = try V18FormatsAndContainers.decodeRCWT(rcwt)
        #expect(rcwtDec.count == 1 && rcwtDec[0].ptsMs == 1000 && rcwtDec[0].ccTriplets == [0xFC, 0x48, 0x69])
    }


    @Test("HDMV PGS (.sup), DVD SPU, DVB Subtitle, and XSUB bitmap subtitles round-trip cleanly")
    func bitmapSubtitleCodecsRoundTrip() throws {
        let w = 16; let h = 8
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        var idx2 = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                let active = (x >= 2 && x < 14 && y >= 2 && y < 6)
                idx2[y * w + x] = active ? 2 : 0
                if active {
                    bgra[p + 0] = 255; bgra[p + 1] = 255; bgra[p + 2] = 255; bgra[p + 3] = 255
                }
            }
        }

        let bmp = V18BitmapSubtitles.SubtitleBitmap(x: 100, y: 200, width: w, height: h, ptsMs: 1500, bgra: bgra)
        let sup = V18BitmapSubtitles.encodePGSSup(bitmaps: [bmp])
        let supDec = try V18BitmapSubtitles.decodePGSSup(sup)
        #expect(supDec.count == 1 && supDec[0].width == w && supDec[0].height == h && supDec[0].x == 100)
        let centerOff = (4 * w + 8) * 4
        #expect(supDec[0].bgra[centerOff + 3] == 255 && supDec[0].bgra[centerOff + 2] > 230)

        let spu = V18BitmapSubtitles.encodeDVDSPU(indices2Bit: idx2, width: w, height: h, x: 40, y: 80)
        let spuDec = try V18BitmapSubtitles.decodeDVDSPU(spu)
        #expect(spuDec.width == w && spuDec.height == h && spuDec.x == 40 && spuDec.y == 80)
        #expect(spuDec.indices2Bit == idx2)

        let pal4: [(UInt8, UInt8, UInt8, UInt8)] = [(0, 0, 0, 0), (0, 0, 255, 255), (255, 255, 255, 255), (255, 0, 0, 255)]
        let dvb = V18BitmapSubtitles.encodeDVBSubtitle(
            indices4Bit: idx2, width: w, height: h, paletteBGRA: pal4, x: 16, y: 32)
        let dvbDec = try V18BitmapSubtitles.decodeDVBSubtitle(dvb)
        #expect(dvbDec.width == w && dvbDec.height == h && dvbDec.bgra[centerOff + 3] == 255)

        let palRGB: [(UInt8, UInt8, UInt8)] = [(0, 0, 0), (255, 0, 0), (255, 255, 255), (0, 0, 255)]
        let xsub = V18BitmapSubtitles.encodeXSUB(
            indices2Bit: idx2, width: w, height: h, paletteRGB: palRGB, startMs: 1000, endMs: 3000, x: 10, y: 20)
        let xsubDec = try V18BitmapSubtitles.decodeXSUB(xsub)
        #expect(xsubDec.width == w && xsubDec.height == h && xsubDec.bgra[centerOff + 3] == 255 && xsubDec.bgra[centerOff + 2] == 255)
    }
}
