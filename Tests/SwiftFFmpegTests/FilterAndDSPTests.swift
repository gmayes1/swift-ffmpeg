import AVFoundation
import Accelerate
import AudioToolbox
import CoreVideo
import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("Video Alpha, Expressions, Lavfi Sources & Audio DSP")
struct FilterAndDSPTests {
    @Test("Expression video filters, format=gray/yuv420p, gamma LUT, and sepia execute accurately")
    func videoFilterAccuracy() throws {
        let chain = try VideoFilter.parseChain(
            "scale=iw/2:-2,crop=iw/2:ih/2:(iw-ow)/2:(ih-oh)/2,drawbox=x=2:y=2:w=4:h=4:color=red@0.5:t=fill,eq=gamma=2.0,sepia,format=gray"
        )
        let proc = VideoFilterProcessor(filters: chain)
        #expect(!proc.isIdentity)

        let outDims = proc.outputDimensions(for: try VideoDimensions(width: 64, height: 48))
        #expect(outDims.width == 16)
        #expect(outDims.height == 12)

        let pb = try MediaWriterConfig.buildMutablePixelBuffer(width: 64, height: 48)
        let (outW, outH, allGray) = pb.withUnsafeBuffer { ro -> (Int, Int, Bool) in
            let grayPB = proc.processBGRA(ro, timeSeconds: 0.25, frameIndex: 1)
            var isGray = true
            grayPB.withUnsafeVImageBuffer { buf in
                guard let base = buf.data else { return }
                for y in 0..<grayPB.height {
                    let row = base.advanced(by: y * buf.rowBytes)
                    for x in 0..<grayPB.width {
                        let b = row.load(fromByteOffset: x * 4 + 0, as: UInt8.self)
                        let g = row.load(fromByteOffset: x * 4 + 1, as: UInt8.self)
                        let r = row.load(fromByteOffset: x * 4 + 2, as: UInt8.self)
                        if !(b == g && g == r) { isGray = false }
                    }
                }
            }
            return (grayPB.width, grayPB.height, isGray)
        }
        #expect(outW == 16 && outH == 12)
        #expect(allGray)
    }

    @Test("Straight BGRA alpha is preserved across scale and clipped overlay without halos")
    func straightAlphaPreservation() async throws {
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Build 16x16 PNG with transparent top half (alpha=0) and red bottom half (alpha=255)
        let alphaPB = vImage.PixelBuffer<vImage.Interleaved8x4>(width: 16, height: 16)
        alphaPB.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            for y in 0..<16 {
                let row = base.advanced(by: y * buf.rowBytes)
                for x in 0..<16 {
                    let off = x * 4
                    if y < 8 {
                        row.storeBytes(of: 0, toByteOffset: off + 0, as: UInt8.self)
                        row.storeBytes(of: 0, toByteOffset: off + 1, as: UInt8.self)
                        row.storeBytes(of: 0, toByteOffset: off + 2, as: UInt8.self)
                        row.storeBytes(of: 0, toByteOffset: off + 3, as: UInt8.self)
                    } else {
                        row.storeBytes(of: 0, toByteOffset: off + 0, as: UInt8.self)
                        row.storeBytes(of: 0, toByteOffset: off + 1, as: UInt8.self)
                        row.storeBytes(of: 255, toByteOffset: off + 2, as: UInt8.self)
                        row.storeBytes(of: 255, toByteOffset: off + 3, as: UInt8.self)
                    }
                }
            }
        }
        let pngURL = tempDir.appending(component: "alpha.png")
        let pngData = try VideoFilterProcessor(filters: []).encodeImage(
            from: alphaPB, formatExtension: "png")
        try pngData.write(to: pngURL)

