import Darwin
import Dispatch
import Foundation
import SwiftFFmpegCore

@main
struct SwiftFFmpegCLI {
    static func main() async {
        let executableName =
            (CommandLine.arguments.first as NSString?)?.lastPathComponent ?? "swift-ffmpeg"
        do {
            let command = try CLIParser.parse(arguments: CommandLine.arguments)
            let level = resolveLogLevel(for: command)
            let context = DiagnosticContext(level: level)

            switch command {
            case .version(let toolName):
                print(Capabilities.renderVersion(toolName: toolName))

            case .help(let toolName):
                printUsage(toolName: toolName)

            case .formats(let demuxersOnly, let muxersOnly):
                print(Capabilities.renderFormats(demuxersOnly: demuxersOnly, muxersOnly: muxersOnly))

            case .codecs(let decodersOnly, let encodersOnly):
                print(Capabilities.renderCodecs(decodersOnly: decodersOnly, encodersOnly: encodersOnly))

            case .filters:
                print(Capabilities.renderFilters())

            case .pixelFormats:
                print(Capabilities.renderPixelFormats())

            case .sampleFormats:
                print(Capabilities.renderSampleFormats())

            case .protocols:
                print(Capabilities.renderProtocols())

            case .listCaptureDevices:
                print(CaptureAndPlayback.renderCaptureDeviceList())

            case .rgbaToBgra(let threads, _):
                try DiagnosticContext.$current.withValue(context) {
                    try RawPixelPipeline.convertRGBAToBGRA(threads: threads)
                }

            default:
                try await DiagnosticContext.$current.withValue(context) {
                    try await executeAsync(command)
                }
            }
        } catch let error as FFmpegError {
            let context = DiagnosticContext(level: parseFallbackLogLevel(CommandLine.arguments))
            if case .outputCancelledExisting = error {
                context.emit(.warning, error.localizedDescription)
            } else {
                context.emit(.error, prefix: executableName, error.localizedDescription)
            }
            exit(error.exitCode)
        } catch {
            let context = DiagnosticContext(level: parseFallbackLogLevel(CommandLine.arguments))
            context.emit(.error, prefix: executableName, error.localizedDescription)
            exit(1)
        }
    }

    private static func executeAsync(_ command: CLICommand) async throws {
        switch command {
        case .probe(let options):
            let result = try await MediaProbe.inspect(options: options)
            let rendered = try result.render(options: options)
            FileHandle.standardOutput.write(Data(rendered.utf8))

        case .play(let path, _):
            try await CaptureAndPlayback.playMedia(path: path)

        case .remux(let input, let output, let overwrite, _, _):
            try await RemuxPipeline.remux(input: input, output: output, overwrite: overwrite)

        case .transcode(let job):
            try await TranscodePipeline.run(job: job)

        default:
            break
        }
    }

    private static func resolveLogLevel(for command: CLICommand) -> LogLevel {
        switch command {
        case .rgbaToBgra(_, let level), .play(_, let level), .remux(_, _, _, _, let level):
            level
        case .probe(let opts):
            opts.logLevel
        case .transcode(let job):
            job.logLevel
        default:
            .info
        }
    }

    private static func parseFallbackLogLevel(_ args: [String]) -> LogLevel {
        for i in args.indices where (args[i] == "-v" || args[i] == "-loglevel") && i + 1 < args.count {
            if let lv = LogLevel(ffmpegValue: args[i + 1]) { return lv }
        }
        return .info
    }

    private static func printUsage(toolName: String) {
        if toolName == "ffprobe" || toolName == "probe" {
            let usage = """
                \(toolName) version \(Capabilities.version) (SwiftFFmpeg)
                Usage:
                  \(toolName) [options] <input>

                Options:
                  -v / -loglevel <lvl>     Set log verbosity (quiet, panic, fatal, error, warning, info, verbose, debug)
                  -print_format / -of <f>  Output format (json, compact, default, csv) with :noprint_wrappers=1:nokey=1
                  -show_format             Show container format information
                  -show_streams            Show stream information
                  -show_chapters           Show chapter entries
                  -show_packets            Show demuxed packet entries
                  -show_frames             Show decoded frame entries
                  -count_frames / -count_packets  Count frames/packets per stream
                  -select_streams <spec>   Select streams (e.g. v:0, a:0)
                  -show_entries <spec>     Filter output fields (e.g. stream=codec_name,width:format=duration)
                  -read_intervals <spec>   Limit packet/frame reading range (e.g. %+1.0, 0.5%1.5)
                  -formats / -codecs / -filters / -protocols
                """
            print(usage)
            return
        }

        if toolName == "ffplay" || toolName == "play" {
            let usage = """
                \(toolName) version \(Capabilities.version) (SwiftFFmpeg)
                Usage:
                  \(toolName) [options] <input>

                Options:
                  -v / -loglevel <lvl>     Set log verbosity
                  -nodisp / -autoexit      Headless audio/media playback controls
                """
            print(usage)
            return
        }

        let usage = """
            \(toolName) version \(Capabilities.version) (SwiftFFmpeg)
            Usage:
              swift-ffmpeg rgba-to-bgra [-threads N] < input.rgba > output.bgra
              swift-ffmpeg probe [options] <input>
              swift-ffmpeg play [options] <input>
              swift-ffmpeg remux [-y|-n] <input> <output>
              swift-ffmpeg [input-options] -i <input> ... [output-options] <output>

            Common options:
              -version                 Show version and native Apple framework backend info
              -formats / -demuxers / -muxers / -codecs / -decoders / -encoders / -filters / -protocols
              -f <fmt>                 Force format (rawvideo, lavfi, avfoundation, image2, matroska, webm, mpegts, hls, mov, mp4, m4a, wav, aiff, caf, gif, png, jpg, tiff, ppm, srt, webvtt, ass, null, s16le, f32le, ...)
              -pix_fmt <fmt>           Pixel format (rgba, bgra, argb, abgr, rgb24, bgr24, gray, nv12, yuv420p)
              -s <WxH>                 Frame size (e.g. 1920x1080, hd720, hd1080)
              -r <fps>                 Frame rate
              -start_number <n>        Image sequence start index
              -stream_loop <n>         Repeat input stream (-1 or count)
              -c:v / -c:a / -c:s       Video / audio / subtitle codec
              -b:v / -b:a <rate>       Video / audio bitrate (e.g. 2M, 192k)
              -crf / -q:v              Video quality factor
              -preset / -profile:v / -level   VideoToolbox preset / profile / level
              -ar / -ac                Audio sample rate / channels
              -vf / -af                Video / audio filtergraph
              -filter_complex / -lavfi Multi-input filtergraph
              -ss / -t / -to <time>    Seek start / duration / stop timestamp
              -frames:v / -frames:a    Limit video / audio output frame count
              -hls_time <sec>          HLS segment duration
              -hls_segment_type <type> mpegts or fmp4
              -hls_list_size <n>       Maximum playlist entries
              -movflags <flags>        +faststart or frag_keyframe+empty_moov
              -metadata <k=v>          Container metadata tag
              -threads <n>             Worker thread count
              -loglevel / -v <lvl>     Log level
              -map <spec>              Stream mapping
              -vn / -an / -sn          Disable video / audio / subtitles
              -shortest                Stop output when shortest stream ends
              -y / -n                  Overwrite / never overwrite output files
            """
        print(usage)
    }
}
