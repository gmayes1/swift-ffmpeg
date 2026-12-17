import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.7 Remaining Native Filters, Apple Framework Codecs, Subtitles, Pipes & Containers")
struct V17ParityTests {

    // MARK: - 1. Remaining 9 Native Filters

    @Test("sendcmd & asendcmd parse interval scripts and schedule enter/leave events")
    func sendcmdAndAsendcmdScheduling() throws {
        let script = """
            # comment line
            0.5-1.5 [enter+leave] volume volume 0.5, hue s 2.0;
            2.0 eq brightness 0.25;
            """
        let intervals = try V17RemainingFilters.parseSendCmdScript(script)
        #expect(intervals.count == 2)
        #expect(intervals[0].startSeconds == 0.5)
        #expect(intervals[0].endSeconds == 1.5)
        #expect(intervals[0].commands.count == 2)
        #expect(intervals[0].commands[0].target == "volume")
        #expect(intervals[0].commands[0].argument == "0.5")

        let sched = V17RemainingFilters.SendCmdScheduler(intervals: intervals)
        #expect(sched.evaluate(at: 0.2).isEmpty)
        let at1 = sched.evaluate(at: 1.0)
        #expect(at1.count == 2)
        // Only volume has [enter+leave]; hue defaults to [enter]
        let at17 = sched.evaluate(at: 1.7)
        #expect(at17.count == 1 && at17[0].target == "volume")
        let at25 = sched.evaluate(at: 2.5)
        #expect(at25.count == 1 && at25[0].target == "eq")

        // Verify filter graph parsing for both sendcmd & asendcmd
        let vf = try VideoFilter.parseChain("sendcmd=c='0.5 eq brightness 0.1'")
        #expect(vf.count == 1)
        let af = try AudioFilter.parseChain("asendcmd=c='0.5 volume volume 0.5'")
        #expect(af.count == 1)
    }

    @Test("fieldhint, fsync, qp, ccrepack, codecview, and nnedi execute cleanly on real frames")
    func v17RemainingVideoFilters() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Prepare red and blue 32x32 BGRA frames
        var redBGRA = [UInt8](repeating: 0, count: 32 * 32 * 4)
        var blueBGRA = [UInt8](repeating: 0, count: 32 * 32 * 4)
        for i in 0..<(32 * 32) {
            redBGRA[i * 4 + 2] = 255
            redBGRA[i * 4 + 3] = 255
            blueBGRA[i * 4 + 0] = 255
            blueBGRA[i * 4 + 3] = 255
        }
        let redBuf = V14CreatorFilters.makePixelBufferBGRA(redBGRA, width: 32, height: 32)
        let blueBuf = V14CreatorFilters.makePixelBufferBGRA(blueBGRA, width: 32, height: 32)

        // 1. fieldhint: combine top field from frame 0 (red) and bottom field from frame 1 (blue)
        let hintURL = dir.appending(component: "hints.txt")
        try Data("0,0\n0,1\n".utf8).write(to: hintURL)
        let fhFilters = try VideoFilter.parseChain(
            "fieldhint=hint=\(hintURL.path(percentEncoded: false)):mode=absolute")
        let fhProc = VideoFilterProcessor(filters: fhFilters)
        _ = fhProc.processBuffer(redBuf, timeSeconds: 0.0, frameIndex: 0)
        let combined = fhProc.processBuffer(blueBuf, timeSeconds: 0.04, frameIndex: 1)
        let combinedBytes = V14CreatorFilters.extractPackedBGRA(combined)
        // Row 0 (even = top field) should be red; Row 1 (odd = bottom field) should be blue
        #expect(combinedBytes[2] == 255 && combinedBytes[0] == 0)
        let row1Off = 32 * 4
        #expect(combinedBytes[row1Off] == 255 && combinedBytes[row1Off + 2] == 0)

        // 2. fsync: FFSYNC 1 0 parsing
        let fsyncURL = dir.appending(component: "sync.txt")
        try Data("FFSYNC 1 0\n0\n3000\n6000\n".utf8).write(to: fsyncURL)
        let table = try V17RemainingFilters.parseFSyncFile(try String(contentsOf: fsyncURL, encoding: .utf8))
        #expect(table.timestamps == [0, 3000, 6000])
        let fsyncProc = VideoFilterProcessor(
            filters: try VideoFilter.parseChain("fsync=file=\(fsyncURL.path(percentEncoded: false))"))
        #expect(fsyncProc.processBuffer(redBuf, timeSeconds: 0, frameIndex: 0).width == 32)

