import Foundation
import Testing

@testable import SwiftFFmpegCore

@Suite("Filter Expressions, Tokenizer & Strict CLI Parsing")
struct ExpressionAndCLITests {
    @Test("FilterGraphTokenizer splits filters preserving parentheses, quotes, and escapes")
    func tokenizerSplitting() {
        let items = FilterGraphTokenizer.splitTopLevel(
            "scale=w=if(gt(iw,640),640,iw):h=-2,drawbox=x=10:y=10:w=20:h=20:color='red@0.5':t=fill,eq=gamma=1.8",
            delimiter: ","
        )
        #expect(items.count == 3)
        #expect(items[0] == "scale=w=if(gt(iw,640),640,iw):h=-2")

        let (name, argsStr) = FilterGraphTokenizer.splitFilterSpec(items[0])
        #expect(name == "scale")
        let (_, kv) = FilterGraphTokenizer.parseArgs(argsStr)
        #expect(kv["w"] == "if(gt(iw,640),640,iw)")
        #expect(kv["h"] == "-2")

        let chains = FilterGraphTokenizer.splitTopLevel(
            "[0:v]scale=32:24[v0];[v0][1:v]overlay=x=min(10,W-w):enable='between(t,0,2)'", delimiter: ";")
        #expect(chains.count == 2)
    }

    @Test("FilterExprEvaluator evaluates math, conditionals, overlay & video variables")
    func expressionEvaluation() throws {
        let vCtx = FilterExpr.Context.videoFilter(
            inWidth: 1280, inHeight: 720, outWidth: 640, outHeight: 360, timeSeconds: 1.5, frameIndex: 45)
        #expect(try FilterExprEvaluator.evaluate("iw/2", in: vCtx) == 640.0)
        #expect(try FilterExprEvaluator.evaluate("(iw-ow)/2", in: vCtx) == 320.0)
        #expect(
            try FilterExprEvaluator.evaluate("if(gt(iw,1000),clip(ih*0.5,100,500),ih)", in: vCtx) == 360.0
        )
        #expect(try FilterExprEvaluator.evaluate("between(t,1.0,2.0)", in: vCtx) == 1.0)
        #expect(try FilterExprEvaluator.evaluate("between(t,2.0,3.0)", in: vCtx) == 0.0)
        #expect(try FilterExprEvaluator.evaluate("isnan(1/0)", in: vCtx) == 1.0)
        #expect(try abs(FilterExprEvaluator.evaluate("sin(pi/2)", in: vCtx) - 1.0) < 1e-6)

        let oCtx = FilterExpr.Context.overlay(
            mainWidth: 640, mainHeight: 480, overlayWidth: 80, overlayHeight: 40, timeSeconds: 0.5)
        #expect(try FilterExprEvaluator.evaluate("W-w-10", in: oCtx) == 550.0)
        #expect(try FilterExprEvaluator.evaluate("H-h-20", in: oCtx) == 420.0)
    }

    @Test("FilterExprEvaluator enforces recursion depth and AST node caps")
    func expressionCaps() {
        let deep = String(repeating: "(", count: 70) + "1" + String(repeating: ")", count: 70)
        #expect(throws: FFmpegError.self) {
            _ = try FilterExpr.parse(deep)
        }

        let wide = Array(repeating: "1", count: 260).joined(separator: "+")
        #expect(throws: FFmpegError.self) {
            _ = try FilterExpr.parse(wide)
        }
    }

    @Test("CLIParser handles v0.4 flags and rejects unsupported/invalid arguments")
    func strictCLIValidation() throws {
        let cmd = try CLIParser.parse(arguments: [
            "swift-ffmpeg", "-y",
            "-stream_loop", "2", "-start_number", "10", "-i", "frame_%04d.png",
            "-c:v", "h264", "-crf", "23", "-preset", "fast", "-profile:v", "high", "-level", "4.1",
            "-movflags", "frag_keyframe+empty_moov", "-hls_segment_type", "fmp4", "-hls_list_size", "5",
            "-shortest", "out.mp4",
        ])
        guard case .transcode(let job) = cmd else {
            Issue.record("Expected transcode command")
            return
        }
        #expect(job.inputs[0].streamLoop == 2)
        #expect(job.inputs[0].startNumber == 10)
        #expect(job.videoProfile == "high")
        #expect(job.videoLevel == "4.1")
        #expect(job.preset == "fast")
        #expect(job.videoQuality != nil)
        #expect(job.fragmentedMP4 == true)
        #expect(job.hlsSegmentType == "fmp4")
        #expect(job.hlsListSize == 5)
        #expect(job.shortest == true)

        #expect(throws: FFmpegError.self) {
            _ = try CLIParser.parse(arguments: [
                "swift-ffmpeg", "-totally_unknown_flag", "in.mp4", "out.mp4",
            ])
        }
        #expect(throws: FFmpegError.self) {
            _ = try CLIParser.parse(arguments: ["swift-ffmpeg", "-i", "in.mp4", "out1.mp4", "out2.mp4"])
        }
        #expect(throws: FFmpegError.self) {
            _ = try CLIParser.parse(arguments: ["ffprobe", "-bogus_probe_flag", "in.mp4"])
        }

        let probeCmd = try CLIParser.parse(arguments: [
            "ffprobe", "-show_packets", "-show_frames", "-count_packets", "-count_frames",
            "-read_intervals", "0%+1.5", "in.mp4",
        ])
        guard case .probe(let pOpts) = probeCmd else {
            Issue.record("Expected probe command")
            return
        }
        #expect(pOpts.showPackets == true)
        #expect(pOpts.showFrames == true)
        #expect(pOpts.countPackets == true)
        #expect(pOpts.countFrames == true)
        #expect(pOpts.readIntervals == "0%+1.5")
    }

    @Test("Capabilities normalizes format aliases and reports accurate version")
    func capabilitiesTruthfulness() {
        #expect(Capabilities.version == "0.9.0")
        #expect(Capabilities.normalizeFormatAlias("mkv") == "matroska")
        #expect(Capabilities.normalizeFormatAlias("ts") == "mpegts")
        #expect(Capabilities.normalizeFormatAlias("m3u8") == "hls")
    }
}
