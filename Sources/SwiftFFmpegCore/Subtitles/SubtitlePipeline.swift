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
        case "vtt", "webvtt": return parseSRTOrVTT(content)
        case "ass", "ssa": return parseASS(content)
        case "lrc":
            let lines = AdditionalFormats.parseLRC(content)
            return lines.enumerated().map { idx, line in
                let end = idx + 1 < lines.count ? lines[idx + 1].timestampSeconds : (line.timestampSeconds + 3.0)
                return SubtitleCue(startSeconds: line.timestampSeconds, endSeconds: end, text: line.text)
            }
        case "microdvd", "sub":
            return V09Formats.parseMicroDVD(content).map { cue in
                SubtitleCue(
                    startSeconds: Double(cue.startFrame) / 25.0,
                    endSeconds: Double(cue.endFrame) / 25.0,
                    text: cue.text.replacingOccurrences(of: "|", with: "\n"))
            }
        case "mpl2":
            return UniversalContainersAndSubtitles.parseMPL2(content).map { cue in
                SubtitleCue(startSeconds: cue.startSec, endSeconds: cue.endSec, text: cue.text)
            }
        case "aqt", "aqtitle":
            return V17SubtitleFormats.parseAQTitle(content)
        case "jss", "jacosub":
            return V17SubtitleFormats.parseJACOsub(content)
        case "mpsub":
            return V17SubtitleFormats.parseMPSub(content)
        case "pjs":
            return V17SubtitleFormats.parsePJS(content)
        case "rt", "realtext":
            return V17SubtitleFormats.parseRealText(content)
        case "smi", "sami":
            return V17SubtitleFormats.parseSAMI(content)
        case "stl":
            return V17SubtitleFormats.parseSTL(content)
        case "subviewer":
            return V17SubtitleFormats.parseSubViewer(content)
        case "subviewer1":
            return V17SubtitleFormats.parseSubViewer1(content)
        case "tedcaptions":
            return V17SubtitleFormats.parseTEDCaptions(content)
        case "vplayer":
            return V17SubtitleFormats.parseVPlayer(content)
        case "txt", "text":
            return V17SubtitleFormats.parsePlainText(content)
        case "scc":
            return V17SubtitleFormats.parseSCC(content)
        case "mcc":
            return V17SubtitleFormats.parseMCC(content)
        default: return parseSRTOrVTT(content)
        }
    }

    public static func render(_ cues: [SubtitleCue], format: String) -> String {
        switch format.lowercased() {
        case "vtt", "webvtt":
            var out = ["WEBVTT", ""]
            for cue in cues {
                out.append(
                    "\(formatTimestamp(cue.startSeconds, decimal: ".")) --> \(formatTimestamp(cue.endSeconds, decimal: "."))"
                )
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

        case "lrc":
            let lines = cues.map { AdditionalFormats.LRCLine(timestampSeconds: $0.startSeconds, text: $0.text) }
            return AdditionalFormats.serializeLRC(lines)

        case "ttml":
            return V08Formats.serializeTTML(cues: cues.map { ($0.startSeconds, $0.endSeconds, $0.text) })

        case "sbv":
            return V10Formats.serializeSBV(
                cues.map { V10Formats.SBVCue(startSeconds: $0.startSeconds, endSeconds: $0.endSeconds, text: $0.text) })

        case "microdvd", "sub":
            let md = cues.map {
                V09Formats.MicroDVDCue(
                    startFrame: Int(($0.startSeconds * 25.0).rounded()),
                    endFrame: Int(($0.endSeconds * 25.0).rounded()),
                    text: $0.text.replacingOccurrences(of: "\n", with: "|"))
            }
            return V09Formats.serializeMicroDVD(md)

        case "jss", "jacosub":
            return V17SubtitleFormats.serializeJACOsub(cues)

        case "txt", "text":
            return V17SubtitleFormats.serializePlainText(cues)

        case "scc":
            return V17SubtitleFormats.serializeSCC(cues)

        case "mcc":
            return V17SubtitleFormats.serializeMCC(cues)

        default:  // srt / subrip
            var out: [String] = []
            for (idx, cue) in cues.enumerated() {
                out.append("\(idx + 1)")
                out.append(
                    "\(formatTimestamp(cue.startSeconds, decimal: ",")) --> \(formatTimestamp(cue.endSeconds, decimal: ","))"
                )
                out.append(cue.text)
                out.append("")
            }
            return out.joined(separator: "\n")
        }
    }

    private static func parseSRTOrVTT(_ raw: String) -> [SubtitleCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
            of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []

        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timingLine = lines[timingIndex]
            let sides = timingLine.components(separatedBy: "-->")
            guard sides.count == 2 else { continue }
            let startStr = sides[0].trimmingCharacters(in: .whitespaces)
            let endStr =
                sides[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)
                ?? ""
            guard let start = parseTimestamp(startStr), let end = parseTimestamp(endStr) else { continue }
            let text = lines[(timingIndex + 1)...].joined(separator: "\n").trimmingCharacters(
                in: .whitespacesAndNewlines)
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
                let end = parseTimestamp(fields[2])
            else { continue }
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
    public static let subtitleExtensions: Set<String> = [
        "srt", "subrip", "vtt", "webvtt", "ass", "ssa", "lrc", "ttml", "sbv", "microdvd", "mpl2",
        "aqt", "aqtitle", "jss", "jacosub", "mpsub", "pjs", "rt", "realtext",
        "smi", "sami", "stl", "subviewer", "subviewer1", "tedcaptions", "vplayer",
        "txt", "text", "scc", "mcc",
    ]

    public static func run(job: TranscodeJob) async throws {
        let inURL = URL(filePath: job.inputPath)
        let inExt = (job.inputFormat ?? inURL.pathExtension).lowercased()
        let outExt = (job.outputFormat ?? URL(filePath: job.outputPath).pathExtension).lowercased()

        let cues: [SubtitleCue]
        if subtitleExtensions.contains(inExt) {
            if job.inputFormat != nil && inURL.pathExtension.lowercased() != inExt {
                let content = try String(contentsOf: inURL, encoding: .utf8)
                let tmpURL = FileManager.default.temporaryDirectory.appending(component: "sub.\(inExt)")
                try Data(content.utf8).write(to: tmpURL)
                defer { try? FileManager.default.removeItem(at: tmpURL) }
                cues = try SubtitleDocument.parse(url: tmpURL)
            } else {
                cues = try SubtitleDocument.parse(url: inURL)
            }
        } else {
            cues = try await extractSubtitlesFromContainer(url: inURL)
        }

        let rendered = SubtitleDocument.render(cues, format: outExt)
        guard
            let dest = try OutputStaging.prepareDestination(
                path: job.outputPath, overwrite: job.overwriteExisting, allowPipe: true)
        else {
            FileHandle.standardOutput.write(Data(rendered.utf8))
            return
        }
        try await OutputStaging.stageAndPublish(to: dest, overwrite: job.overwriteExisting) { staged in
            try Data(rendered.utf8).write(to: staged, options: .atomic)
        }
    }

    public static func makeTx3gFormatDescription() -> CMFormatDescription? {
        let extensions: [CFString: Any] = [
            kCMTextFormatDescriptionExtension_DisplayFlags: NSNumber(value: Int32(0)),
            kCMTextFormatDescriptionExtension_BackgroundColor: [
                kCMTextFormatDescriptionColor_Red: NSNumber(value: UInt8(0)),
                kCMTextFormatDescriptionColor_Green: NSNumber(value: UInt8(0)),
                kCMTextFormatDescriptionColor_Blue: NSNumber(value: UInt8(0)),
                kCMTextFormatDescriptionColor_Alpha: NSNumber(value: UInt8(0)),
            ] as CFDictionary,
            kCMTextFormatDescriptionExtension_DefaultTextBox: [
                kCMTextFormatDescriptionRect_Top: NSNumber(value: Int16(0)),
                kCMTextFormatDescriptionRect_Left: NSNumber(value: Int16(0)),
                kCMTextFormatDescriptionRect_Bottom: NSNumber(value: Int16(100)),
                kCMTextFormatDescriptionRect_Right: NSNumber(value: Int16(640)),
            ] as CFDictionary,
            kCMTextFormatDescriptionExtension_DefaultStyle: [
                kCMTextFormatDescriptionStyle_StartChar: NSNumber(value: UInt16(0)),
                kCMTextFormatDescriptionStyle_EndChar: NSNumber(value: UInt16(0)),
                kCMTextFormatDescriptionStyle_Font: NSNumber(value: UInt16(1)),
                kCMTextFormatDescriptionStyle_FontFace: NSNumber(value: UInt8(0)),
                kCMTextFormatDescriptionStyle_FontSize: NSNumber(value: UInt8(18)),
                kCMTextFormatDescriptionStyle_ForegroundColor: [
                    kCMTextFormatDescriptionColor_Red: NSNumber(value: UInt8(255)),
                    kCMTextFormatDescriptionColor_Green: NSNumber(value: UInt8(255)),
                    kCMTextFormatDescriptionColor_Blue: NSNumber(value: UInt8(255)),
                    kCMTextFormatDescriptionColor_Alpha: NSNumber(value: UInt8(255)),
                ] as CFDictionary,
            ] as CFDictionary,
            kCMTextFormatDescriptionExtension_FontTable: [
                "1": "Sans-Serif"
            ] as CFDictionary,
            kCMTextFormatDescriptionExtension_HorizontalJustification: NSNumber(value: Int8(1)),
            kCMTextFormatDescriptionExtension_VerticalJustification: NSNumber(value: Int8(-1)),
        ]
        var desc: CMFormatDescription?
        CMFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            mediaType: kCMMediaType_Text,
            mediaSubType: kCMTextFormatType_3GText,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &desc
        )
        return desc
    }

    public static func makeTx3gSampleBuffer(
        text: String,
        startSeconds: Double,
        endSeconds: Double,
        formatDescription: CMFormatDescription
    ) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let utf8 = Array(text.utf8)
        let len = min(Int(UInt16.max), utf8.count)
        var payload = Data(capacity: 2 + len)
        payload.append(UInt8((len >> 8) & 0xff))
        payload.append(UInt8(len & 0xff))
        payload.append(contentsOf: utf8.prefix(len))

        var block: CMBlockBuffer?
        let total = payload.count
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: total,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: total,
                flags: 0,
                blockBufferOut: &block
            ) == noErr, let block
        else { return nil }

        let copyStatus = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: total)
        }
        guard copyStatus == noErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: max(0.1, endSeconds - startSeconds), preferredTimescale: 600),
            presentationTimeStamp: CMTime(seconds: max(0.0, startSeconds), preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sampleSize = total
        var sb: CMSampleBuffer?
        guard
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDescription,
                sampleCount: 1,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 1,
                sampleSizeArray: &sampleSize,
                sampleBufferOut: &sb
            ) == noErr, let sb
        else { return nil }
        return CMReadySampleBuffer(unsafeBuffer: sb)
    }

    private static func extractSubtitlesFromContainer(url: URL) async throws -> [SubtitleCue] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        guard
            let subTrack = tracks.first(where: {
                [.subtitle, .text, .closedCaption].contains($0.mediaType)
            })
        else {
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
                guard
                    CMBlockBufferGetDataPointer(
                        block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                        dataPointerOut: &ptr) == noErr,
                    let ptr, length >= 2
                else { return nil }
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
        try AssetReaderGuard.verifyCompleted(reader, context: "subtitle extraction")
        return cues
    }
}
