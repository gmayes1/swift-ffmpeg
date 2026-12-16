import Accelerate
import Darwin
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.1 Complete Protocol Suite, 72+ New Filters, Lavfi Sources, Universal Codecs & Containers")
struct V11FullExpansionTests {

    @Test(
        "FFmpegProtocols covers fd, unix, concatf, async, SRTP, FTP, Gopher, Icecast, RTMPT, MMSH, IPFS, ProMPEG FEC & UDP-Lite"
    )
    func completeProtocolSuite() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v11-proto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // unix + fd round-trip
        let (fdA, fdB) = try FFmpegProtocols.createUnixSocketPair()
        defer {
            Darwin.close(fdA)
            Darwin.close(fdB)
        }
        let msg = Data("swift-ffmpeg-unix-fd".utf8)
        let written = try FFmpegProtocols.writeFileDescriptor(fdA, data: msg)
        #expect(written == msg.count)
        Darwin.shutdown(fdA, SHUT_WR)
        let received = try FFmpegProtocols.readFileDescriptor(fdB)
        #expect(received == msg)

        // concatf & async
        let p1 = dir.appendingPathComponent("part1.bin")
        let p2 = dir.appendingPathComponent("part2.bin")
        try Data("Hello ".utf8).write(to: p1)
        try Data("Swift!".utf8).write(to: p2)
        let listURL = dir.appendingPathComponent("list.txt")
        try "part1.bin\npart2.bin\n".write(to: listURL, atomically: true, encoding: .utf8)
        let concatData = try FFmpegProtocols.readConcatFile(listPath: listURL.path)
        #expect(String(decoding: concatData, as: UTF8.self) == "Hello Swift!")

        var asyncRead = Data()
        for try await chunk in FFmpegProtocols.readAsync(url: p1, chunkSize: 4) {
            asyncRead.append(chunk)
        }
        #expect(String(decoding: asyncRead, as: UTF8.self) == "Hello ")

        // SRTP RFC 3711 protect/unprotect
        let rtp = Data([0x80, 0x60, 0x00, 0x01, 0, 0, 0, 1, 0, 0, 0, 2]) + Data("media-payload".utf8)
        let mk = Data(repeating: 0x11, count: 16)
        let ak = Data(repeating: 0x22, count: 20)
        let srtp = try FFmpegProtocols.protectSRTP(rtpPacket: rtp, masterKey: mk, authKey: ak)
        #expect(srtp.count == rtp.count + 10)
        #expect(try FFmpegProtocols.unprotectSRTP(srtpPacket: srtp, masterKey: mk, authKey: ak) == rtp)