        let decoded = try ImageFormatPipeline.decodeImageFramesBGRA(url: pngURL)[0]
        let scaled = VideoFilterProcessor(filters: try VideoFilter.parseChain("scale=32:32"))
            .processBuffer(decoded)
        scaled.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            // Top-left transparent row stays transparent
            #expect(base.load(fromByteOffset: 3, as: UInt8.self) == 0)
            // Bottom row remains opaque red
            let botRow = base.advanced(by: 30 * buf.rowBytes)
            #expect(botRow.load(fromByteOffset: 2, as: UInt8.self) == 255)
            #expect(botRow.load(fromByteOffset: 3, as: UInt8.self) == 255)
        }

        // Clipped negative overlay coordinate and DAG multi-step graph
        let compURL = tempDir.appending(component: "dag_overlay.png")
        var job = TranscodeJob(
            inputPath: "color=c=blue:s=32x32:r=5:d=0.2", outputPath: compURL.path(percentEncoded: false))
        job.inputs = [
            InputSpec(path: "color=c=blue:s=32x32:r=5:d=0.2", format: "lavfi"),
            InputSpec(path: pngURL.path(percentEncoded: false)),
        ]
        job.filterComplex = "[0:v]scale=32:32[bg];[bg][1:v]overlay=x=-4:y=0:enable='between(t,0,1)'"
        job.overwriteExisting = true
        try await TranscodePipeline.run(job: job)
        let compOut = try ImageFormatPipeline.decodeImageFramesBGRA(url: compURL)[0]
        compOut.withUnsafeVImageBuffer { buf in
            guard let base = buf.data else { return }
            // Top-left had transparent overlay so blue background shines through
            #expect(base.load(fromByteOffset: 0, as: UInt8.self) == 255)  // B
            #expect(base.load(fromByteOffset: 2, as: UInt8.self) == 0)  // R
        }
    }

    @Test("Lavfi testsrc2 & smptebars render distinct frames and Opus snapping + PCM formats work")
    func lavfiDistinctAndAudioPipeline() async throws {
        var fTest = [UInt8]()
        var fTest2 = [UInt8]()
        var fSMPTE = [UInt8]()
        let src1 = try LavfiSourceKind.parse("testsrc=s=32x24:r=10:d=0.2")
        let src2 = try LavfiSourceKind.parse("testsrc2=s=32x24:r=10:d=0.2")
        let src3 = try LavfiSourceKind.parse("smptebars=s=32x24:r=10:d=0.2")
        LavfiGenerator.renderVideoFrameRGBA(source: src1, frameIndex: 0, into: &fTest)
        LavfiGenerator.renderVideoFrameRGBA(source: src2, frameIndex: 0, into: &fTest2)
        LavfiGenerator.renderVideoFrameRGBA(source: src3, frameIndex: 0, into: &fSMPTE)
        #expect(fTest != fTest2)
        #expect(fTest != fSMPTE)
        #expect(fTest2 != fSMPTE)

        #expect(AudioPipeline.snapOpusSampleRate(44_100) == 48_000)
        #expect(AudioPipeline.snapOpusSampleRate(22_050) == 24_000)
        #expect(try AudioPipeline.resolveAudioCodecID(name: "pcm_f64le") == kAudioFormatLinearPCM)
        #expect(try AudioPipeline.resolveAudioCodecID(name: "pcm_mulaw") == kAudioFormatULaw)
        #expect(try AudioPipeline.resolveAudioCodecID(name: "aac_he") == kAudioFormatMPEG4AAC_HE)

        // Exact PCM frame count with -frames:a + atempo cascade & flush
        let tempDir = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pcmOut = tempDir.appending(component: "cascade.s16le")
        var aJob = TranscodeJob(
            inputPath: "sine=f=440:r=48000:c=2:d=0.5", outputPath: pcmOut.path(percentEncoded: false))
        aJob.inputFormat = "lavfi"
        aJob.outputFormat = "s16le"
        aJob.audioFilterGraph =
            "lowshelf=f=200:g=2,highshelf=f=4000:g=-2,allpass=f=1000,bandreject=f=60:w=2,acompressor=threshold=-20dB:ratio=3,alimiter=limit=0.9,volumedetect,atempo=4.0"
        aJob.maxAudioFrames = 1500
        aJob.overwriteExisting = true
        try await TranscodePipeline.run(job: aJob)
        // 1500 frames * 2 channels * 2 bytes (s16le) = 6000 bytes
        #expect(try Data(contentsOf: pcmOut).count == 1500 * 2 * 2)
    }
}
