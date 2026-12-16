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

        case .rgbaToBgra:
            try RawPixelPipeline.convertRGBAToBGRA()

        case let .probe(options):
            let result = try await MediaProbe.inspect(options: options)
            let rendered = try result.render(format: options.outputFormat)
            FileHandle.standardOutput.write(Data(rendered.utf8))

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
          swift-ffmpeg remux <input> <output>
          swift-ffmpeg [input-options] -i <input> [output-options] <output>

        Common options:
          -version                 Show version and native Apple framework backend info
          -formats / -demuxers / -muxers
          -codecs / -decoders / -encoders
          -filters / -pix_fmts / -sample_fmts
          -f <fmt>                 Force input or output format (rawvideo, s16le, f32le, mov, mp4, m4a, wav, aiff, caf, png, jpg, null)
          -pix_fmt <fmt>           Pixel format (rgba, bgra, argb, abgr, rgb24, bgr24, gray, nv12, yuv420p)
          -s <WxH>                 Frame size (e.g. 1920x1080, hd720, hd1080)
          -r <fps>                 Frame rate
          -c:v <codec>             Video codec (copy, h264, hevc, prores, mjpeg, rawvideo)
          -c:a <codec>             Audio codec (copy, aac, alac, flac, opus, pcm_s16le, pcm_s24le, pcm_s32le, pcm_f32le)
          -b:v / -b:a <rate>       Video / audio bitrate (e.g. 2M, 192k)
          -ar <rate>               Audio sample rate
          -ac <channels>           Audio channels
          -vf <filters>            Video filtergraph (scale, crop, hflip, vflip, transpose, eq, gblur, boxblur, format, fps, null)
          -af <filters>            Audio filtergraph (volume, aresample, aformat, anull)
          -ss / -t / -to <time>    Seek start / duration / stop timestamp
          -map <spec>              Stream mapping (0, 0:v:0, 0:a:0, ...)
          -vn / -an / -sn          Disable video / audio / subtitles
          -frames:v <n>            Limit video frames written
          -y / -n                  Overwrite / never overwrite output files
        """
        print(usage)
    }

    private static func writeStderr(_ message: String) {
        FileHandle.standardError.write(Data(message.utf8))
    }
}
