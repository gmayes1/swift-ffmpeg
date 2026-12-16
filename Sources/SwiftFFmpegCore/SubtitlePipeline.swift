import AVFoundation
import CoreMedia
import Foundation

public struct SubtitleCue: Equatable, Sendable {
    public let startSeconds: Double
    public let endSeconds: Double
    public let text: String

    public init(startSeconds: Double, endSeconds: Double, text: String) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
    }
}

public enum SubtitleDocument {
    public static func parse(url: URL) throws -> [SubtitleCue] {
        let content = try String(contentsOf: url, encoding: .utf8)
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "vtt": return parseSRTOrVTT(content)
        case "ass", "ssa": return parseASS(content)
        default: return parseSRTOrVTT(content)
        }
    }

    public static func render(_ cues: [SubtitleCue], format: String) -> String {
        switch format.lowercased() {
        case "vtt", "webvtt":
            var out = ["WEBVTT", ""]
            for cue in cues {
                out.append("\(formatTimestamp(cue.startSeconds, decimal: ".")) --> \(formatTimestamp(cue.endSeconds, decimal: "."))")
                out.append(cue.text)
                out.append("")
            }
            return out.joined(separator: "\n")

        case "ass", "ssa":
            var out = [
                "[Script Info]",
                "ScriptType: v4.00+",
                "",
                "[V4+ Styles]",
                "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding",
                "Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1",
                "",
                "[Events]",
                "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text",
            ]
            for cue in cues {
                let s = formatASSTimestamp(cue.startSeconds)
                let e = formatASSTimestamp(cue.endSeconds)
                let text = cue.text.replacingOccurrences(of: "\n", with: "\\N")
                out.append("Dialogue: 0,\(s),\(e),Default,,0,0,0,,\(text)")
            }
            return out.joined(separator: "\n") + "\n"

        default: // srt
            var out: [String] = []
            for (idx, cue) in cues.enumerated() {
                out.append("\(idx + 1)")
                out.append("\(formatTimestamp(cue.startSeconds, decimal: ",")) --> \(formatTimestamp(cue.endSeconds, decimal: ","))")
                out.append(cue.text)
                out.append("")
            }
            return out.joined(separator: "\n")
        }
    }

    private static func parseSRTOrVTT(_ raw: String) -> [SubtitleCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []

        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timingLine = lines[timingIndex]
            let sides = timingLine.components(separatedBy: "-->")
            guard sides.count == 2 else { continue }
            let startStr = sides[0].trimmingCharacters(in: .whitespaces)
            let endStr = sides[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
            guard let start = parseTimestamp(startStr), let end = parseTimestamp(endStr) else { continue }
            let text = lines[(timingIndex + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            cues.append(SubtitleCue(startSeconds: start, endSeconds: end, text: text))
        }
        return cues
    }

    private static func parseASS(_ raw: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("Dialogue:") else { continue }
            let body = trimmed.dropFirst("Dialogue:".count)
            let fields = body.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard fields.count == 10,
                  let start = parseTimestamp(fields[1]),
                  let end = parseTimestamp(fields[2]) else { continue }
            let text = fields[9].replacingOccurrences(of: "\\N", with: "\n")
            cues.append(SubtitleCue(startSeconds: start, endSeconds: end, text: text))
        }
        return cues
    }

    private static func parseTimestamp(_ text: String) -> Double? {
        let clean = text.replacingOccurrences(of: ",", with: ".")
        return CLIParser.parseTimestamp(clean)
    }

    private static func formatTimestamp(_ seconds: Double, decimal: String) -> String {
        let msTotal = max(0, Int((seconds * 1000.0).rounded()))
        let h = msTotal / 3_600_000
        let m = (msTotal % 3_600_000) / 60_000
        let s = (msTotal % 60_000) / 1000
        let ms = msTotal % 1000
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, decimal, ms)
    }

    private static func formatASSTimestamp(_ seconds: Double) -> String {
        let csTotal = max(0, Int((seconds * 100.0).rounded()))
        let h = csTotal / 360_000
        let m = (csTotal % 360_000) / 6000
        let s = (csTotal % 6000) / 100
        let cs = csTotal % 100
        return String(format: "%d:%02d:%02d.%02d", h, m, s, cs)
    }
}

public enum SubtitlePipeline {
    public static let subtitleExtensions: Set<String> = ["srt", "vtt", "webvtt", "ass", "ssa"]

    public static func run(job: TranscodeJob) async throws {
        let inURL = URL(filePath: job.inputPath)
        let inExt = (job.inputFormat ?? inURL.pathExtension).lowercased()
        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()

        let cues: [SubtitleCue]
        if subtitleExtensions.contains(inExt) {
            cues = try SubtitleDocument.parse(url: inURL)
        } else {
            cues = try await extractSubtitlesFromContainer(url: inURL)
        }

        let rendered = SubtitleDocument.render(cues, format: outExt)
        if job.outputPath == "-" || job.outputPath == "pipe:1" {
            FileHandle.standardOutput.write(Data(rendered.utf8))
            return
        }
        if FileManager.default.fileExists(atPath: job.outputPath) {
            switch job.overwriteExisting {
            case false: return
            case nil: throw FFmpegError.outputAlreadyExists(job.outputPath)
            case true: break
            }
        }
        try Data(rendered.utf8).write(to: URL(filePath: job.outputPath), options: .atomic)
    }

    private static func extractSubtitlesFromContainer(url: URL) async throws -> [SubtitleCue] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        guard let subTrack = tracks.first(where: { [.subtitle, .text, .closedCaption].contains($0.mediaType) }) else {
            throw FFmpegError.noMatchingStream("0:s:0")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: subTrack, outputSettings: nil)
        let provider = reader.outputProvider(for: output)
        try reader.start()

        var cues: [SubtitleCue] = []
        while let sample = try await provider.next() {
            let start = sample.presentationTimeStamp.seconds
            let dur = sample.duration.seconds
            let end = start + (dur.isFinite && dur > 0 ? dur : 2.0)
            let text = sample.withUnsafeSampleBuffer { cmBuf -> String? in
                guard let block = CMSampleBufferGetDataBuffer(cmBuf) else { return nil }
                var length = 0
                var ptr: UnsafeMutablePointer<CChar>?
                guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr) == noErr,
                      let ptr, length >= 2 else { return nil }
                // 3GPP tx3g starts with 2-byte big-endian text length
                let b0 = UInt8(bitPattern: ptr[0])
                let b1 = UInt8(bitPattern: ptr[1])
                let textLen = Int(b0) << 8 | Int(b1)
                if textLen > 0 && 2 + textLen <= length {
                    let bytes = UnsafeRawBufferPointer(start: ptr.advanced(by: 2), count: textLen)
                    return String(decoding: bytes, as: UTF8.self)
                }
                let raw = UnsafeRawBufferPointer(start: ptr, count: length)
                return String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            }
            if let text, !text.isEmpty {
                cues.append(SubtitleCue(startSeconds: start, endSeconds: end, text: text))
            }
        }
        return cues
    }
}
