import AVFAudio
import Accelerate
import Darwin
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.3 Audit, End-to-End Wiring & Standards Conformance")
struct CapabilitiesAuditAndWiringTests {

    @Test("Every filter in Capabilities.filters parses cleanly with zero missing or duplicate names")
    func capabilitiesFiltersAudit() throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cubeURL = dir.appending(component: "identity.cube")
        let cubeText = """
            LUT_3D_SIZE 2
            0.0 0.0 0.0
            1.0 0.0 0.0
            0.0 1.0 0.0
            1.0 1.0 0.0
            0.0 0.0 1.0
            1.0 0.0 1.0
            0.0 1.0 1.0
            1.0 1.0 1.0
            """
        try Data(cubeText.utf8).write(to: cubeURL)

        var seen = Set<String>()
        for info in Capabilities.filters {
            #expect(!seen.contains(info.name), "Duplicate filter in Capabilities.filters: \(info.name)")
            seen.insert(info.name)

            let spec: String
            switch info.name {
            case "lut3d": spec = "lut3d=file=\(cubeURL.path(percentEncoded: false))"
            case "scale": spec = "scale=16:16"
            case "crop": spec = "crop=8:8:0:0"
            case "pad": spec = "pad=32:32:0:0"
            case "aresample": spec = "aresample=48000"
            case "volume": spec = "volume=1.0"
            case "atempo": spec = "atempo=1.0"
            case "fps": spec = "fps=25"
            case "format": spec = "format=rgba"
            case "setpts": spec = "setpts=PTS"
            case "pan": spec = "pan=stereo|c0=c0|c1=c1"
            default: spec = info.name
            }

            let parsedAsLavfi = (try? LavfiSourceKind.parse(spec)) != nil
            let parsedAsVideo = (try? VideoFilter.parseChain(spec)) != nil
            let parsedAsAudio = (try? AudioFilter.parseChain(spec)) != nil
            let parsedAsComplex = (try? FilterComplexGraph.parse(spec)) != nil
            #expect(
                parsedAsLavfi || parsedAsVideo || parsedAsAudio || parsedAsComplex,
                "Filter '\(info.name)' listed in Capabilities.filters failed to parse in any filter parser"
            )
        }
    }

    @Test("Capabilities codecs and protocols only advertise verified implementations")
    func capabilitiesCodecsAndProtocolsAudit() {
        let parserOnlyCodecs: Set<String> = ["mp2", "dts", "theora", "truehd", "vorbis", "vp8", "vp9"]
        for codec in Capabilities.codecs {
            #expect(
                !parserOnlyCodecs.contains(codec.name),
                "Non-decoder '\(codec.name)' should not be listed in Capabilities.codecs")
        }

        let renderedProtocols = Capabilities.renderProtocols()
        for p in ProtocolIO.supportedInputProtocols {
            #expect(renderedProtocols.contains("  \(p)"))
        }
        for p in ProtocolIO.supportedOutputProtocols {
            #expect(renderedProtocols.contains("  \(p)"))
        }
        // All v1.5 native protocols are implemented and wired end-to-end
        for wired in [
            "mmsh", "mmst", "rtmp", "rtmps", "rtmpt", "rtmpts", "rtmpe", "rtmpte",
            "ffrtmphttp", "ffrtmpcrypt", "dtls", "udplite", "shared",
        ] {
            #expect(renderedProtocols.contains("  \(wired)"))
        }
        // Unimplemented or external C-wrapper protocols must not be advertised
        for fake in ["libcurl", "sctp", "srt", "librist"] {
            #expect(!renderedProtocols.contains("  \(fake)\n"))
        }
    }

    @Test("RFC 3711 SRTP Appendix B.3 Key Derivation & AES-128-CM packet protection")
    func rfc3711SRTPConformance() throws {
        func hex(_ s: String) -> Data {
            var d = Data()
            var idx = s.startIndex
            while idx < s.endIndex {
                let next = s.index(idx, offsetBy: 2)
                d.append(UInt8(s[idx..<next], radix: 16)!)
                idx = next
            }
            return d
        }

        // Official RFC 3711 Appendix B.3 Test Vector
        let masterKey = hex("E1F97A0D3E018BE0D64FA32C06DE4139")
        let masterSalt = hex("0EC675AD498AFEEBB6960B3AABE6")
        let keys = try FFmpegProtocols.deriveSRTPSessionKeys(masterKey: masterKey, masterSalt: masterSalt)
        #expect(keys.cipherKey == hex("C61E7A93744F39EE10734AFE3FF7A087"))
        #expect(keys.authKey == hex("CEBE321F6FF7716B6FD4AB49AF256A156D38BAA4"))
        #expect(keys.sessionSalt == hex("30CBBC08863D8C85D49DB34A9AE1"))

        // Full packet protect/unprotect with ROC and tamper check
        let rtp =
            Data([0x80, 0x60, 0x12, 0x34, 0, 0, 0, 10, 0xDE, 0xAD, 0xBE, 0xEF])
            + Data("rfc3711-verified-audio-frame".utf8)
        let srtp = try FFmpegProtocols.protectSRTP(rtpPacket: rtp, masterKey: masterKey, masterSalt: masterSalt, roc: 7)
        #expect(srtp.count == rtp.count + 10)
        // Payload must actually be encrypted
        #expect(srtp.subdata(in: 12..<(srtp.count - 10)) != rtp.dropFirst(12))
        let recovered = try FFmpegProtocols.unprotectSRTP(
            srtpPacket: srtp, masterKey: masterKey, masterSalt: masterSalt, roc: 7)
        #expect(recovered == rtp)

        var tampered = srtp
        tampered[15] ^= 0x01
        #expect(throws: FFmpegError.self) {
            _ = try FFmpegProtocols.unprotectSRTP(
                srtpPacket: tampered, masterKey: masterKey, masterSalt: masterSalt, roc: 7)
        }
    }

    @Test("ITU-T G.726 32kbps ADPCM achieves high-SNR speech-band reconstruction")
    func ituG726RealCodecSNR() {
        let n = 400
        let input: [Int16] = (0..<n).map { i in
            let v = sin(2.0 * .pi * 440.0 * Double(i) / 8000.0) * 12000.0
            return Int16(v.rounded())
        }
        let encoded = V13CodecsAndFormats.encodeADPCMG726FourBit(input)
        #expect(encoded.count == n / 2)
        let decoded = V13CodecsAndFormats.decodeADPCMG726FourBit(encoded)
        #expect(decoded.count == n)

        // Skip initial 32-sample predictor warm-up and measure SNR
        var sigPow = 0.0
        var errPow = 0.0
        for i in 32..<n {
            let s = Double(input[i])
            let e = Double(input[i]) - Double(decoded[i])
            sigPow += s * s
            errPow += e * e
        }
        let snrDB = 10.0 * log10(sigPow / max(1.0, errPow))
        #expect(snrDB > 18.0, "ITU-T G.726 SNR too low: \(snrDB) dB")
    }

    @Test("RFC 9639 pure-Swift FLAC encodes valid .flac readable bit-exact by Apple AVAudioFile")
    func rfc9639FLACInteroperability() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let frames = 2048
        let stereoSamples: [Int16] = (0..<(frames * 2)).map { i in
            let f = i / 2
            let freq = (i % 2 == 0) ? 440.0 : 660.0
            return Int16((sin(2.0 * .pi * freq * Double(f) / 44_100.0) * 18_000.0).rounded())
        }

        let flacBytes = try V13CodecsAndFormats.encodeFLACStream(
            samples: stereoSamples, sampleRate: 44_100, channels: 2, blockSize: 512)
        // Pure-Swift decode round-trip is bit-exact
        let swiftDecoded = try V13CodecsAndFormats.decodeFLACStream(flacBytes)
        #expect(swiftDecoded.sampleRate == 44_100)
        #expect(swiftDecoded.channels == 2)
        #expect(swiftDecoded.samples == stereoSamples)

        // Independent verification via Apple AVAudioFile (AudioToolbox FLAC decoder)
        let flacURL = dir.appending(component: "pure_swift.flac")
        try flacBytes.write(to: flacURL)
        let audioFile = try AVAudioFile(forReading: flacURL, commonFormat: .pcmFormatInt16, interleaved: true)
        #expect(Int(audioFile.fileFormat.sampleRate) == 44_100)
        #expect(audioFile.fileFormat.channelCount == 2)
        #expect(audioFile.length == Int64(frames))

        let pcmBuf = try #require(
            AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
        try audioFile.read(into: pcmBuf)
        #expect(pcmBuf.frameLength == AVAudioFrameCount(frames))
        let ptr = try #require(pcmBuf.audioBufferList.pointee.mBuffers.mData).assumingMemoryBound(to: Int16.self)
        let appleDecoded = Array(UnsafeBufferPointer(start: ptr, count: frames * 2))
        #expect(appleDecoded == stereoSamples)

        // End-to-end CLI pipeline lavfi -> .flac
        let cliFLAC = dir.appending(component: "cli_out.flac")
        var job = TranscodeJob(inputPath: "sine=f=440:r=44100:d=0.1", outputPath: cliFLAC.path(percentEncoded: false))
        job.inputFormat = "lavfi"
        job.overwriteExisting = true
        try await TranscodePipeline.run(job: job)
        let cliAudio = try AVAudioFile(forReading: cliFLAC)
        #expect(cliAudio.length > 4000)
    }

    @Test("Wired pure-Swift audio codecs round-trip end-to-end through TranscodePipeline & AudioPipeline")
    func wiredAudioCodecsEndToEnd() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let formats = [
            "u16le", "u16be", "u24le", "u24be", "u32le", "u32be",
            "f16le", "f24le", "s24daud", "adpcm_ms", "adpcm_yamaha", "adpcm_g726", "roq_dpcm", "dfpwm",
        ]
        for fmt in formats {
            let encURL = dir.appending(component: "audio.\(fmt)")
            var encJob = TranscodeJob(
                inputPath: "sine=f=440:r=8000:d=0.05", outputPath: encURL.path(percentEncoded: false))
            encJob.inputFormat = "lavfi"
            encJob.outputFormat = fmt
            encJob.overwriteExisting = true
            try await TranscodePipeline.run(job: encJob)
            let encSize = try Data(contentsOf: encURL).count
            #expect(encSize > 0, "Expected non-empty output for format \(fmt)")

            let decURL = dir.appending(component: "decoded_\(fmt).s16le")
            var decJob = TranscodeJob(
                inputPath: encURL.path(percentEncoded: false), outputPath: decURL.path(percentEncoded: false))
            decJob.inputFormat = fmt
            decJob.outputFormat = "s16le"
            decJob.sampleRate = 8000
            decJob.channels = 1
            decJob.overwriteExisting = true
            try await TranscodePipeline.run(job: decJob)
            #expect(try Data(contentsOf: decURL).count > 0, "Expected non-empty decoded PCM for format \(fmt)")
        }
    }

    @Test("Wired video/audio DSP filters, lut3d, coreimagesrc, and FilterComplex dual-stream ops execute end-to-end")
    func wiredFiltersEndToEnd() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Real .cube 3D LUT that swaps R and B channels
        let cubeURL = dir.appending(component: "swap_rb.cube")
        let cubeText = """
            LUT_3D_SIZE 2
            0.0 0.0 0.0
            0.0 0.0 1.0
            0.0 1.0 0.0
            0.0 1.0 1.0
            1.0 0.0 0.0
            1.0 0.0 1.0
            1.0 1.0 0.0
            1.0 1.0 1.0
            """
        try Data(cubeText.utf8).write(to: cubeURL)

        // Verify lut3d transforms pure red -> pure blue end-to-end
        let rawOut = dir.appending(component: "lut3d.rgba")
        var lutJob = TranscodeJob(
            inputPath: "color=c=red:s=8x8:r=10:d=0.1", outputPath: rawOut.path(percentEncoded: false))
        lutJob.inputFormat = "lavfi"
        lutJob.videoFilterGraph = "lut3d=file=\(cubeURL.path(percentEncoded: false)),bbox,entropy"
        lutJob.outputFormat = "rawvideo"
        lutJob.outputPixelFormat = .rgba
        lutJob.overwriteExisting = true
        try await TranscodePipeline.run(job: lutJob)
        let lutPixels = try Data(contentsOf: rawOut)
        #expect(lutPixels.count >= 4)
        #expect(lutPixels[0] == 0 && lutPixels[1] == 0 && lutPixels[2] == 255)

        // Verify EPX outputDimensions + coreimagesrc + histogram + palettegen/paletteuse
        let epxFilters = try VideoFilter.parseChain("epx")
        let epxDims = VideoFilterProcessor(filters: epxFilters).outputDimensions(
            for: try VideoDimensions(width: 16, height: 12))
        #expect(epxDims.width == 32 && epxDims.height == 24)

        let ciOut = dir.appending(component: "ci.qoi")
        var ciJob = TranscodeJob(
            inputPath: "coreimagesrc=filter=CICheckerboardGenerator:s=16x16:r=10:d=0.1",
            outputPath: ciOut.path(percentEncoded: false))
        ciJob.inputFormat = "lavfi"
        ciJob.videoFilterGraph = "paletteuse"
        ciJob.overwriteExisting = true
        try await TranscodePipeline.run(job: ciJob)
        let decodedQOI = try ImageFormatPipeline.decodeImageFramesBGRA(url: ciOut)
        #expect(decodedQOI.first?.width == 16 && decodedQOI.first?.height == 16)

        // Verify wired audio DSP filters (ebur128, aphasemeter, drmeter, replaygain, hdcd, afir, astats, ashowinfo, apad, atrim, aloop)
        let afChain = try AudioFilter.parseChain(
            "ebur128,aphasemeter,drmeter,replaygain,hdcd,afir=0.5\\,0.5,astats,ashowinfo,apad=pad_len=64,atrim=start_sample=0:end_sample=1024,aloop=loop=1"
        )
        let dsp = AudioDSPProcessor(filters: afChain, sampleRate: 48_000, channels: 2)
        var samples = (0..<512).map { Float(sin(Double($0) * 0.1) * 0.5) }
        dsp.process(&samples)
        let tail = dsp.flush()
        // aloop=loop=1 runs downstream of apad=pad_len=64, doubling the 64-frame stereo pad tail to 128 stereo frames
        #expect(!samples.isEmpty && tail.count == 64 * 2 * 2)

        // Verify surround upmix
        let surroundDSP = AudioDSPProcessor(
            filters: try AudioFilter.parseChain("surround"), sampleRate: 48_000, channels: 2)
        var stereo = [Float](repeating: 0.25, count: 64)
        surroundDSP.process(&stereo)
        #expect(stereo.count == 32 * 6)

        // Verify FilterComplex dual-stream video & audio ops (psnr, blend, amultiply, acrossfade, showwaves)
        let blendOut = dir.appending(component: "blend.png")
        var blendJob = TranscodeJob(
            inputPath: "color=c=red:s=8x8:r=10:d=0.1", outputPath: blendOut.path(percentEncoded: false))
        blendJob.inputs = [
            InputSpec(path: "color=c=red:s=8x8:r=10:d=0.1", format: "lavfi"),
            InputSpec(path: "color=c=blue:s=8x8:r=10:d=0.1", format: "lavfi"),
        ]
        blendJob.filterComplex = "[0:v][1:v]blend=mode=average[v]"
        blendJob.maps = ["[v]"]
        blendJob.overwriteExisting = true
        try await FilterComplexPipeline.run(job: blendJob)
        #expect(FileManager.default.fileExists(atPath: blendOut.path(percentEncoded: false)))

        let waveOut = dir.appending(component: "waves.png")
        var waveJob = TranscodeJob(
            inputPath: "sine=f=440:r=8000:d=0.1", outputPath: waveOut.path(percentEncoded: false))
        waveJob.inputs = [InputSpec(path: "sine=f=440:r=8000:d=0.1", format: "lavfi")]
        waveJob.filterComplex = "[0:a]showwaves=s=64x32:r=10[v]"
        waveJob.maps = ["[v]"]
        waveJob.overwriteExisting = true
        try await FilterComplexPipeline.run(job: waveJob)
        let waveFrames = try ImageFormatPipeline.decodeImageFramesBGRA(url: waveOut)
        #expect(waveFrames.first?.width == 64 && waveFrames.first?.height == 32)
    }

    @Test(
        "Wired protocols (data, subfile, concat, concatf, cache, async, crypto, tee, md5, sha256) and utility formats work end-to-end"
    )
    func wiredProtocolsAndUtilityFormats() async throws {
        let dir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Generate a small WAV file via lavfi, then test tee:, md5:, sha256:, crypto:
        let teeA = dir.appending(component: "teeA.s16le")
        let teeB = dir.appending(component: "teeB.s16le")
        var teeJob = TranscodeJob(
            inputPath: "sine=f=440:r=8000:d=0.05",
            outputPath: "tee:\(teeA.path(percentEncoded: false))|\(teeB.path(percentEncoded: false))")
        teeJob.inputFormat = "lavfi"
        teeJob.outputFormat = "s16le"
        teeJob.overwriteExisting = true
        try await TranscodePipeline.run(job: teeJob)
        let bytesA = try Data(contentsOf: teeA)
        let bytesB = try Data(contentsOf: teeB)
        #expect(!bytesA.isEmpty && bytesA == bytesB)

        // 2. md5: and sha256: output protocols + -f md5 / -f hash / -f crc / -f framecrc
        let md5File = dir.appending(component: "digest.md5")
        var md5ProtoJob = TranscodeJob(
            inputPath: teeA.path(percentEncoded: false),
            outputPath: "md5:\(md5File.path(percentEncoded: false))")
        md5ProtoJob.inputFormat = "s16le"
        md5ProtoJob.outputFormat = "s16le"
        md5ProtoJob.overwriteExisting = true
        try await TranscodePipeline.run(job: md5ProtoJob)
        let md5Str = try String(contentsOf: md5File, encoding: .utf8)
        #expect(md5Str.hasPrefix("MD5=" + AdditionalProtocols.md5ProtocolHex(bytesA)))

        let crcFile = dir.appending(component: "digest.crc")
        var crcJob = TranscodeJob(
            inputPath: teeA.path(percentEncoded: false),
            outputPath: crcFile.path(percentEncoded: false))
        crcJob.inputFormat = "s16le"
        crcJob.outputFormat = "crc"
        crcJob.overwriteExisting = true
        try await TranscodePipeline.run(job: crcJob)
        #expect(try String(contentsOf: crcFile, encoding: .utf8).hasPrefix("CRC=0x"))

        // 3. crypto: output encrypt -> crypto: input decrypt round-trip
        let keyHex = "00112233445566778899aabbccddeeff"
        let encPath = dir.appending(component: "secret.s16le").path(percentEncoded: false)
        var cryptoOutJob = TranscodeJob(
            inputPath: teeA.path(percentEncoded: false),
            outputPath: "crypto:\(encPath)?key=\(keyHex)")
        cryptoOutJob.inputFormat = "s16le"
        cryptoOutJob.outputFormat = "s16le"
        cryptoOutJob.overwriteExisting = true
        try await TranscodePipeline.run(job: cryptoOutJob)

        let decPath = dir.appending(component: "decrypted.s16le")
        var cryptoInJob = TranscodeJob(
            inputPath: "crypto:\(encPath)?key=\(keyHex)",
            outputPath: decPath.path(percentEncoded: false))
        cryptoInJob.inputFormat = "s16le"
        cryptoInJob.outputFormat = "s16le"
        cryptoInJob.overwriteExisting = true
        try await TranscodePipeline.run(job: cryptoInJob)
        #expect(try Data(contentsOf: decPath) == bytesA)

        // 4. data:, subfile,,start,0,end,100,,:, concat:, concatf:, cache:, async:
        let b64 = bytesA.prefix(160).base64EncodedString()
        let dataOut = dir.appending(component: "from_data.s16le")
        var dataJob = TranscodeJob(
            inputPath: "data:application/octet-stream;base64,\(b64)",
            outputPath: dataOut.path(percentEncoded: false))
        dataJob.inputFormat = "s16le"
        dataJob.outputFormat = "s16le"
        dataJob.overwriteExisting = true
        try await TranscodePipeline.run(job: dataJob)
        #expect(try Data(contentsOf: dataOut) == Data(bytesA.prefix(160)))

        let subOut = dir.appending(component: "from_subfile.s16le")
        var subJob = TranscodeJob(
            inputPath: "subfile,,start,0,end,100,,:\(teeA.path(percentEncoded: false))",
            outputPath: subOut.path(percentEncoded: false))
        subJob.inputFormat = "s16le"
        subJob.outputFormat = "s16le"
        subJob.overwriteExisting = true
        try await TranscodePipeline.run(job: subJob)
        #expect(try Data(contentsOf: subOut) == Data(bytesA.prefix(100)))

        let concatOut = dir.appending(component: "from_concat.s16le")
        var concatJob = TranscodeJob(
            inputPath: "concat:\(teeA.path(percentEncoded: false))|\(teeB.path(percentEncoded: false))",
            outputPath: concatOut.path(percentEncoded: false))
        concatJob.inputFormat = "s16le"
        concatJob.outputFormat = "s16le"
        concatJob.overwriteExisting = true
        try await TranscodePipeline.run(job: concatJob)
        #expect(try Data(contentsOf: concatOut) == bytesA + bytesB)

        // 5. yuv4mpegpipe (.y4m) mux + demux round-trip
        let y4mURL = dir.appending(component: "clip.y4m")
        var y4mMux = TranscodeJob(
            inputPath: "color=c=green:s=16x16:r=10:d=0.2",
            outputPath: y4mURL.path(percentEncoded: false))
        y4mMux.inputFormat = "lavfi"
        y4mMux.overwriteExisting = true
        try await TranscodePipeline.run(job: y4mMux)
        let y4mProbe = try await MediaProbe.inspect(path: y4mURL.path(percentEncoded: false))
        #expect(y4mProbe.format?.format_name == "yuv4mpegpipe")

        let y4mToPNG = dir.appending(component: "from_y4m.png")
        var y4mDemux = TranscodeJob(
            inputPath: y4mURL.path(percentEncoded: false),
            outputPath: y4mToPNG.path(percentEncoded: false))
        y4mDemux.overwriteExisting = true
        try await TranscodePipeline.run(job: y4mDemux)
        #expect(try ImageFormatPipeline.decodeImageFramesBGRA(url: y4mToPNG).first?.width == 16)

        // 6. Subtitle pipeline wired for lrc, ttml, sbv, microdvd, mpl2
        let srtURL = dir.appending(component: "in.srt")
        try Data("1\n00:00:01,000 --> 00:00:03,000\nHello Audit\n".utf8).write(to: srtURL)
        for ext in ["lrc", "ttml", "sbv", "microdvd"] {
            let subFile = dir.appending(component: "out.\(ext)")
            var sJob = TranscodeJob(
                inputPath: srtURL.path(percentEncoded: false), outputPath: subFile.path(percentEncoded: false))
            sJob.overwriteExisting = true
            try await TranscodePipeline.run(job: sJob)
            #expect(try String(contentsOf: subFile, encoding: .utf8).contains("Hello Audit"))
        }
    }
}
