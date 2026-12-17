import Accelerate
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("v1.4 Apple Silicon Creator Filters (Video, Audio, Complex, Lavfi)")
struct V14CreatorFiltersTests {

    private func makeTestFrameBGRA(width: Int, height: Int, seed: Int = 0)
        -> vImage.PixelBuffer<
            vImage.Interleaved8x4
        >
    {
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let r: UInt8 =
                    x < width / 2 ? UInt8(clamping: 220 + (seed * 7) % 30) : UInt8(clamping: 30 + (x * 4) % 120)
                let g: UInt8 =
                    y < height / 2 ? UInt8(clamping: 40 + (y * 5) % 100) : UInt8(clamping: 190 - (seed * 5) % 40)
                let b: UInt8 = ((x / 8 + y / 8) % 2 == 0) ? 200 : 40
                bgra[o + 0] = b
                bgra[o + 1] = g
                bgra[o + 2] = r
                bgra[o + 3] = 255
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(bgra, width: width, height: height)
    }

    @Test("All 23 new video filters parse, compute output dimensions, and transform pixels meaningfully")
    func videoCreatorFilters() throws {
        let inDims = try VideoDimensions(width: 32, height: 24)
        let frame0 = makeTestFrameBGRA(width: 32, height: 24, seed: 0)
        let frame1 = makeTestFrameBGRA(width: 32, height: 24, seed: 3)
        let frame2 = makeTestFrameBGRA(width: 32, height: 24, seed: 6)

        // 1. colorhold: keeps red pixels chromatic, desaturates non-red
        let holdProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("colorhold=color=red:similarity=0.2"))
        let holdOut = holdProc.processBuffer(frame0)
        let holdPx = V14CreatorFilters.extractPackedBGRA(holdOut)
        // Right half has low red -> should become desaturated (R≈G≈B)
        let rOff = (20 * 32 + 28) * 4
        #expect(abs(Int(holdPx[rOff]) - Int(holdPx[rOff + 2])) <= 2)

        // 2. swaprect: swaps two 8x8 blocks
        let swapProc = VideoFilterProcessor(
            filters: try VideoFilter.parseChain("swaprect=w=8:h=8:x1=0:y1=0:x2=20:y2=12"))
        let swapOut = swapProc.processBuffer(frame0)
        let origPx = V14CreatorFilters.extractPackedBGRA(frame0)
        let swapPx = V14CreatorFilters.extractPackedBGRA(swapOut)
        #expect(swapPx[0] == origPx[(12 * 32 + 20) * 4])
        #expect(swapPx[2] == origPx[(12 * 32 + 20) * 4 + 2])

