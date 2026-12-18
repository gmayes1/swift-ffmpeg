import Foundation

/// SwiftFFmpeg v1.7 — Pure-Swift parsers and serializers for all remaining FFmpeg 9.1
/// text subtitle & broadcast closed-caption formats:
/// `aqtitle`, `jacosub`, `mpsub`, `pjs`, `realtext`, `sami`, `stl`, `subviewer`, `subviewer1`,
/// `tedcaptions`, `vplayer`, `text`, `scc` (EIA-608), and `mcc` (CEA-708/608 CDP).
public enum V17SubtitleFormats {

    public static let v17SubtitleExtensions: Set<String> = [
        "aqt", "aqtitle", "jss", "jacosub", "mpsub", "pjs", "rt", "realtext",
        "smi", "sami", "stl", "subviewer", "subviewer1", "tedcaptions", "vplayer",
        "txt", "text", "scc", "mcc", "subrip", "ssa",
    ]

    // MARK: - 1. AQTitle (aqtitle)

    public static func parseAQTitle(_ raw: String, fps: Double = 25.0) -> [SubtitleCue] {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false
        ).map(String.init)
        var marks: [(frame: Int, text: String)] = []
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("-->>") {
                let numStr = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
                if let frame = Int(numStr) {
                    var bodyLines: [String] = []
                    i += 1
                    while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("-->>") {
                        let l = lines[i].trimmingCharacters(in: .whitespaces)
                        if !l.isEmpty { bodyLines.append(l) }
                        i += 1
                    }
                    marks.append((frame, bodyLines.joined(separator: "\n")))
                    continue
                }
            }
            i += 1
        }
        var cues: [SubtitleCue] = []
        for idx in 0..<marks.count {
            guard !marks[idx].text.isEmpty else { continue }
            let start = Double(marks[idx].frame) / max(1.0, fps)
            let end =
                idx + 1 < marks.count
                ? Double(marks[idx + 1].frame) / max(1.0, fps)
                : (start + 3.0)
            cues.append(SubtitleCue(startSeconds: start, endSeconds: max(start + 0.1, end), text: marks[idx].text))
        }
        return cues
    }

    // MARK: - 2. JACOsub (jacosub)

    public static func parseJACOsub(_ raw: String) -> [SubtitleCue] {
        var timerRes = 30.0
        var cues: [SubtitleCue] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                if line.uppercased().hasPrefix("#T") {
                    let rest = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                    if let t = Double(rest), t > 0 { timerRes = t }
                }
                continue
            }
            let parts = line.split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 3,
                let start = parseJACOsubTime(parts[0], timerRes: timerRes),
                let end = parseJACOsubTime(parts[1], timerRes: timerRes)
            else { continue }
            var text = parts[2]
            // Strip optional leading directive token (e.g. D, JL, JC)
            if let sp = text.firstIndex(of: " "), text[..<sp].allSatisfy({ $0.isUppercase || $0.isNumber }) {
                let prefix = String(text[..<sp])
                if ["D", "JL", "JC", "JR", "VB", "VT", "VM"].contains(prefix) {
                    text = String(text[text.index(after: sp)...])
                }
            }
            text = text.replacingOccurrences(of: "\\n", with: "\n")
            cues.append(SubtitleCue(startSeconds: start, endSeconds: end, text: text))
        }
        return cues
    }

    public static func serializeJACOsub(_ cues: [SubtitleCue]) -> String {
        var out = ["#T100", ""]
        for cue in cues {
            let s = formatJACOsubTime(cue.startSeconds)
            let e = formatJACOsubTime(cue.endSeconds)
            let txt = cue.text.replacingOccurrences(of: "\n", with: "\\n")
            out.append("\(s) \(e) \(txt)")
        }
        return out.joined(separator: "\n") + "\n"
    }

    private static func parseJACOsubTime(_ s: String, timerRes: Double) -> Double? {
        let dotParts = s.split(separator: ".")
        let hms = dotParts[0].split(separator: ":").compactMap { Int($0) }
        guard hms.count == 3 else { return nil }
        let frac = dotParts.count >= 2 ? (Double(dotParts[1]) ?? 0) / max(1.0, timerRes) : 0.0
        return Double(hms[0] * 3600 + hms[1] * 60 + hms[2]) + frac
    }

    private static func formatJACOsubTime(_ seconds: Double) -> String {
        let cs = max(0, Int((seconds * 100.0).rounded()))
        let h = cs / 360_000
        let m = (cs / 6_000) % 60
        let s = (cs / 100) % 60
        let f = cs % 100
        return String(format: "%d:%02d:%02d.%02d", h, m, s, f)
    }

    // MARK: - 3. MPlayer Subtitles (mpsub)

    public static func parseMPSub(_ raw: String) -> [SubtitleCue] {
        var fps: Double? = nil
        var currentTime = 0.0
        var cues: [SubtitleCue] = []
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false
        ).map(String.init)
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("FORMAT=") {
                let val = String(trimmed.dropFirst("FORMAT=".count)).trimmingCharacters(in: .whitespaces)
                if val.uppercased() == "TIME" {
                    fps = nil
                } else if let f = Double(val), f > 0 {
                    fps = f
                }
                i += 1
                continue
            }
            let nums = trimmed.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
            if nums.count == 2 {
                let delay = fps.map { nums[0] / $0 } ?? nums[0]
                let dur = fps.map { nums[1] / $0 } ?? nums[1]
                let start = currentTime + delay
                let end = start + dur
                currentTime = end
                i += 1
                var body: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    body.append(lines[i])
                    i += 1
                }
                if !body.isEmpty {
                    cues.append(SubtitleCue(startSeconds: start, endSeconds: end, text: body.joined(separator: "\n")))
                }
                continue
            }
            i += 1
        }
        return cues
    }

    // MARK: - 4. PJS (Phoenix Japanimation Society)

    public static func parsePJS(_ raw: String, fps: Double = 10.0) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(separator: ",", maxSplits: 2).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 3,
                let sFrame = Double(parts[0]),
                let eFrame = Double(parts[1])
            else { continue }
            let text = parts[2]
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .replacingOccurrences(of: "|", with: "\n")
            cues.append(SubtitleCue(startSeconds: sFrame / fps, endSeconds: eFrame / fps, text: text))
        }
        return cues
    }

    // MARK: - 5. RealText (realtext)

    public static func parseRealText(_ raw: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let pattern = #"<time\s+begin="([^"]+)"(?:\s+end="([^"]+)")?[^>]*/?>([^<]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let ns = normalized as NSString
        let matches = regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
        for (idx, m) in matches.enumerated() {
            let beginStr = ns.substring(with: m.range(at: 1))
            let endStr = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            let text = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let start = CLIParser.parseTimestamp(beginStr) else { continue }
            var end = endStr.flatMap { CLIParser.parseTimestamp($0) }
            if end == nil && idx + 1 < matches.count {
                let nextBegin = ns.substring(with: matches[idx + 1].range(at: 1))
                end = CLIParser.parseTimestamp(nextBegin)
            }
            cues.append(SubtitleCue(startSeconds: start, endSeconds: end ?? (start + 3.0), text: text))
        }
        return cues
    }

    // MARK: - 6. SAMI (sami)

    public static func parseSAMI(_ raw: String) -> [SubtitleCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let pattern = #"<SYNC\s+Start\s*=\s*(\d+)\s*>([\s\S]*?)(?=<SYNC\s+Start|</BODY|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let ns = normalized as NSString
        let matches = regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
        var entries: [(start: Double, text: String)] = []
        for m in matches {
            guard let ms = Double(ns.substring(with: m.range(at: 1))) else { continue }
            var body = ns.substring(with: m.range(at: 2))
            body = body.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            body = body.replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            body = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            body = body.replacingOccurrences(of: "&nbsp;", with: "")
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            entries.append((ms / 1000.0, body))
        }
        var cues: [SubtitleCue] = []
        for idx in 0..<entries.count {
            guard !entries[idx].text.isEmpty else { continue }
            let end = idx + 1 < entries.count ? entries[idx + 1].start : (entries[idx].start + 3.0)
            cues.append(SubtitleCue(startSeconds: entries[idx].start, endSeconds: end, text: entries[idx].text))
        }
        return cues
    }

    // MARK: - 7. Spruce Subtitle Format (stl)

    public static func parseSTL(_ raw: String, fps: Double = 25.0) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") || line.hasPrefix("$") { continue }
            let parts = line.split(separator: ",", maxSplits: 2).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 3,
                let start = parseSMPTEFrames(parts[0], fps: fps),
                let end = parseSMPTEFrames(parts[1], fps: fps)
            else { continue }
            let text = parts[2].replacingOccurrences(of: "|", with: "\n")
            cues.append(SubtitleCue(startSeconds: start, endSeconds: end, text: text))
        }
        return cues
    }

    private static func parseSMPTEFrames(_ tc: String, fps: Double) -> Double? {
        let sep = tc.replacingOccurrences(of: ";", with: ":")
        let parts = sep.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 4 else { return nil }
        return Double(parts[0] * 3600 + parts[1] * 60 + parts[2]) + Double(parts[3]) / max(1.0, fps)
    }

    // MARK: - 8 & 9. SubViewer & SubViewer1

    public static func parseSubViewer(_ raw: String) -> [SubtitleCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        for block in blocks {
            let lines = block.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard lines.count >= 2 else { continue }
            let times = lines[0].split(separator: ",").map(String.init)
            guard times.count == 2,
                let start = CLIParser.parseTimestamp(times[0]),
                let end = CLIParser.parseTimestamp(times[1])
            else { continue }
            let text = lines.dropFirst().joined(separator: "\n").replacingOccurrences(of: "[br]", with: "\n")
            cues.append(SubtitleCue(startSeconds: start, endSeconds: end, text: text))
        }
        return cues
    }

    public static func parseSubViewer1(_ raw: String) -> [SubtitleCue] {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        var cues: [SubtitleCue] = []
        var pendingStart: Double?
        var pendingText = ""
        for line in lines {
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let inner = String(line.dropFirst().dropLast())
                if let ts = CLIParser.parseTimestamp(inner) {
                    if let s = pendingStart, !pendingText.isEmpty {
                        cues.append(SubtitleCue(startSeconds: s, endSeconds: ts, text: pendingText))
                        pendingStart = nil
                        pendingText = ""
                    } else {
                        pendingStart = ts
                    }
                }
            } else if pendingStart != nil && !line.isEmpty {
                let cleaned = line.replacingOccurrences(of: "|", with: "\n")
                pendingText = pendingText.isEmpty ? cleaned : (pendingText + "\n" + cleaned)
            }
        }
        if let s = pendingStart, !pendingText.isEmpty {
            cues.append(SubtitleCue(startSeconds: s, endSeconds: s + 3.0, text: pendingText))
        }
        return cues
    }

    // MARK: - 10. TED Talks Captions (tedcaptions JSON)

    private struct TEDCaptionFile: Decodable {
        struct Entry: Decodable {
            let duration: Double
            let content: String
            let startTime: Double
        }
        let captions: [Entry]
    }

    public static func parseTEDCaptions(_ raw: String) -> [SubtitleCue] {
        guard let data = raw.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(TEDCaptionFile.self, from: data)
        else { return [] }
        return decoded.captions.map { entry in
            let s = entry.startTime / 1000.0
            let e = s + entry.duration / 1000.0
            return SubtitleCue(startSeconds: s, endSeconds: e, text: entry.content)
        }
    }

    // MARK: - 11. VPlayer (vplayer)

    public static func parseVPlayer(_ raw: String) -> [SubtitleCue] {
        var entries: [(start: Double, text: String)] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.count >= 9 else { continue }
            let idx8 = line.index(line.startIndex, offsetBy: 8)
            let timeStr = String(line[..<idx8])
            let sep = line[idx8]
            guard sep == ":" || sep == " ", let start = CLIParser.parseTimestamp(timeStr) else { continue }
            let text = String(line[line.index(after: idx8)...])
                .replacingOccurrences(of: "|", with: "\n")
                .trimmingCharacters(in: .whitespaces)
            entries.append((start, text))
        }
        var cues: [SubtitleCue] = []
        for i in 0..<entries.count {
            guard !entries[i].text.isEmpty else { continue }
            let end = i + 1 < entries.count ? entries[i + 1].start : (entries[i].start + 3.0)
            cues.append(SubtitleCue(startSeconds: entries[i].start, endSeconds: end, text: entries[i].text))
        }
        return cues
    }

    // MARK: - 12. Raw UTF-8 Text (text)

    public static func parsePlainText(_ raw: String) -> [SubtitleCue] {
        let lines = raw.split(whereSeparator: \.isNewline).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        return lines.enumerated().map { idx, line in
            SubtitleCue(startSeconds: Double(idx) * 3.0, endSeconds: Double(idx + 1) * 3.0, text: line)
        }
    }

    public static func serializePlainText(_ cues: [SubtitleCue]) -> String {
        cues.map { $0.text }.joined(separator: "\n") + "\n"
    }

    // MARK: - 13. Scenarist Closed Captions (scc) & EIA-608 Codec

    private static func addOddParity(_ byte: UInt8) -> UInt8 {
        let v = byte & 0x7F
        return (v.nonzeroBitCount % 2 == 0) ? (v | 0x80) : v
    }

    /// Encodes ASCII text into EIA-608 pop-on caption word pairs (with odd parity).
    public static func encodeEIA608Pairs(text: String) -> [UInt16] {
        var pairs: [UInt16] = [
            0x9420, 0x9420,  // RCL (Resume Caption Loading)
            0x94AE, 0x94AE,  // ENM (Erase Non-Displayed Memory)
            0x9470, 0x9470,  // PAC row 14 col 0
        ]
        let ascii = Array(text.replacingOccurrences(of: "\n", with: " ").utf8).map { b -> UInt8 in
            (b >= 0x20 && b <= 0x7E) ? b : 0x20
        }
        var i = 0
        while i < ascii.count {
            let b1 = addOddParity(ascii[i])
            let b2 = i + 1 < ascii.count ? addOddParity(ascii[i + 1]) : 0x80
            pairs.append((UInt16(b1) << 8) | UInt16(b2))
            i += 2
        }
        pairs.append(contentsOf: [0x942C, 0x942C, 0x942F, 0x942F])  // EDM + EOC (display!)
        return pairs
    }

    /// Decodes EIA-608 16-bit word pairs into printable ASCII text.
    public static func decodeEIA608Pairs(_ pairs: [UInt16]) -> String {
        var bytes: [UInt8] = []
        for w in pairs {
            let hi = UInt8((w >> 8) & 0x7F)
            let lo = UInt8(w & 0x7F)
            if hi < 0x20 { continue }  // Control code pair
            if hi >= 0x20 && hi <= 0x7E { bytes.append(hi) }
            if lo >= 0x20 && lo <= 0x7E { bytes.append(lo) }
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    public static func parseSCC(_ raw: String) -> [SubtitleCue] {
        var entries: [(time: Double, text: String)] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("Scenarist_SCC") { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 2, let ts = parseSMPTEFrames(parts[0], fps: 29.97) else { continue }
            let words = parts[1].split(whereSeparator: \.isWhitespace).compactMap { UInt16($0, radix: 16) }
            let text = decodeEIA608Pairs(words)
            entries.append((ts, text))
        }
        var cues: [SubtitleCue] = []
        for i in 0..<entries.count {
            guard !entries[i].text.isEmpty else { continue }
            let end = i + 1 < entries.count ? entries[i + 1].time : (entries[i].time + 3.0)
            cues.append(SubtitleCue(startSeconds: entries[i].time, endSeconds: end, text: entries[i].text))
        }
        return cues
    }

    public static func serializeSCC(_ cues: [SubtitleCue]) -> String {
        var out = ["Scenarist_SCC V1.0", ""]
        for cue in cues {
            let tcStart = formatSMPTETimecode(cue.startSeconds, fps: 30, dropFrame: true)
            let pairs = encodeEIA608Pairs(text: cue.text)
            let hex = pairs.map { String(format: "%04x", $0) }.joined(separator: " ")
            out.append("\(tcStart)\t\(hex)")
            out.append("")
            let tcEnd = formatSMPTETimecode(cue.endSeconds, fps: 30, dropFrame: true)
            out.append("\(tcEnd)\t942c 942c")
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    // MARK: - 14. MacCaption (mcc)

    public static func parseMCC(_ raw: String) -> [SubtitleCue] {
        var entries: [(time: Double, text: String)] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") || line.contains("=") || line.hasPrefix("File Format") {
                continue
            }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 2, let ts = parseSMPTEFrames(parts[0], fps: 29.97) else { continue }
            let expanded = expandMCCPayload(parts[1])
            // Extract EIA-608 pairs from CEA-708 CDP cc_data section (0x72 marker)
            var pairs: [UInt16] = []
            if let markerIdx = expanded.firstIndex(of: 0x72), markerIdx + 2 < expanded.count {
                let count = Int(expanded[markerIdx + 1] & 0x1F)
                var off = markerIdx + 2
                for _ in 0..<count where off + 2 < expanded.count {
                    let hdr = expanded[off]
                    if (hdr & 0x04) != 0 && (hdr & 0x03) == 0 {
                        pairs.append((UInt16(expanded[off + 1]) << 8) | UInt16(expanded[off + 2]))
                    }
                    off += 3
                }
            }
            let text = decodeEIA608Pairs(pairs)
            if !text.isEmpty { entries.append((ts, text)) }
        }
        var cues: [SubtitleCue] = []
        for i in 0..<entries.count {
            let end = i + 1 < entries.count ? entries[i + 1].time : (entries[i].time + 3.0)
            cues.append(SubtitleCue(startSeconds: entries[i].time, endSeconds: end, text: entries[i].text))
        }
        return cues
    }

    public static func serializeMCC(_ cues: [SubtitleCue]) -> String {
        var out = [
            "File Format=MacCaption_MCC V1.0",
            "Creation Program=SwiftFFmpeg",
            "Time Code Rate=30DF",
            "",
        ]
        var seq: UInt16 = 0
        for cue in cues {
            let tc = formatSMPTETimecode(cue.startSeconds, fps: 30, dropFrame: true)
            let pairs = encodeEIA608Pairs(text: cue.text)
            // Build SMPTE 334M / CEA-708 CDP packet with cc_data triplets
            let triplets = pairs.prefix(20).map { w in
                V17RemainingFilters.ClosedCaptionTriplet(
                    ccValid: true, ccType: 0, data1: UInt8(w >> 8), data2: UInt8(w & 0xFF))
            }
            var cdp: [UInt8] = [0x96, 0x69, 0x00, 0x4F, 0x43, UInt8(seq >> 8), UInt8(seq & 0xFF)]
            cdp.append(0x72)  // cc_data_id
            cdp.append(0xE0 | UInt8(triplets.count & 0x1F))
            for t in triplets { cdp.append(contentsOf: t.encodedBytes) }
            cdp.append(contentsOf: [0x74, UInt8(seq >> 8), UInt8(seq & 0xFF), 0x00])
            cdp[2] = UInt8(min(255, cdp.count))
            let sum = cdp.dropLast().reduce(0) { ($0 + Int($1)) & 0xFF }
            cdp[cdp.count - 1] = UInt8((256 - sum) & 0xFF)
            seq &+= 1
            let hex = cdp.map { String(format: "%02X", $0) }.joined()
            out.append("\(tc)\t\(hex)")
        }
        return out.joined(separator: "\n") + "\n"
    }

    private static func expandMCCPayload(_ token: String) -> [UInt8] {
        // MCC shorthand compression table (G..Z)
        var hex = ""
        for ch in token {
            switch ch {
            case "G": hex += "FA0000"
            case "H": hex += "FA0000FA0000"
            case "I": hex += "FA0000FA0000FA0000"
            case "O": hex += "FA0000FA0000FA0000FA0000"
            case "P": hex += "FB8080"
            case "Q": hex += "FC8080"
            case "R": hex += "FD8080"
            case "S": hex += "9669"
            case "T": hex += "6101"
            case "U": hex += "E1000000"
            case "Z": hex += "00"
            default: hex.append(ch)
            }
        }
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        while let next = hex.index(idx, offsetBy: 2, limitedBy: hex.endIndex) {
            if let b = UInt8(hex[idx..<next], radix: 16) { bytes.append(b) }
            idx = next
        }
        return bytes
    }

    private static func formatSMPTETimecode(_ seconds: Double, fps: Int, dropFrame: Bool) -> String {
        let totalFrames = max(0, Int((seconds * Double(fps)).rounded()))
        let ff = totalFrames % fps
        let totalSecs = totalFrames / fps
        let ss = totalSecs % 60
        let mm = (totalSecs / 60) % 60
        let hh = totalSecs / 3600
        let sep = dropFrame ? ";" : ":"
        return String(format: "%02d:%02d:%02d%@%02d", hh, mm, ss, sep, ff)
    }
}
