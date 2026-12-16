import Darwin
import Foundation
import SwiftFFmpegCore

@main
struct SwiftFFmpegCLI {
    static func main() async {
        do {
            let command = try CLIParser.parse(arguments: CommandLine.arguments)
            try await execute(command)
        } catch let error as FFmpegError {
            writeStderr("swift-ffmpeg: \(error.localizedDescription)\n")
            exit(error.exitCode)
        } catch {
            writeStderr("swift-ffmpeg: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func execute(_ command: CLICommand) async throws {
        switch command {
        case let .version(toolName):
            print(Capabilities.renderVersion(toolName: toolName))

        case let .help(toolName):
            printUsage(toolName: toolName)

        case let .formats(demuxersOnly, muxersOnly):
            print(Capabilities.renderFormats(demuxersOnly: demuxersOnly, muxersOnly: muxersOnly))

        case let .codecs(decodersOnly, encodersOnly):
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

        case .rgbaToBgra:
            try RawPixelPipeline.convertRGBAToBGRA()

        case let .probe(options):
            let result = try await MediaProbe.inspect(options: options)
            let rendered = try result.render(options: options)
            FileHandle.standardOutput.write(Data(rendered.utf8))

        case let .play(path):
            try await CaptureAndPlayback.playMedia(path: path)

        case let .remux(input, output, overwrite):
            try await RemuxPipeline.remux(input: input, output: output, overwrite: overwrite)

        case let .transcode(job):
            try await TranscodePipeline.run(job: job)
        }
    }

    private static func printUsage(toolName: String) {
        let usage = """
        \(toolName) version \(Capabilities.version) (SwiftFFmpeg)
        Usage:
          swift-ffmpeg rgba-to-bgra < input.rgba > output.bgra
          swift-ffmpeg probe [options] <input>
          swift-ffmpeg play <input>
          swift-ffmpeg remux <input> <output>
          swift-ffmpeg [input-options] -i <input> ... [output-options] <output>

        Common options:
          -version                 Show version and native Apple framework backend info
          -formats / -demuxers / -muxers / -codecs / -decoders / -encoders / -filters / -protocols
          -f <fmt>                 Force format (rawvideo, lavfi, avfoundation, s16le, f32le, mov, mp4, mkv, mpegts, hls, gif, ppm, srt, webvtt, null)
          -pix_fmt <fmt>           Pixel format (rgba, bgra, argb, abgr, rgb24, bgr24, gray, nv12, yuv420p)
          -s <WxH>                 Frame size (e.g. 1920x1080, hd720, hd1080)
          -r <fps>                 Frame rate
          -c:v / -c:a / -c:s       Video / audio / subtitle codec
          -b:v / -b:a <rate>       Video / audio bitrate (e.g. 2M, 192k)
          -ar / -ac                Audio sample rate / channels
          -vf / -af                Video / audio filtergraph
          -filter_complex          Multi-input filtergraph (overlay, hstack, vstack, concat, amix)
          -ss / -t / -to <time>    Seek start / duration / stop timestamp
          -map <spec>              Stream mapping
          -vn / -an / -sn          Disable video / audio / subtitles
          -y / -n                  Overwrite / never overwrite output files
        """
        print(usage)
    }

    private static func writeStderr(_ message: String) {
        FileHandle.standardError.write(Data(message.utf8))
    }
}