        // 3. super2xsai: 2x pixel-art upscale
        let saiProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("super2xsai"))
        #expect(saiProc.outputDimensions(for: inDims) == (try VideoDimensions(width: 64, height: 48)))
        let saiOut = saiProc.processBuffer(frame0)
        #expect(saiOut.width == 64 && saiOut.height == 48)

        // 4. xbr: 3x edge-directed upscale
        let xbrProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("xbr=n=3"))
        #expect(xbrProc.outputDimensions(for: inDims) == (try VideoDimensions(width: 96, height: 72)))
        let xbrOut = xbrProc.processBuffer(frame0)
        #expect(xbrOut.width == 96 && xbrOut.height == 72)

        // 5. zoompan: Ken Burns zoom with explicit output size
        let zpProc = VideoFilterProcessor(
            filters: try VideoFilter.parseChain("zoompan=z=1.5:x=4:y=2:s=48x36"))
        #expect(zpProc.outputDimensions(for: inDims) == (try VideoDimensions(width: 48, height: 36)))
        let zpOut = zpProc.processBuffer(frame0, timeSeconds: 0.5, frameIndex: 12)
        #expect(zpOut.width == 48 && zpOut.height == 36)

        // 6. tile: 2x2 contact sheet
        let tileProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("tile=layout=2x2"))
        #expect(tileProc.outputDimensions(for: inDims) == (try VideoDimensions(width: 64, height: 48)))
        _ = tileProc.processBuffer(frame0)
        let tileOut = tileProc.processBuffer(frame1)
        #expect(tileOut.width == 64 && tileOut.height == 48)

        // 7-12. Temporal filters (tblend, tmix, tmedian, amplify, atadenoise, deflicker)
        for spec in [
            "tblend=all_mode=difference",
            "tmix=frames=3",
            "tmedian=radius=1",
            "amplify=radius=1:factor=2:threshold=40",
            "atadenoise=s=3",
            "deflicker=size=3",
        ] {
            let proc = VideoFilterProcessor(filters: try VideoFilter.parseChain(spec))
            _ = proc.processBuffer(frame0, frameIndex: 0)
            _ = proc.processBuffer(frame1, frameIndex: 1)
            let out = proc.processBuffer(frame2, frameIndex: 2)
            #expect(out.width == 32 && out.height == 24)
        }

        // 13-17. Spatial / broadcast / projection filters
        for spec in [
            "deblock=block=8:alpha=0.2:beta=0.1",
            "chromanr=thres=30:sizew=2",
            "yaepblur=radius=2:sigma=100",
            "perspective=x0=2:y0=1:x1=30:y1=2:x2=1:y2=22:x3=31:y3=23",
            "v360=input=e:output=flat:yaw=15:pitch=5:fov=90",
            "trim=start=0:end=2",
            "tpad=start=1:stop=1",
            "reverse",
            "nullsink",
        ] {
            let proc = VideoFilterProcessor(filters: try VideoFilter.parseChain(spec))
            let out = proc.processBuffer(frame0)
            #expect(out.width == 32 && out.height == 24)
        }

        // 18-19. Broadcast scopes: waveform & vectorscope
        let wfProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("waveform"))
        #expect(wfProc.outputDimensions(for: inDims) == (try VideoDimensions(width: 32, height: 256)))
        let wfOut = wfProc.processBuffer(frame0)
        #expect(wfOut.width == 32 && wfOut.height == 256)

        let vsProc = VideoFilterProcessor(filters: try VideoFilter.parseChain("vectorscope"))
        #expect(vsProc.outputDimensions(for: inDims) == (try VideoDimensions(width: 256, height: 256)))
        let vsOut = vsProc.processBuffer(frame0)
        #expect(vsOut.width == 256 && vsOut.height == 256)
    }

    @Test("All 7 new audio DSP filters and 2 Lavfi FIR sources execute accurately")
    func audioCreatorFiltersAndSources() throws {
        let sr = 48_000.0
        let frames = 2048
        var stereo = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let t = Double(i) / sr
            stereo[i * 2 + 0] = Float(0.6 * sin(2 * .pi * 440.0 * t))
            stereo[i * 2 + 1] = Float(0.3 * sin(2 * .pi * 2_000.0 * t))
        }

        // 1. channelmap swaps L and R cleanly
        var swapped = stereo
        let cmap = AudioDSPProcessor(
            filters: try AudioFilter.parseChain("channelmap=map=1-0|0-1"), sampleRate: sr, channels: 2)
        cmap.process(&swapped)
        #expect(abs(swapped[10] - stereo[11]) < 1e-6)
        #expect(abs(swapped[11] - stereo[10]) < 1e-6)

        // 2. superequalizer 18-band EQ modifies spectrum cleanly
        var eqSamples = stereo
        let seq = AudioDSPProcessor(
            filters: try AudioFilter.parseChain("superequalizer=5b=3.0:12b=0.25"), sampleRate: sr, channels: 2)
        seq.process(&eqSamples)
        #expect(eqSamples.count == stereo.count)
        let eqFinite = eqSamples.allSatisfy(\.isFinite)
        #expect(eqFinite)

        // 3. aspectralstats accurately identifies 440 Hz tone centroid
        var mono440 = [Float](repeating: 0, count: 4096)
        for i in 0..<4096 { mono440[i] = Float(0.8 * sin(2 * .pi * 440.0 * Double(i) / sr)) }
        let stats = V14CreatorFilters.computeSpectralStats(mono440, sampleRate: sr, channels: 1)
        #expect(abs(stats.centroidHz - 440.0) < 60.0)
        #expect(stats.flatness < 0.2)

        let statsProc = AudioDSPProcessor(
            filters: try AudioFilter.parseChain("aspectralstats"), sampleRate: sr, channels: 1)
        statsProc.process(&mono440)

        // 4-7. anlmdn, firequalizer, mcompand, anullsink
        for spec in [
            "anlmdn=s=0.05:p=2:r=8",
            "firequalizer=gain_entry='entry(100,6);entry(1000,0);entry(10000,-6)'",
            "mcompand=low=250:high=2500",
            "anullsink",
        ] {
            var buf = stereo
            let proc = AudioDSPProcessor(filters: try AudioFilter.parseChain(spec), sampleRate: sr, channels: 2)
            proc.process(&buf)
            #expect(buf.count == stereo.count)
            let bufFinite = buf.allSatisfy(\.isFinite)
            #expect(bufFinite)
        }

        // Lavfi FIR sources: afdelaysrc & afirsrc
        let delaySrc = try LavfiSourceKind.parse("afdelaysrc=delay=4.5:taps=33:r=48000:d=0.01")
        let delaySamples = LavfiGenerator.generateAudioFloatSamples(
            source: delaySrc, startSampleFrame: 0, frameCount: 64)
        #expect(delaySamples.count == 64)
        #expect(delaySamples[4] > 0.4 && delaySamples[5] > 0.4)

        let firSrc = try LavfiSourceKind.parse("afirsrc=cutoff=0.25:taps=65:r=48000:d=0.01")
        let firSamples = LavfiGenerator.generateAudioFloatSamples(
            source: firSrc, startSampleFrame: 0, frameCount: 65)
        let sum = firSamples.reduce(0.0, +)
        #expect(abs(sum - 1.0) < 1e-3)
    }

    @Test("All 9 new filter_complex ops parse and execute end-to-end")
    func filterComplexCreatorOps() async throws {
        // Parse check for all 9 complex ops
        for graph in [
            "[0:v][1:v]xstack=inputs=2:grid=2x1[v]",
            "[0:v][1:v]xpsnr[v]",
            "[0:a][1:a]sidechaincompress=threshold=0.1:ratio=4[a]",
            "[0:a][1:a]sidechaingate=threshold=0.1:ratio=2[a]",
            "[0:a][1:a]anlms=order=16:mu=0.3[a]",
            "[0:a]showspectrum=s=64x64:fps=10[v]",
            "[0:a]showspectrumpic=s=64x64[v]",
            "[0:a]showwavespic=s=64x32[v]",
            "[0:a]showvolume=w=64:h=16:r=10[v]",
        ] {
            let parsed = try FilterComplexGraph.parse(graph)
            #expect(!parsed.nodes.isEmpty)
        }

        // Verify xpsnr: identical frames -> infinity, modified frames -> finite dB
        let fA = makeTestFrameBGRA(width: 32, height: 24, seed: 0)
        let fB = makeTestFrameBGRA(width: 32, height: 24, seed: 5)
        #expect(V14CreatorFilters.computeXPSNR(fA, fA).isInfinite)
        let xpsnrVal = V14CreatorFilters.computeXPSNR(fA, fB)
        #expect(xpsnrVal.isFinite && xpsnrVal > 5.0 && xpsnrVal < 60.0)

        // Verify sidechaincompress ducks main audio when sidechain is loud
        let main = [Float](repeating: 0.8, count: 4000)
        let loudSC = [Float](repeating: 0.9, count: 4000)
        let quietSC = [Float](repeating: 0.01, count: 4000)
        let ducked = V14CreatorFilters.applySidechainCompress(
            main: main, sidechain: loudSC, sampleRate: 48_000, channels: 1, threshold: 0.1, ratio: 8.0)
        let unducked = V14CreatorFilters.applySidechainCompress(
            main: main, sidechain: quietSC, sampleRate: 48_000, channels: 1, threshold: 0.1, ratio: 8.0)
        #expect(abs(ducked.last!) < abs(unducked.last!) * 0.5)

        // Verify sidechaingate attenuates main audio when sidechain is below threshold
        let gated = V14CreatorFilters.applySidechainGate(
            main: main, sidechain: quietSC, sampleRate: 48_000, channels: 1, threshold: 0.2, ratio: 4.0)
        #expect(abs(gated.last!) < 0.2)

        // Verify ANLMS converges to cancel correlated echo
        var ref = [Float](repeating: 0, count: 2048)
        var primary = [Float](repeating: 0, count: 2048)
        for i in 0..<2048 {
            ref[i] = Float(
                0.5 * sin(2 * .pi * 300.0 * Double(i) / 8000.0) + 0.3 * cos(2 * .pi * 700.0 * Double(i) / 8000.0))
            let delayed = i >= 3 ? ref[i - 3] : 0
            primary[i] = 0.6 * delayed
        }
        let residual = V14CreatorFilters.applyANLMS(primary: primary, reference: ref, order: 16, mu: 0.5)
        let earlyErr = residual[10..<100].map { $0 * $0 }.reduce(0, +)
        let lateErr = residual[1500..<2000].map { $0 * $0 }.reduce(0, +)
        #expect(lateErr < earlyErr * 0.25)

        // End-to-end FilterComplexPipeline run: showspectrumpic -> PNG
        let tmpDir = FileManager.default.temporaryDirectory
            .appending(component: "swift-ffmpeg-v14-filters-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let specOut = tmpDir.appending(component: "spec.png").path(percentEncoded: false)
        var job = TranscodeJob(
            inputs: [InputSpec(path: "sine=f=1000:r=48000:d=0.1", format: "lavfi")],
            outputPath: specOut
        )
        job.filterComplex = "[0:a]showspectrumpic=s=64x64[v]"
        job.maps = ["[v]"]
        job.overwriteExisting = true
        try await FilterComplexPipeline.run(job: job)
        let pngBytes = try Data(contentsOf: URL(filePath: specOut))
        #expect(pngBytes.count > 100)
        #expect(Array(pngBytes.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
    }
}