        // FTP PASV, Gopher, HTTPProxy, Icecast, RTMPT, MMSH, IPFS, ProMPEG FEC, UDPLite
        let pasv = try FFmpegProtocols.parseFTPPasvResponse("227 Entering Passive Mode (192,168,1,5,195,44).")
        #expect(pasv.host == "192.168.1.5" && pasv.port == 49964)
        #expect(String(decoding: FFmpegProtocols.buildGopherRequest(selector: "/video"), as: UTF8.self) == "/video\r\n")
        #expect(
            String(decoding: FFmpegProtocols.buildHTTPProxyConnect(host: "a.com", port: 443), as: UTF8.self).contains(
                "CONNECT a.com:443"))
        #expect(
            String(
                decoding: FFmpegProtocols.buildIcecastPutRequest(mount: "/live.mp3", host: "radio.local"), as: UTF8.self
            ).contains("PUT /live.mp3"))
        #expect(
            String(decoding: FFmpegProtocols.buildRTMPTRequest(command: "open", host: "live.local"), as: UTF8.self)
                .contains("POST /open/1"))
        #expect(
            String(decoding: FFmpegProtocols.buildMMSHRequest(path: "/stream", host: "mms.local"), as: UTF8.self)
                .contains("NSPlayer"))
        #expect(
            try FFmpegProtocols.resolveIPFSGatewayURL("ipfs://QmTest").absoluteString == "https://ipfs.io/ipfs/QmTest")
        #expect(
            try FFmpegProtocols.resolveIPFSGatewayURL("ipns://example.org").absoluteString
                == "https://ipfs.io/ipns/example.org")

        let fec = FFmpegProtocols.computeProMPEGFECParity(packets: [Data([0xAA, 0x55]), Data([0xFF, 0x0F])])
        #expect(fec == Data([0x55, 0x5A]))
        #expect(FFmpegProtocols.buildUDPLiteHeader(srcPort: 5000, dstPort: 5004, checksumCoverage: 8).count == 8)
    }

    @Test("v1.1 Lavfi sources, 27 video filters, and 27 audio filters execute cleanly")
    func v11FiltersAndLavfi() throws {
        // Lavfi video & audio sources
        var buf: [UInt8] = []
        for name in [
            "mandelbrot", "sierpinski", "zoneplate", "gradients", "colorchart", "pal75bars", "smptehdbars", "allrgb",
            "nullsrc",
        ] {
            let src = try LavfiSourceKind.parse("\(name)=size=16x16:rate=10:duration=0.1")
            LavfiGenerator.renderVideoFrameRGBA(source: src, frameIndex: 1, into: &buf)
            #expect(buf.count == 16 * 16 * 4)
        }
        for spec in ["aevalsrc=exprs=sin(2*pi*440*t):s=8000:d=0.1", "sinc=r=8000:d=0.1", "hilbert=r=8000:d=0.1"] {
            let src = try LavfiSourceKind.parse(spec)
            let samples = LavfiGenerator.generateAudioFloatSamples(source: src, startSampleFrame: 0, frameCount: 64)
            #expect(samples.count == 64)
        }

        // Video filters
        let vf = try VideoFilter.parseChain(
            "median,cas=0.5,scharr,convolution,inflate,deflate,limiter=min=10:max=245,colorcontrast=rc=0.1,colorize=hue=120:saturation=0.3,colortemperature=4500,vibrance=0.4,scroll=h=0.1:v=0.1,swapuv,drawgrid=w=4:h=4:t=1:c=red,bilateral,hqdn3d,bwdif,signalstats,cropdetect,blackdetect,blurdetect,copy,setdar,setsar,showinfo,weave,separatefields"
        )
        let vProc = VideoFilterProcessor(filters: vf)
        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 16, height: 16)
        let dims = pb.withUnsafeBuffer { ro -> (Int, Int) in
            let out = vProc.processBGRA(ro)
            return (out.width, out.height)
        }
        #expect(dims.0 == 16 && dims.1 == 16)

        // Audio filters
        let af = try AudioFilter.parseChain(
            "acopy,adenorm,aderivative,aintegral,adelay=10,astats,asubcut=20,asupercut=18000,asuperpass=centerf=1000,asuperstop=centerf=2000,atilt=slope=0.2,aemphasis=mode=reproduction,adrc=transfer=0.8,adeclip=t=0.9,apsyclip=level_in=1.1,aphaseshift=shift=0.5,afreqshift=10,adecorrelate,aeval=x*0.9,apad,atrim,aloop,asetrate,asetpts,asettb,asetnsamples,ashowinfo"
        )
        let dsp = AudioDSPProcessor(filters: af, sampleRate: 48_000, channels: 2)
        var samples = [Float](repeating: 0.2, count: 4096)
        dsp.process(&samples)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)
    }

    @Test("UniversalCodecs & UniversalContainersAndSubtitles round-trip cleanly")
    func universalCodecsAndContainers() async throws {
        // DFPWM, Float16, Zork, DPCM, S302M, Broadcast packed video, Zlib, HDR, PHM
        let pcm8: [Int8] = [0, 32, 64, 96, 64, 32, 0, -32, -64, -96, -64, -32, 0, 0, 0, 0]
        #expect(UniversalCodecs.decodeDFPWM(UniversalCodecs.encodeDFPWM(pcm8)).count == 16)

        let flts: [Float] = [-1.0, -0.5, 0.0, 0.5, 1.0]
        #expect(UniversalCodecs.decodeFloat16LE(UniversalCodecs.encodeFloat16LE(flts)) == flts)
        #expect(UniversalCodecs.decodePCMZork(Data([0x05, 0x85])) == [5, -5])
        #expect(UniversalCodecs.decodeSDX2DPCM(Data([0x04, 0x05])).count == 2)
        #expect(UniversalCodecs.decodeXanDPCM(Data([0x00, 0x00, 0x08, 0x04])).count == 2)
        #expect(UniversalCodecs.unpackS302M16Bit(Data([0, 0, 0, 0, 0xAA, 0x55, 0, 0, 0])).count == 1)

        let yuv: [UInt8] = [100, 128, 140, 200, 110, 130]
        #expect(UniversalCodecs.unpackV308(UniversalCodecs.packV308(yuv444: yuv)) == yuv)
        #expect(UniversalCodecs.unpackV410(UniversalCodecs.packV410(y: 512, u: 256, v: 768)) == (512, 256, 768))
        #expect(UniversalCodecs.unpackR210(UniversalCodecs.packR210(r: 900, g: 500, b: 100)) == (900, 500, 100))

        let raw = Data(repeating: 0x5A, count: 256)
        let compressed = try UniversalCodecs.compressZlib(raw)
        #expect(try UniversalCodecs.decompressZlib(compressed, expectedSize: 256) == raw)
        #expect(
            UniversalCodecs.encodeRadianceHDR(width: 1, height: 1, rgbFloat: [1.0, 0.5, 0.25]).starts(
                with: Data("#?RADIANCE".utf8)))
        #expect(
            UniversalCodecs.encodePHM(width: 1, height: 1, rgbFloat: [1.0, 0.5, 0.25]).starts(with: Data("PH\n".utf8)))

        // ffmetadata, crc, framecrc, MPL2, and signature-probed containers
        let doc = UniversalContainersAndSubtitles.FFMetadataDocument(
            tags: ["title": "SwiftFFmpeg", "artist": "Apple Silicon"],
            chapters: [.init(timebase: "1/1000", start: 0, end: 5000, tags: ["title": "Intro"])]
        )
        let serialized = UniversalContainersAndSubtitles.serializeFFMetadata(doc)
        #expect(UniversalContainersAndSubtitles.parseFFMetadata(serialized) == doc)
        #expect(UniversalContainersAndSubtitles.formatCRCLine(Data("abc".utf8)).hasPrefix("CRC=0x"))
        #expect(
            UniversalContainersAndSubtitles.formatFrameCRCLine(
                streamIndex: 0, dts: 0, pts: 0, duration: 1, data: Data([1, 2, 3])
            ).contains("0x"))
        #expect(UniversalContainersAndSubtitles.parseMPL2("[10][30]Hi\n").count == 1)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-ffmpeg-v11-cont-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for sig in UniversalContainersAndSubtitles.signatures {
            let fileURL = dir.appendingPathComponent("sample.\(sig.ext)")
            try Data(sig.magic + [0, 0, 0, 0]).write(to: fileURL)
            let probe = try await MediaProbe.inspect(path: fileURL.path)
            #expect(probe.format?.format_name == sig.formatName)
        }
    }
}