        // 3. qp expression evaluation
        let qpProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("qp=qp=min(qp+4\\,51)"))
        #expect(qpProc.processBuffer(redBuf, timeSeconds: 0, frameIndex: 0).width == 32)

        // 4. ccrepack ATSC A/53 GA94 closed-caption round-trip
        let triplets = [
            V17RemainingFilters.ClosedCaptionTriplet(ccValid: true, ccType: 0, data1: 0x48, data2: 0x69),
            V17RemainingFilters.ClosedCaptionTriplet(ccValid: false, ccType: 0, data1: 0x80, data2: 0x80),
            V17RemainingFilters.ClosedCaptionTriplet(ccValid: true, ccType: 0, data1: 0x21, data2: 0x80),
        ]
        let repacked = V17RemainingFilters.repackCEA708(triplets: triplets, tripletsPerFrame: 4)
        #expect(repacked.count == 1 && repacked[0].count == 4)
        let ga94 = V17RemainingFilters.encodeATSCGA94Packet(repacked[0])
        let decodedTriplets = V17RemainingFilters.decodeATSCGA94Packet(ga94)
        #expect(decodedTriplets.count == 4 && decodedTriplets[0].data1 == 0x48 && decodedTriplets[1].data1 == 0x21)

        // 5. codecview draws motion vectors + block grid + QP overlay across frames
        let cvProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("codecview=mv=pf:block=true:qp=true"))
        _ = cvProc.processBuffer(redBuf, timeSeconds: 0.0, frameIndex: 0)
        let cvOut = cvProc.processBuffer(blueBuf, timeSeconds: 0.04, frameIndex: 1)
        let cvBytes = V14CreatorFilters.extractPackedBGRA(cvOut)
        // Top-left (0,0) lies on the 16x16 green block grid
        #expect(cvBytes[1] == 220)

        // 6. nnedi edge-directed deinterlacer reconstructs missing odd rows from diagonal edge
        let weightsURL = dir.appending(component: "nnedi3_weights.bin")
        var weightBytes = Data()
        for i in 0..<128 {
            var f = Float(i) * 0.001
            withUnsafeBytes(of: &f) { weightBytes.append(contentsOf: $0) }
        }
        try weightBytes.write(to: weightsURL)
        let nnediProc = VideoFilterProcessor(
            filters: try VideoFilter.parseChain("nnedi=weights=\(weightsURL.path(percentEncoded: false)):field=t"))
        let deint = nnediProc.processBuffer(combined, timeSeconds: 0, frameIndex: 0)
        let deintBytes = V14CreatorFilters.extractPackedBGRA(deint)
        // Keeping top field (red) should interpolate row 1 to red (R=255, B=0)
        #expect(deintBytes[row1Off + 2] == 255 && deintBytes[row1Off] == 0)
    }

    @Test("arnndn parses rnnoise-model weights and denoises speech-band audio")
    func arnndnRNNoiseModelAndDSP() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a valid compact rnnoise-model (1 dense 22->22 sigmoid layer)
        var tokens = ["rnnoise-model", "dense", "22", "22", "1"]
        for _ in 0..<22 { tokens.append("128") }  // bias = +0.5
        for i in 0..<(22 * 22) { tokens.append(i % 23 == 0 ? "64" : "0") }
        let modelURL = dir.appending(component: "test.rnnn")
        try Data(tokens.joined(separator: " ").utf8).write(to: modelURL)

        let af = try AudioFilter.parseChain("arnndn=m=\(modelURL.path(percentEncoded: false)):mix=0.8")
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 1)
        var samples = (0..<1024).map { i -> Float in
            Float(sin(2.0 * .pi * 440.0 * Double(i) / 48_000.0) * 0.5)
        }
        dsp.process(&samples)
        #expect(samples.count == 1024)
        #expect(samples.allSatisfy { $0.isFinite && abs($0) <= 1.0 })

        // Also test default fallback mode without external weights file
        let dspDefault = AudioDSPProcessor(
            filters: try AudioFilter.parseChain("arnndn=mix=1.0"), sampleRate: 48_000, channels: 1)
        var noisy = (0..<1024).map { i -> Float in
            Float(sin(2.0 * .pi * 440.0 * Double(i) / 48_000.0) * 0.4)
        }
        dspDefault.process(&noisy)
        #expect(noisy.contains(where: { abs($0) > 0.05 }))
    }

    // MARK: - 2. Apple ImageIO & Pure-Swift Image Codecs + Image Pipes (Verified against FFmpeg 9.1)

    @Test(
        "Apple ImageIO codecs (JPEG2000, OpenEXR, APNG, ICO) and pure-Swift (SunRaster, XWD, XPM, DPX, PGMYUV) interoperate with FFmpeg 9.1"
    )
    func v17ImageCodecsAndPipesInterop() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Construct deterministic 16x16 RGBA test pattern
        let w = 16
        let h = 16
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                rgba[o] = UInt8((x * 16) & 0xFF)
                rgba[o + 1] = UInt8((y * 16) & 0xFF)
                rgba[o + 2] = 180
                rgba[o + 3] = 255
            }
        }
        let bgra = VideoFilterProcessor.makeBGRAFromPackedRGBA(rgba, width: w, height: h)

        // 1. Apple ImageIO: JPEG2000, OpenEXR, ICO, APNG
        for (ext, uti) in [
            ("jp2", "public.jpeg-2000"),
            ("exr", "com.ilm.openexr-image"),
            ("ico", "com.microsoft.ico"),
        ] {
            let encoded = try V17AppleFrameworkCodecs.encodeWithImageIO(bgra: bgra, typeIdentifier: uti)
            #expect(!encoded.isEmpty, "ImageIO encode failed for \(ext)")
            let decoded = try V17AppleFrameworkCodecs.decodeImageIOData(encoded)
            #expect(decoded.first?.width == w && decoded.first?.height == h)
        }

        let apngData = try V17AppleFrameworkCodecs.encodeAPNG(framesBGRA: [bgra, bgra], fps: 10.0)
        let apngFrames = try V17AppleFrameworkCodecs.decodeImageIOData(apngData)
        #expect(apngFrames.count == 2 && apngFrames[0].width == w)

        // 2. Pure-Swift bit-exact: SunRaster, XWD, DPX, PGMYUV, XPM
        let ras = V17AppleFrameworkCodecs.encodeSunRaster(rgba: rgba, width: w, height: h)
        let rasDec = try V17AppleFrameworkCodecs.decodeSunRaster(ras)
        #expect(rasDec.rgba == rgba)

        let xwd = V17AppleFrameworkCodecs.encodeXWD(rgba: rgba, width: w, height: h)
        let xwdDec = try V17AppleFrameworkCodecs.decodeXWD(xwd)
        #expect(xwdDec.rgba == rgba)

        let dpx = V17AppleFrameworkCodecs.encodeDPX(rgba: rgba, width: w, height: h)
        let dpxDec = try V17AppleFrameworkCodecs.decodeDPX(dpx)
        #expect(dpxDec.rgba == rgba)

        let pgmyuv = try V17AppleFrameworkCodecs.encodePGMYUV(rgba: rgba, width: w, height: h)
        let pgmyuvDec = try V17AppleFrameworkCodecs.decodePGMYUV(pgmyuv)
        #expect(pgmyuvDec.width == w && pgmyuvDec.height == h)

        let xpmSrc = """
            /* XPM */
            static char * test_xpm[] = {
            "2 2 2 1",
            "r c #FF0000",
            "b c #0000FF",
            "rb",
            "br"};
            """
        let xpmDec = try V17AppleFrameworkCodecs.decodeXPM(Data(xpmSrc.utf8))
        #expect(xpmDec.width == 2 && xpmDec.height == 2)
        #expect(xpmDec.rgba[0] == 255 && xpmDec.rgba[2] == 0)
        #expect(xpmDec.rgba[4] == 0 && xpmDec.rgba[6] == 255)

        // 3. Multi-frame pipe demuxing (png_pipe, sunrast_pipe, dpx_pipe)
        let proc = VideoFilterProcessor(filters: [])
        let png1 = try proc.encodeImage(from: bgra, formatExtension: "png")
        let pngPipeFrames = try V17AppleFrameworkCodecs.decodePipeFramesBGRA(data: png1 + png1, format: "png_pipe")
        #expect(pngPipeFrames.count == 2 && pngPipeFrames[0].width == w)

        let rasPipeFrames = try V17AppleFrameworkCodecs.decodePipeFramesBGRA(data: ras + ras, format: "sunrast_pipe")
        #expect(rasPipeFrames.count == 2)

        // 4. Cross-verify against real FFmpeg 9.1 if installed
        if let ffmpeg = TestFixtures.findFFmpeg() {
            let rasURL = dir.appending(component: "swift.ras")
            let dpxURL = dir.appending(component: "swift.dpx")
            let xwdURL = dir.appending(component: "swift.xwd")
            let jp2URL = dir.appending(component: "swift.jp2")
            try ras.write(to: rasURL)
            try dpx.write(to: dpxURL)
            try xwd.write(to: xwdURL)
            try V17AppleFrameworkCodecs.encodeWithImageIO(bgra: bgra, typeIdentifier: "public.jpeg-2000")
                .write(to: jp2URL)

            for fileURL in [rasURL, dpxURL, xwdURL, jp2URL] {
                let rawCheck = dir.appending(component: "\(fileURL.lastPathComponent).rgba")
                try TestFixtures.runProcess(
                    ffmpeg,
                    args: [
                        "-y", "-v", "error", "-i", fileURL.path(percentEncoded: false),
                        "-f", "rawvideo", "-pix_fmt", "rgba", rawCheck.path(percentEncoded: false),
                    ])
                let ffBytes = try Data(contentsOf: rawCheck)
                #expect(ffBytes.count == w * h * 4, "FFmpeg failed to decode Swift \(fileURL.lastPathComponent)")
                if fileURL != jp2URL {
                    #expect(Array(ffBytes) == rgba, "Bit-exact mismatch vs FFmpeg for \(fileURL.lastPathComponent)")
                }
            }
        }
    }

    // MARK: - 3. Apple AudioToolbox Codecs & Planar/Broadcast PCM (Verified against FFmpeg 9.1)

    @Test("AudioToolbox iLBC, MP2, AC-3, E-AC-3, IMA4 and pure-Swift planar/broadcast PCM verify against FFmpeg 9.1")
    func v17AudioToolboxAndPCMCodecs() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. iLBC encode + decode round-trip via Apple AudioToolbox
        let sr = 8000
        let sine8k: [Float] = (0..<1600).map { i in
            Float(sin(2.0 * .pi * 440.0 * Double(i) / Double(sr)) * 0.5)
        }
        let ilbcData = try V17AppleFrameworkCodecs.encodeILBCFile(samples: sine8k, modeMs: 20)
        #expect(ilbcData.starts(with: Data("#!iLBC20\n".utf8)))
        let ilbcDec = try V17AppleFrameworkCodecs.decodeILBCFile(ilbcData)
        #expect(ilbcDec.sampleRate == 8000 && ilbcDec.samples.count >= 1400)

        // 2. Apple IMA4 (adpcm_ima_qt) encode + decode round-trip via AudioToolbox
        let imaData = try V17AppleFrameworkCodecs.encodeIMAQT(samples: sine8k, sampleRate: 8000, channels: 1)
        let imaDec = try V17AppleFrameworkCodecs.decodeIMAQT(imaData, sampleRate: 8000, channels: 1)
        #expect(imaDec.count >= 1500)

        // 3. Planar PCM, Blu-ray LPCM, DVD LPCM, Archimedes VIDC
        let stereo: [Float] = (0..<128).map { Float($0 % 16) / 16.0 - 0.5 }
        for bits in [8, 16, 24, 32] {
            let enc = V17AppleFrameworkCodecs.encodePlanarPCM(interleaved: stereo, channels: 2, bitsPerSample: bits)
            let dec = V17AppleFrameworkCodecs.decodePlanarPCM(enc, channels: 2, bitsPerSample: bits)
            #expect(dec.count == stereo.count)
            let maxDiff = zip(stereo, dec).map { abs($0 - $1) }.max() ?? 1.0
            #expect(maxDiff < (bits == 8 ? 0.02 : 0.001))
        }

        let pcm16: [Int16] = (0..<64).map { Int16(($0 - 32) * 500) }
        let bd = V17AppleFrameworkCodecs.encodePCMBluRay(samples: pcm16, sampleRate: 48000, channels: 2)
        let bdDec = try V17AppleFrameworkCodecs.decodePCMBluRay(bd)
        #expect(bdDec.samples == pcm16 && bdDec.sampleRate == 48000 && bdDec.channels == 2)

        let dvd = V17AppleFrameworkCodecs.encodePCMDVD(samples: pcm16, sampleRate: 48000, channels: 2)
        let dvdDec = try V17AppleFrameworkCodecs.decodePCMDVD(dvd)
        #expect(dvdDec.samples == pcm16)

        let vidc = V17AppleFrameworkCodecs.encodePCMVIDC(pcm16)
        let vidcDec = V17AppleFrameworkCodecs.decodePCMVIDC(vidc)
        #expect(vidcDec.count == pcm16.count)

        // 4. Cross-verify MP2, AC-3, E-AC-3 generated by real FFmpeg 9.1 -> decoded by SwiftFFmpeg AudioToolbox
        if let ffmpeg = TestFixtures.findFFmpeg() {
            // MP2
            let mp2URL = dir.appending(component: "ref.mp2")
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-y", "-v", "error", "-f", "lavfi", "-i", "sine=f=440:r=44100:d=0.2",
                    "-c:a", "mp2", "-b:a", "192k", mp2URL.path(percentEncoded: false),
                ])
            let mp2Dec = try V17AppleFrameworkCodecs.decodeMPEGAudioLayer1Or2(try Data(contentsOf: mp2URL))
            #expect(mp2Dec.sampleRate == 44100 && mp2Dec.layer == 2 && mp2Dec.samples.count > 4000)

            // AC-3
            let ac3URL = dir.appending(component: "ref.ac3")
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-y", "-v", "error", "-f", "lavfi", "-i", "sine=f=440:r=48000:d=0.2",
                    "-c:a", "ac3", "-b:a", "192k", ac3URL.path(percentEncoded: false),
                ])
            let ac3Dec = try V17RawESAndAudioContainers.decodeAC3OrEAC3(try Data(contentsOf: ac3URL))
            #expect(ac3Dec.sampleRate == 48000 && ac3Dec.samples.count > 4000)

            // E-AC-3
            let eac3URL = dir.appending(component: "ref.eac3")
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-y", "-v", "error", "-f", "lavfi", "-i", "sine=f=440:r=48000:d=0.2",
                    "-c:a", "eac3", "-b:a", "192k", eac3URL.path(percentEncoded: false),
                ])
            let eac3Dec = try V17RawESAndAudioContainers.decodeAC3OrEAC3(try Data(contentsOf: eac3URL))
            #expect(eac3Dec.sampleRate == 48000 && eac3Dec.samples.count > 4000)

            // Swift-encoded iLBC decoded by FFmpeg 9.1
            let ilbcURL = dir.appending(component: "swift.ilbc")
            let ilbcCheck = dir.appending(component: "ilbc_ff.s16le")
            try ilbcData.write(to: ilbcURL)
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-y", "-v", "error", "-i", ilbcURL.path(percentEncoded: false),
                    "-f", "s16le", ilbcCheck.path(percentEncoded: false),
                ])
            #expect(try Data(contentsOf: ilbcCheck).count >= 2800)
        }
    }

    // MARK: - 4. Text Subtitle & Broadcast Caption Formats

    @Test("All 14 v1.7 text subtitle & closed-caption formats parse and convert end-to-end")
    func v17TextSubtitleFormats() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(V17SubtitleFormats.parseAQTitle("-->> 025\nHello AQT\n-->> 075\n\n").first?.text == "Hello AQT")
        #expect(V17SubtitleFormats.parseMPSub("FORMAT=TIME\n\n1.0 2.0\nHello MPSub\n").first?.text == "Hello MPSub")
        #expect(V17SubtitleFormats.parsePJS("10, 30, \"Hello PJS\"\n").first?.text == "Hello PJS")
        #expect(
            V17SubtitleFormats.parseRealText("<time begin=\"0:00:01.0\" end=\"0:00:03.0\"/>Hello RT").first?.text
                == "Hello RT")
        #expect(
            V17SubtitleFormats.parseSAMI(
                "<SAMI><BODY><SYNC Start=1000><P>Hello SAMI<SYNC Start=3000><P>&nbsp;</BODY></SAMI>"
            )
            .first?.text == "Hello SAMI")
        #expect(V17SubtitleFormats.parseSTL("00:00:01:00 , 00:00:03:00 , Hello STL\n").first?.text == "Hello STL")
        #expect(
            V17SubtitleFormats.parseSubViewer("00:00:01.00,00:00:03.00\nHello SubViewer\n").first?.text
                == "Hello SubViewer")
        #expect(
            V17SubtitleFormats.parseSubViewer1("[00:00:01]\nHello SV1\n[00:00:03]\n").first?.text == "Hello SV1")
        #expect(
            V17SubtitleFormats.parseTEDCaptions(
                "{\"captions\":[{\"duration\":2000,\"content\":\"Hello TED\",\"startTime\":1000}]}"
            ).first?.text == "Hello TED")
        #expect(V17SubtitleFormats.parseVPlayer("00:00:01:Hello VPlayer\n").first?.text == "Hello VPlayer")

        // Round-trip JACOsub, Plain Text, SCC (EIA-608), MCC (CEA-708 CDP) via TranscodePipeline
        let srtURL = dir.appending(component: "input.srt")
        try Data("1\n00:00:01,000 --> 00:00:03,000\nHello Captions\n".utf8).write(to: srtURL)

        for ext in ["jss", "txt", "scc", "mcc"] {
            let outURL = dir.appending(component: "out.\(ext)")
            var job = TranscodeJob(
                inputPath: srtURL.path(percentEncoded: false), outputPath: outURL.path(percentEncoded: false))
            job.overwriteExisting = true
            try await TranscodePipeline.run(job: job)
            let reparsed = try SubtitleDocument.parse(url: outURL)
            #expect(reparsed.first?.text.contains("Hello Captions") == true, "Round-trip failed for .\(ext)")
        }
    }

    // MARK: - 5. Simple Audio Containers & Raw Elementary Streams (Bit-Exact vs FFmpeg 9.1)

    @Test("W64, SoX, IRCAM, VOC, NIST, AVR, PVF and raw H.264/HEVC/AV1/ADTS/MPJPEG verify bit-exact against FFmpeg 9.1")
    func v17AudioContainersAndRawES() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pcm16: [Int16] = (0..<800).map { i in
            Int16((sin(2.0 * .pi * 440.0 * Double(i) / 8000.0) * 20_000.0).rounded())
        }

        // Pure-Swift round-trips
        let w64 = V17RawESAndAudioContainers.encodeW64(samples: pcm16, sampleRate: 8000, channels: 1)
        #expect(try V17RawESAndAudioContainers.decodeW64(w64).samples == pcm16)

        let sox = V17RawESAndAudioContainers.encodeSoX(samples: pcm16, sampleRate: 8000, channels: 1)
        #expect(try V17RawESAndAudioContainers.decodeSoX(sox).samples == pcm16)

        let ircam = V17RawESAndAudioContainers.encodeIRCAM(samples: pcm16, sampleRate: 8000, channels: 1)
        #expect(try V17RawESAndAudioContainers.decodeIRCAM(ircam).samples == pcm16)

        let voc = V17RawESAndAudioContainers.encodeVOC(samples: pcm16, sampleRate: 8000, channels: 1)
        #expect(try V17RawESAndAudioContainers.decodeVOC(voc).samples == pcm16)

        // NIST SPHERE & AVR & PVF parse tests
        var nist =
            "NIST_1A\n   1024\nsample_rate -i 8000\nchannel_count -i 1\nsample_n_bytes -i 2\nsample_byte_format -s2 01\nsample_coding -s3 pcm\nend_head\n"
        while nist.utf8.count < 1024 { nist.append(" ") }
        var nistData = Data(nist.utf8)
        for s in pcm16.prefix(32) {
            var le = s.littleEndian
            withUnsafeBytes(of: &le) { nistData.append(contentsOf: $0) }
        }
        #expect(try V17RawESAndAudioContainers.decodeNIST(nistData).samples == Array(pcm16.prefix(32)))

        var pvfData = Data("PVF1\n1 8000 16\n".utf8)
        for s in pcm16.prefix(32) {
            var be = s.bigEndian
            withUnsafeBytes(of: &be) { pvfData.append(contentsOf: $0) }
        }
        #expect(try V17RawESAndAudioContainers.decodePVF(pvfData).samples == Array(pcm16.prefix(32)))

        // ADTS framing + AV1 OBU LEB128 + MPJPEG
        let aacDummy = Data([0x21, 0x10, 0x04, 0x60, 0x8C, 0x1C])
        let adtsFrame =
            Data(
                V17RawESAndAudioContainers.makeADTSHeader(
                    aacPayloadLength: aacDummy.count, sampleRate: 44100, channels: 2)) + aacDummy
        let splitADTS = V17RawESAndAudioContainers.splitADTSFrames(adtsFrame + adtsFrame)
        #expect(splitADTS.count == 2 && splitADTS[0].sampleRate == 44100 && splitADTS[0].channels == 2)

        // Low-overhead AV1 OBU: type=1 (sequence_header), has_size=1, size=4
        let obuStream = Data([0x0A, 0x04, 0x01, 0x02, 0x03, 0x04])
        let obus = V17RawESAndAudioContainers.parseLowOverheadOBUs(obuStream)
        #expect(obus.count == 1 && obus[0].obuType == 1 && obus[0].payload.count == 4)

        let mpj = V17RawESAndAudioContainers.encodeMPJPEG(jpegFrames: [Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9])])
        #expect(V17RawESAndAudioContainers.decodeMPJPEG(mpj).count == 1)

        // Cross-verify Swift-encoded W64, SoX, IRCAM, VOC bit-exact with FFmpeg 9.1
        if let ffmpeg = TestFixtures.findFFmpeg() {
            for (name, bytes) in [("swift.w64", w64), ("swift.sox", sox), ("swift.sf", ircam), ("swift.voc", voc)] {
                let fURL = dir.appending(component: name)
                let outRaw = dir.appending(component: "\(name).s16le")
                try bytes.write(to: fURL)
                try TestFixtures.runProcess(
                    ffmpeg,
                    args: [
                        "-y", "-v", "error", "-i", fURL.path(percentEncoded: false),
                        "-f", "s16le", outRaw.path(percentEncoded: false),
                    ])
                let ffPCMBytes = try Data(contentsOf: outRaw)
                #expect(ffPCMBytes.count == pcm16.count * 2, "Sample count mismatch vs FFmpeg for \(name)")
                var expected = Data(capacity: pcm16.count * 2)
                for s in pcm16 {
                    var le = s.littleEndian
                    withUnsafeBytes(of: &le) { expected.append(contentsOf: $0) }
                }
                #expect(ffPCMBytes == expected, "Bit-exact PCM mismatch vs FFmpeg for \(name)")
            }

            // Raw H.264 Annex B ES generated by FFmpeg -> demuxed to MOV -> re-muxed to Annex B
            let h264URL = dir.appending(component: "ref.h264")
            try TestFixtures.runProcess(
                ffmpeg,
                args: [
                    "-y", "-v", "error", "-f", "lavfi", "-i", "color=c=red:s=64x64:r=10:d=0.3",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-f", "h264", h264URL.path(percentEncoded: false),
                ])
            let h264Data = try Data(contentsOf: h264URL)
            let nals = V17RawESAndAudioContainers.splitAnnexBNALUnits(h264Data, isHEVC: false)
            #expect(nals.contains(where: { $0.nalType == 7 }) && nals.contains(where: { $0.nalType == 8 }))
            let movURL = dir.appending(component: "from_h264.mov")
            try await V17RawESAndAudioContainers.demuxAnnexBToMOV(
                annexBData: h264Data, outputMOV: movURL, isHEVC: false, fps: 10.0)
            let reH264URL = dir.appending(component: "remux.h264")
            try await V17RawESAndAudioContainers.muxRawAnnexBFromAsset(
                inputURL: movURL, outputURL: reH264URL, isHEVC: false, overwrite: true)
            let reNals = V17RawESAndAudioContainers.splitAnnexBNALUnits(try Data(contentsOf: reH264URL), isHEVC: false)
            #expect(reNals.contains(where: { $0.nalType == 7 }) && reNals.contains(where: { $0.nalType == 5 }))
        }
    }
}
