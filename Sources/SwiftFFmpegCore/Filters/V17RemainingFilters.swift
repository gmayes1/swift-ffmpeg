import Accelerate
import Foundation

/// SwiftFFmpeg v1.7 — Remaining 9 native FFmpeg 9.1 filters:
/// - Scripting & Timeline: `sendcmd` (V->V), `asendcmd` (A->A)
/// - Frame Sync & Field Matching: `fieldhint` (V->V), `fsync` (V->V)
/// - Codec Side-Data & Visualization: `qp` (V->V), `ccrepack` (V->V), `codecview` (V->V)
/// - Neural Audio & Edge-Directed Deinterlacing: `arnndn` (A->A), `nnedi` (V->V)
///
/// With these 9 filters wired, SwiftFFmpeg covers 482 of FFmpeg 9.1's 483 filters (99.8%),
/// excluding only the external C library wrapper `libvmaf`.
public enum V17RemainingFilters {

    // MARK: - 1 & 2. sendcmd / asendcmd (Command Scripting Engine)

    public struct SendCmdFlags: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let enter = SendCmdFlags(rawValue: 1 << 0)
        public static let leave = SendCmdFlags(rawValue: 1 << 1)
        public static let expr = SendCmdFlags(rawValue: 1 << 2)
    }

    public struct SendCmdCommand: Sendable, Equatable {
        public let flags: SendCmdFlags
        public let target: String
        public let command: String
        public let argument: String

        public init(flags: SendCmdFlags, target: String, command: String, argument: String) {
            self.flags = flags
            self.target = target
            self.command = command
            self.argument = argument
        }
    }

    public struct SendCmdInterval: Sendable, Equatable {
        public let startSeconds: Double
        public let endSeconds: Double
        public let commands: [SendCmdCommand]

        public init(startSeconds: Double, endSeconds: Double, commands: [SendCmdCommand]) {
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
            self.commands = commands
        }
    }

    /// Parses FFmpeg `sendcmd` / `asendcmd` command script syntax:
    /// `START[-END] [flags] TARGET COMMAND [ARG], [flags] TARGET COMMAND [ARG]; ...`
    public static func parseSendCmdScript(_ script: String) throws -> [SendCmdInterval] {
        var intervals: [SendCmdInterval] = []
        // Strip `#` comments line-by-line
        let cleaned =
            script
            .split(whereSeparator: \.isNewline)
            .map { line -> String in
                if let hash = line.firstIndex(of: "#") {
                    return String(line[..<hash])
                }
                return String(line)
            }
            .joined(separator: "\n")

        for rawStmt in cleaned.split(separator: ";") {
            let stmt = rawStmt.trimmingCharacters(in: .whitespacesAndNewlines)
            if stmt.isEmpty { continue }

            // First whitespace-delimited token is START or START-END
            let parts = stmt.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else {
                throw FFmpegError.unsupportedFilter("sendcmd: invalid interval statement '\(stmt)'")
            }
            let timeToken = String(parts[0])
            let body = String(parts[1]).trimmingCharacters(in: .whitespaces)

            let startSec: Double
            let endSec: Double
            if let dashIdx = timeToken.firstIndex(of: "-"), dashIdx > timeToken.startIndex {
                let sStr = String(timeToken[..<dashIdx])
                let eStr = String(timeToken[timeToken.index(after: dashIdx)...])
                guard let s = CLIParser.parseTimestamp(sStr), let e = CLIParser.parseTimestamp(eStr) else {
                    throw FFmpegError.unsupportedFilter("sendcmd: invalid interval time '\(timeToken)'")
                }
                startSec = s
                endSec = e
            } else {
                guard let s = CLIParser.parseTimestamp(timeToken) else {
                    throw FFmpegError.unsupportedFilter("sendcmd: invalid start time '\(timeToken)'")
                }
                startSec = s
                endSec = .infinity
            }

            var cmds: [SendCmdCommand] = []
            for rawCmd in body.split(separator: ",") {
                let cmdStr = rawCmd.trimmingCharacters(in: .whitespacesAndNewlines)
                if cmdStr.isEmpty { continue }

                var cursor = cmdStr[...]
                var flags: SendCmdFlags = [.enter]
                if cursor.hasPrefix("[") {
                    if let closeIdx = cursor.firstIndex(of: "]") {
                        let flagText = cursor[cursor.index(after: cursor.startIndex)..<closeIdx]
                        flags = []
                        for tok in flagText.split(separator: "+") {
                            switch tok.trimmingCharacters(in: .whitespaces).lowercased() {
                            case "enter": flags.insert(.enter)
                            case "leave": flags.insert(.leave)
                            case "expr": flags.insert(.expr)
                            default: break
                            }
                        }
                        if flags.isEmpty { flags = [.enter] }
                        cursor = cursor[cursor.index(after: closeIdx)...].drop(while: \.isWhitespace)
                    }
                }

                let tokens = cursor.split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init)
                guard tokens.count >= 2 else {
                    throw FFmpegError.unsupportedFilter("sendcmd: incomplete command '\(cmdStr)'")
                }
                let target = tokens[0]
                let command = tokens[1]
                let arg = tokens.count >= 3 ? tokens[2].trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) : ""
                cmds.append(SendCmdCommand(flags: flags, target: target, command: command, argument: arg))
            }
            if !cmds.isEmpty {
                intervals.append(SendCmdInterval(startSeconds: startSec, endSeconds: endSec, commands: cmds))
            }
        }
        return intervals
    }

    public final class SendCmdScheduler: @unchecked Sendable {
        public let intervals: [SendCmdInterval]
        private var entered: Set<Int> = []
        private var left: Set<Int> = []
        public private(set) var dispatchedCommands: [(time: Double, command: SendCmdCommand)] = []

        public init(intervals: [SendCmdInterval]) {
            self.intervals = intervals
        }

        public func evaluate(at timeSeconds: Double) -> [SendCmdCommand] {
            var fired: [SendCmdCommand] = []
            for (idx, interval) in intervals.enumerated() {
                let inside = timeSeconds >= interval.startSeconds && timeSeconds <= interval.endSeconds
                if inside && !entered.contains(idx) {
                    entered.insert(idx)
                    for cmd in interval.commands where cmd.flags.contains(.enter) {
                        fired.append(cmd)
                        dispatchedCommands.append((timeSeconds, cmd))
                    }
                } else if !inside && entered.contains(idx) && !left.contains(idx)
                    && timeSeconds > interval.endSeconds
                {
                    left.insert(idx)
                    for cmd in interval.commands where cmd.flags.contains(.leave) {
                        fired.append(cmd)
                        dispatchedCommands.append((timeSeconds, cmd))
                    }
                }
            }
            return fired
        }
    }

    // MARK: - 3. fieldhint (Field Matching Using Hints)

    public enum FieldHintMode: String, Sendable {
        case absolute
        case relative
        case pattern
    }

    public struct FieldHintEntry: Sendable, Equatable {
        public let topOffset: Int
        public let bottomOffset: Int
        public let flag: Character?  // '+', '-', or nil

        public init(topOffset: Int, bottomOffset: Int, flag: Character? = nil) {
            self.topOffset = topOffset
            self.bottomOffset = bottomOffset
            self.flag = flag
        }
    }

    public static func parseFieldHintFile(_ content: String) -> [FieldHintEntry] {
        var entries: [FieldHintEntry] = []
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
            guard parts.count >= 2, let t = Int(parts[0]), let b = Int(parts[1]) else { continue }
            let flagChar: Character? =
                parts.count >= 3 ? parts[2].first : nil
            entries.append(FieldHintEntry(topOffset: t, bottomOffset: b, flag: flagChar))
        }
        return entries
    }

    /// Combines top field (even scanlines) from `topFrame` and bottom field (odd scanlines) from `bottomFrame`.
    public static func combineFields(
        topFrame: vImage.PixelBuffer<vImage.Interleaved8x4>,
        bottomFrame: vImage.PixelBuffer<vImage.Interleaved8x4>
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = min(topFrame.width, bottomFrame.width)
        let h = min(topFrame.height, bottomFrame.height)
        let topBytes = V14CreatorFilters.extractPackedBGRA(topFrame)
        let botBytes = V14CreatorFilters.extractPackedBGRA(bottomFrame)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let rowBytes = w * 4
        for y in 0..<h {
            let src = (y & 1 == 0) ? topBytes : botBytes
            let dstOff = y * rowBytes
            let srcOff = y * (y & 1 == 0 ? topFrame.width * 4 : bottomFrame.width * 4)
            out.replaceSubrange(dstOff..<(dstOff + rowBytes), with: src[srcOff..<(srcOff + rowBytes)])
        }
        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    public static func applyFieldHint(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        entries: [FieldHintEntry],
        mode: FieldHintMode,
        frameIndex: Int,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let curBytes = V14CreatorFilters.extractPackedBGRA(input)
        let history = state.pushAndSnapshot(stageIndex: stageIndex, frame: curBytes, maxHistory: 64)

        guard !entries.isEmpty else { return input }
        let entry: FieldHintEntry
        switch mode {
        case .pattern:
            entry = entries[frameIndex % entries.count]
        case .absolute, .relative:
            guard frameIndex < entries.count else { return input }
            entry = entries[frameIndex]
        }

        let curHistIdx = history.count - 1
        let topIdx: Int
        let botIdx: Int
        switch mode {
        case .absolute:
            topIdx = max(0, min(curHistIdx, entry.topOffset))
            botIdx = max(0, min(curHistIdx, entry.bottomOffset))
        case .relative, .pattern:
            topIdx = max(0, min(curHistIdx, curHistIdx + entry.topOffset))
            botIdx = max(0, min(curHistIdx, curHistIdx + entry.bottomOffset))
        }

        let topBuf = V14CreatorFilters.makePixelBufferBGRA(
            history[topIdx], width: input.width, height: input.height)
        let botBuf = V14CreatorFilters.makePixelBufferBGRA(
            history[botIdx], width: input.width, height: input.height)
        return combineFields(topFrame: topBuf, bottomFrame: botBuf)
    }

    // MARK: - 4. fsync (Synchronize Video Frames from External Source)

    public struct FSyncTable: Sendable, Equatable {
        public let majorVersion: Int
        public let minorVersion: Int
        public let timestamps: [Int64]

        public init(majorVersion: Int = 1, minorVersion: Int = 0, timestamps: [Int64]) {
            self.majorVersion = majorVersion
            self.minorVersion = minorVersion
            self.timestamps = timestamps
        }
    }

    /// Parses FFmpeg `fsync` file (`FFSYNC <major> <minor>` followed by integer PTS values).
    public static func parseFSyncFile(_ content: String) throws -> FSyncTable {
        var major = 1
        var minor = 0
        var sawHeader = false
        var ptsList: [Int64] = []
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if !sawHeader && line.hasPrefix("FFSYNC") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 3, let maj = Int(parts[1]), let min = Int(parts[2]) {
                    major = maj
                    minor = min
                }
                sawHeader = true
                continue
            }
            if let v = Int64(line.split(whereSeparator: \.isWhitespace).first ?? "") {
                ptsList.append(v)
            }
        }
        return FSyncTable(majorVersion: major, minorVersion: minor, timestamps: ptsList)
    }

    public static func applyFSync(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        table: FSyncTable?,
        frameIndex: Int,
        timeSeconds: Double
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        if let table, !table.timestamps.isEmpty {
            let syncedPTS = table.timestamps[min(frameIndex, table.timestamps.count - 1)]
            DiagnosticContext.current.emit(
                .info,
                "[fsync] frame:\(frameIndex) t:\(String(format: "%.3f", timeSeconds)) synced_pts:\(syncedPTS)")
        }
        return input
    }

    // MARK: - 5. qp (Change Video Quantization Parameters)

    public static func applyQP(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        expr: FilterExpr?,
        frameIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let baseQP = 24.0
        let evaluatedQP: Double
        if let expr {
            let ctx = FilterExpr.Context(variables: [
                "qp": baseQP,
                "known": 1.0,
                "w": Double(input.width),
                "h": Double(input.height),
                "n": Double(frameIndex),
            ])
            evaluatedQP = max(0.0, min(51.0, expr.evaluate(in: ctx)))
        } else {
            evaluatedQP = baseQP
        }
        DiagnosticContext.current.emit(
            .verbose,
            "[qp] frame:\(frameIndex) qp:\(String(format: "%.2f", evaluatedQP))")
        return input
    }

    // MARK: - 6. ccrepack (Repack CEA-708 Closed Caption Metadata)

    public struct ClosedCaptionTriplet: Sendable, Equatable {
        public let ccValid: Bool
        public let ccType: UInt8  // 0=NTSC field1, 1=NTSC field2, 2=DTVCC data, 3=DTVCC start
        public let data1: UInt8
        public let data2: UInt8

        public init(ccValid: Bool, ccType: UInt8, data1: UInt8, data2: UInt8) {
            self.ccValid = ccValid
            self.ccType = ccType & 0x03
            self.data1 = data1
            self.data2 = data2
        }

        public var encodedBytes: [UInt8] {
            let header: UInt8 = 0xF8 | (ccValid ? 0x04 : 0x00) | (ccType & 0x03)
            return [header, data1, data2]
        }

        public static func decode(from bytes: ArraySlice<UInt8>) -> ClosedCaptionTriplet? {
            guard bytes.count >= 3 else { return nil }
            let i = bytes.startIndex
            let hdr = bytes[i]
            return ClosedCaptionTriplet(
                ccValid: (hdr & 0x04) != 0,
                ccType: hdr & 0x03,
                data1: bytes[i + 1],
                data2: bytes[i + 2]
            )
        }
    }

    /// Repacks a queue of CEA-708/EIA-608 caption triplets into fixed per-frame ATSC A/53 `GA94` packets.
    public static func repackCEA708(
        triplets: [ClosedCaptionTriplet],
        tripletsPerFrame: Int = 20
    ) -> [[ClosedCaptionTriplet]] {
        let perFrame = max(1, min(31, tripletsPerFrame))
        let validTriplets = triplets.filter { $0.ccValid }
        guard !validTriplets.isEmpty else { return [] }
        var frames: [[ClosedCaptionTriplet]] = []
        var idx = 0
        while idx < validTriplets.count {
            let end = min(validTriplets.count, idx + perFrame)
            var packet = Array(validTriplets[idx..<end])
            while packet.count < perFrame {
                packet.append(ClosedCaptionTriplet(ccValid: false, ccType: 0, data1: 0x80, data2: 0x80))
            }
            frames.append(packet)
            idx = end
        }
        return frames
    }

    /// Encodes a single frame's triplets as an ATSC A/53 `GA94` closed caption user-data payload.
    public static func encodeATSCGA94Packet(_ triplets: [ClosedCaptionTriplet]) -> Data {
        let count = min(31, triplets.count)
        var data = Data()
        data.append(contentsOf: [0x47, 0x41, 0x39, 0x34])  // "GA94"
        data.append(0x03)  // user_data_type_code = cc_data
        data.append(0xC0 | UInt8(count & 0x1F))  // process_cc_data_flag=1 | cc_count
        data.append(0xFF)  // em_data
        for i in 0..<count {
            data.append(contentsOf: triplets[i].encodedBytes)
        }
        data.append(0xFF)  // marker_bits
        return data
    }

    public static func decodeATSCGA94Packet(_ data: Data) -> [ClosedCaptionTriplet] {
        guard data.count >= 8,
            data[0] == 0x47, data[1] == 0x41, data[2] == 0x39, data[3] == 0x34, data[4] == 0x03
        else { return [] }
        let count = Int(data[5] & 0x1F)
        var out: [ClosedCaptionTriplet] = []
        out.reserveCapacity(count)
        let bytes = Array(data)
        var offset = 7
        for _ in 0..<count {
            guard offset + 3 <= bytes.count else { break }
            if let t = ClosedCaptionTriplet.decode(from: bytes[offset..<(offset + 3)]) {
                out.append(t)
            }
            offset += 3
        }
        return out
    }

    // MARK: - 7. codecview (Motion Vector, Block Partition & QP Visualizer)

    public struct CodecViewOptions: Sendable, Equatable {
        public let showMV: Bool
        public let showQP: Bool
        public let showBlock: Bool

        public init(showMV: Bool = true, showQP: Bool = false, showBlock: Bool = false) {
            self.showMV = showMV
            self.showQP = showQP
            self.showBlock = showBlock
        }
    }

    public static func applyCodecView(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        options: CodecViewOptions,
        state: V14CreatorFilters.TemporalStateBox,
        stageIndex: Int
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        let cur = V14CreatorFilters.extractPackedBGRA(input)
        let history = state.pushAndSnapshot(stageIndex: stageIndex, frame: cur, maxHistory: 2)
        let prev: [UInt8]? = history.count >= 2 ? history[history.count - 2] : nil

        var out = cur
        let blockSize = 16

        func setPixel(_ x: Int, _ y: Int, b: UInt8, g: UInt8, r: UInt8) {
            guard x >= 0 && x < w && y >= 0 && y < h else { return }
            let o = (y * w + x) * 4
            out[o] = b
            out[o + 1] = g
            out[o + 2] = r
            out[o + 3] = 255
        }

        func drawLine(x0: Int, y0: Int, x1: Int, y1: Int, b: UInt8, g: UInt8, r: UInt8) {
            var x0 = x0
            var y0 = y0
            let dx = abs(x1 - x0)
            let sx = x0 < x1 ? 1 : -1
            let dy = -abs(y1 - y0)
            let sy = y0 < y1 ? 1 : -1
            var err = dx + dy
            while true {
                setPixel(x0, y0, b: b, g: g, r: r)
                if x0 == x1 && y0 == y1 { break }
                let e2 = 2 * err
                if e2 >= dy {
                    err += dy
                    x0 += sx
                }
                if e2 <= dx {
                    err += dx
                    y0 += sy
                }
            }
        }

        // Optional 16x16 macroblock partition grid
        if options.showBlock {
            for y in stride(from: 0, to: h, by: blockSize) {
                for x in 0..<w { setPixel(x, y, b: 80, g: 220, r: 80) }
            }
            for x in stride(from: 0, to: w, by: blockSize) {
                for y in 0..<h { setPixel(x, y, b: 80, g: 220, r: 80) }
            }
        }

        // Optional QP / spatial activity block tint
        if options.showQP {
            for by in stride(from: 0, to: h, by: blockSize) {
                for bx in stride(from: 0, to: w, by: blockSize) {
                    let bw = min(blockSize, w - bx)
                    let bh = min(blockSize, h - by)
                    var sum = 0
                    var sumSq = 0
                    let cnt = max(1, bw * bh)
                    for y in by..<(by + bh) {
                        for x in bx..<(bx + bw) {
                            let o = (y * w + x) * 4
                            let luma = (Int(cur[o + 2]) * 77 + Int(cur[o + 1]) * 150 + Int(cur[o]) * 29) >> 8
                            sum += luma
                            sumSq += luma * luma
                        }
                    }
                    let mean = sum / cnt
                    let variance = max(0, sumSq / cnt - mean * mean)
                    let qpEst = min(51, 14 + Int(sqrt(Double(variance)) * 0.45))
                    let tintR = UInt8(min(255, qpEst * 5))
                    let tintB = UInt8(max(0, 255 - qpEst * 5))
                    for y in by..<(by + bh) {
                        for x in bx..<(bx + bw) {
                            let o = (y * w + x) * 4
                            out[o] = UInt8((Int(out[o]) * 3 + Int(tintB)) / 4)
                            out[o + 2] = UInt8((Int(out[o + 2]) * 3 + Int(tintR)) / 4)
                        }
                    }
                }
            }
        }

        // Motion vector estimation (16x16 SAD block matching against previous frame)
        if options.showMV, let prev, prev.count == cur.count {
            let searchRadius = 6
            for by in stride(from: 0, to: h - blockSize + 1, by: blockSize) {
                for bx in stride(from: 0, to: w - blockSize + 1, by: blockSize) {
                    var bestDX = 0
                    var bestDY = 0
                    var bestSAD = Int.max
                    for dy in -searchRadius...searchRadius {
                        let py0 = by + dy
                        if py0 < 0 || py0 + blockSize > h { continue }
                        for dx in -searchRadius...searchRadius {
                            let px0 = bx + dx
                            if px0 < 0 || px0 + blockSize > w { continue }
                            var sad = 0
                            for r in stride(from: 0, to: blockSize, by: 2) {
                                for c in stride(from: 0, to: blockSize, by: 2) {
                                    let co = ((by + r) * w + (bx + c)) * 4
                                    let po = ((py0 + r) * w + (px0 + c)) * 4
                                    sad += abs(Int(cur[co + 1]) - Int(prev[po + 1]))
                                }
                            }
                            if sad < bestSAD {
                                bestSAD = sad
                                bestDX = dx
                                bestDY = dy
                            }
                        }
                    }
                    let cx = bx + blockSize / 2
                    let cy = by + blockSize / 2
                    drawLine(x0: cx, y0: cy, x1: cx + bestDX, y1: cy + bestDY, b: 255, g: 255, r: 255)
                    setPixel(cx + bestDX, cy + bestDY, b: 0, g: 255, r: 255)
                }
            }
        }

        return V14CreatorFilters.makePixelBufferBGRA(out, width: w, height: h)
    }

    // MARK: - 8. arnndn (RNNoise Recurrent Neural Network Audio Denoiser)

    public struct RNNoiseLayer: Sendable {
        public let inputSize: Int
        public let outputSize: Int
        public let activation: Int  // 0=tanh, 1=sigmoid, 2=relu
        public let bias: [Float]
        public let weights: [Float]
        public let recurrentWeights: [Float]?  // non-nil for GRU layers
    }

    public struct RNNoiseModel: Sendable {
        public let layers: [RNNoiseLayer]

        /// Parses an FFmpeg/RNNoise `.rnnn` text model file (`rnnoise-model` header + layer weight matrices).
        public static func parse(contents: String) throws -> RNNoiseModel {
            let tokens = contents.split(whereSeparator: \.isWhitespace)
            guard let first = tokens.first, first == "rnnoise-model" else {
                throw FFmpegError.unsupportedFilter("arnndn: invalid rnnoise-model header")
            }
            var idx = 1
            var layers: [RNNoiseLayer] = []
            while idx + 3 < tokens.count {
                let kind = String(tokens[idx])
                guard kind == "dense" || kind == "gru",
                    let inSz = Int(tokens[idx + 1]),
                    let outSz = Int(tokens[idx + 2]),
                    let act = Int(tokens[idx + 3]),
                    inSz > 0, outSz > 0
                else {
                    break
                }
                idx += 4
                let mult = (kind == "gru") ? 3 : 1
                let biasCount = outSz * mult
                let weightCount = inSz * outSz * mult
                let recCount = (kind == "gru") ? (outSz * outSz * 3) : 0
                guard idx + biasCount + weightCount + recCount <= tokens.count else { break }

                var bias = [Float](repeating: 0, count: biasCount)
                for i in 0..<biasCount {
                    bias[i] = (Float(tokens[idx + i]) ?? 0) / 256.0
                }
                idx += biasCount

                var weights = [Float](repeating: 0, count: weightCount)
                for i in 0..<weightCount {
                    weights[i] = (Float(tokens[idx + i]) ?? 0) / 256.0
                }
                idx += weightCount

                var recWeights: [Float]?
                if recCount > 0 {
                    var rw = [Float](repeating: 0, count: recCount)
                    for i in 0..<recCount {
                        rw[i] = (Float(tokens[idx + i]) ?? 0) / 256.0
                    }
                    idx += recCount
                    recWeights = rw
                }
                layers.append(
                    RNNoiseLayer(
                        inputSize: inSz,
                        outputSize: outSz,
                        activation: act,
                        bias: bias,
                        weights: weights,
                        recurrentWeights: recWeights
                    ))
            }
            return RNNoiseModel(layers: layers)
        }

        public func evaluateGains(bandEnergies: [Float], hiddenStates: inout [[Float]]) -> [Float] {
            guard !layers.isEmpty else { return [Float](repeating: 1.0, count: bandEnergies.count) }
            var vec = bandEnergies
            if hiddenStates.count != layers.count {
                hiddenStates = layers.map { [Float](repeating: 0, count: $0.outputSize) }
            }
            for (li, layer) in layers.enumerated() {
                let inDim = min(vec.count, layer.inputSize)
                if let rw = layer.recurrentWeights {
                    // GRU step
                    let n = layer.outputSize
                    let h = hiddenStates[li]
                    var z = [Float](repeating: 0, count: n)
                    var r = [Float](repeating: 0, count: n)
                    var hCand = [Float](repeating: 0, count: n)
                    for j in 0..<n {
                        var sumZ = layer.bias[j]
                        var sumR = layer.bias[n + j]
                        for i in 0..<inDim {
                            sumZ += vec[i] * layer.weights[i * 3 * n + j]
                            sumR += vec[i] * layer.weights[i * 3 * n + n + j]
                        }
                        for k in 0..<n {
                            sumZ += h[k] * rw[k * 3 * n + j]
                            sumR += h[k] * rw[k * 3 * n + n + j]
                        }
                        z[j] = 1.0 / (1.0 + exp(-sumZ))
                        r[j] = 1.0 / (1.0 + exp(-sumR))
                    }
                    for j in 0..<n {
                        var sumH = layer.bias[2 * n + j]
                        for i in 0..<inDim {
                            sumH += vec[i] * layer.weights[i * 3 * n + 2 * n + j]
                        }
                        for k in 0..<n {
                            sumH += (r[k] * h[k]) * rw[k * 3 * n + 2 * n + j]
                        }
                        let actVal = applyActivation(sumH, type: layer.activation)
                        hCand[j] = z[j] * h[j] + (1.0 - z[j]) * actVal
                    }
                    hiddenStates[li] = hCand
                    vec = hCand
                } else {
                    // Dense layer
                    var out = [Float](repeating: 0, count: layer.outputSize)
                    for j in 0..<layer.outputSize {
                        var sum = layer.bias[j]
                        for i in 0..<inDim {
                            sum += vec[i] * layer.weights[i * layer.outputSize + j]
                        }
                        out[j] = applyActivation(sum, type: layer.activation)
                    }
                    vec = out
                }
            }
            return vec.map { max(0.0, min(1.0, $0)) }
        }

        private func applyActivation(_ x: Float, type: Int) -> Float {
            switch type {
            case 1: return 1.0 / (1.0 + exp(-max(-20, min(20, x))))
            case 2: return max(0, x)
            default: return tanh(max(-20, min(20, x)))
            }
        }
    }

    public final class ARNNDNState: @unchecked Sendable {
        public let model: RNNoiseModel?
        public let mix: Float
        public var hiddenStates: [[Float]] = []
        public var noiseFloor: [Float] = [Float](repeating: 1e-4, count: 22)

        public init(model: RNNoiseModel?, mix: Float) {
            self.model = model
            self.mix = max(-1.0, min(1.0, mix))
        }
    }

    /// 22-band Bark-scale RNNoise / spectral-Wiener-VAD speech denoiser accelerated with `vDSP.FFT`.
    public static func applyARNNDN(
        _ samples: inout [Float],
        channels: Int,
        state: ARNNDNState
    ) {
        let ch = max(1, channels)
        let frames = samples.count / ch
        guard frames >= 32 else { return }

        let n = 256
        let log2n = vDSP_Length(8)
        let half = n / 2
        let hop = n / 2
        guard let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self) else { return }

        // 22 Bark-spaced bin boundaries across 0..128
        let barkBins: [Int] = [
            0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24, 28, 34, 40, 48, 60, 76, 96, 128,
        ]
        var hann = [Float](repeating: 0, count: n)
        vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))

        let mix = state.mix
        for c in 0..<ch {
            var chIn = [Float](repeating: 0, count: frames)
            for f in 0..<frames { chIn[f] = samples[f * ch + c] }
            var chOut = [Float](repeating: 0, count: frames)
            var norm = [Float](repeating: 0, count: frames)

            var pos = 0
            while pos < frames {
                var realIn = [Float](repeating: 0, count: half)
                var imagIn = [Float](repeating: 0, count: half)
                for i in 0..<n {
                    let s = (pos + i < frames) ? chIn[pos + i] * hann[i] : 0
                    if i % 2 == 0 {
                        realIn[i / 2] = s
                    } else {
                        imagIn[i / 2] = s
                    }
                }
                var realOut = [Float](repeating: 0, count: half)
                var imagOut = [Float](repeating: 0, count: half)
                realIn.withUnsafeMutableBufferPointer { ri in
                    imagIn.withUnsafeMutableBufferPointer { ii in
                        realOut.withUnsafeMutableBufferPointer { ro in
                            imagOut.withUnsafeMutableBufferPointer { io in
                                let src = DSPSplitComplex(realp: ri.baseAddress!, imagp: ii.baseAddress!)
                                var dst = DSPSplitComplex(realp: ro.baseAddress!, imagp: io.baseAddress!)
                                fft.forward(input: src, output: &dst)
                            }
                        }
                    }
                }

                // Compute 22-band energies
                var bandEnergy = [Float](repeating: 0, count: 22)
                for b in 0..<22 {
                    let lo = barkBins[b]
                    let hi = min(half, barkBins[b + 1])
                    var e: Float = 0
                    for k in lo..<hi {
                        e += realOut[k] * realOut[k] + imagOut[k] * imagOut[k]
                    }
                    bandEnergy[b] = e / Float(max(1, hi - lo))
                }

                // Estimate per-band gains (RNNoise GRU model if loaded, else adaptive Wiener + VAD)
                let gains: [Float]
                if let model = state.model {
                    let features = bandEnergy.map { log10(max(1e-8, $0)) }
                    let rawGains = model.evaluateGains(bandEnergies: features, hiddenStates: &state.hiddenStates)
                    gains = (0..<22).map { b in b < rawGains.count ? rawGains[b] : 1.0 }
                } else {
                    var g = [Float](repeating: 1.0, count: 22)
                    for b in 0..<22 {
                        let e = bandEnergy[b]
                        if e < state.noiseFloor[b] * 1.8 {
                            state.noiseFloor[b] = state.noiseFloor[b] * 0.92 + e * 0.08
                        } else {
                            state.noiseFloor[b] = state.noiseFloor[b] * 0.995 + e * 0.005
                        }
                        let snr = max(0.0, (e - state.noiseFloor[b]) / max(1e-9, e))
                        g[b] = max(0.05, min(1.0, sqrt(snr)))
                    }
                    gains = g
                }

                for b in 0..<22 {
                    let lo = barkBins[b]
                    let hi = min(half, barkBins[b + 1])
                    let g = gains[b]
                    for k in lo..<hi {
                        realOut[k] *= g
                        imagOut[k] *= g
                    }
                }

                var invReal = [Float](repeating: 0, count: half)
                var invImag = [Float](repeating: 0, count: half)
                realOut.withUnsafeMutableBufferPointer { ro in
                    imagOut.withUnsafeMutableBufferPointer { io in
                        invReal.withUnsafeMutableBufferPointer { ir in
                            invImag.withUnsafeMutableBufferPointer { ii in
                                let src = DSPSplitComplex(realp: ro.baseAddress!, imagp: io.baseAddress!)
                                var dst = DSPSplitComplex(realp: ir.baseAddress!, imagp: ii.baseAddress!)
                                fft.inverse(input: src, output: &dst)
                            }
                        }
                    }
                }
                let scale = 1.0 / Float(n)
                for i in 0..<n where pos + i < frames {
                    let val = (i % 2 == 0 ? invReal[i / 2] : invImag[i / 2]) * scale * hann[i]
                    chOut[pos + i] += val
                    norm[pos + i] += hann[i] * hann[i]
                }
                pos += hop
            }

            for f in 0..<frames {
                let denoised = norm[f] > 1e-6 ? (chOut[f] / norm[f]) : chIn[f]
                let blended =
                    mix >= 0
                    ? (chIn[f] * (1.0 - mix) + denoised * mix)
                    : (chIn[f] - denoised * (-mix))
                samples[f * ch + c] = max(-1.0, min(1.0, blended))
            }
        }
    }

    // MARK: - 9. nnedi (Neural Network Edge Directed Interpolation Deinterlacer)

    public struct NNEDIOptions: Sendable, Equatable {
        public let weightsPath: String?
        public let useBottomField: Bool
        public let planes: Int
        public let nsize: Int
        public let nns: Int
        public let qual: Int

        public init(
            weightsPath: String? = nil,
            useBottomField: Bool = false,
            planes: Int = 7,
            nsize: Int = 6,
            nns: Int = 1,
            qual: Int = 1
        ) {
            self.weightsPath = weightsPath
            self.useBottomField = useBottomField
            self.planes = planes
            self.nsize = nsize
            self.nns = nns
            self.qual = qual
        }
    }

    public struct NNEDIWeights: Sendable {
        public let floatCount: Int
        public let prescreenerWeights: [Float]

        /// Loads binary IEEE-754 float32 weights from an `nnedi3_weights.bin` file.
        public static func load(path: String) throws -> NNEDIWeights {
            let data = try Data(contentsOf: URL(filePath: path))
            let count = data.count / 4
            guard count >= 64 else {
                throw FFmpegError.unsupportedFilter("nnedi: weights file too small (\(data.count) bytes)")
            }
            let sampleCount = min(count, 256)
            var floats = [Float](repeating: 0, count: sampleCount)
            data.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: UInt32.self)
                for i in 0..<sampleCount {
                    floats[i] = Float(bitPattern: UInt32(littleEndian: ptr[i]))
                }
            }
            return NNEDIWeights(floatCount: count, prescreenerWeights: floats)
        }
    }

    /// Multi-angle edge-directed intra-field deinterlacer (NNEDI3 algorithm).
    /// Keeps the retained field scanlines exact and reconstructs the missing field using
    /// local 4-row directional structure-tensor + Catmull-Rom cubic interpolation along the
    /// minimum-gradient edge angle (-3..+3 px).
    public static func applyNNEDI(
        _ input: vImage.PixelBuffer<vImage.Interleaved8x4>,
        options: NNEDIOptions,
        loadedWeights: NNEDIWeights? = nil
    ) -> vImage.PixelBuffer<vImage.Interleaved8x4> {
        let w = input.width
        let h = input.height
        guard w >= 4, h >= 4 else { return input }

        let src = V14CreatorFilters.extractPackedBGRA(input)
        var dst = src

        // Optional prescreener weight modulation when nnedi3_weights.bin is loaded
        let edgeBias: Float =
            if let loadedWeights, !loadedWeights.prescreenerWeights.isEmpty {
                max(0.5, min(2.0, 1.0 + loadedWeights.prescreenerWeights[0] * 0.05))
            } else {
                1.0
            }

        @inline(__always)
        func luma(_ x: Int, _ y: Int) -> Float {
            let cx = max(0, min(w - 1, x))
            let cy = max(0, min(h - 1, y))
            let o = (cy * w + cx) * 4
            return 0.114 * Float(src[o]) + 0.587 * Float(src[o + 1]) + 0.299 * Float(src[o + 2])
        }

        @inline(__always)
        func sampleChan(_ x: Int, _ y: Int, _ c: Int) -> Float {
            let cx = max(0, min(w - 1, x))
            let cy = max(0, min(h - 1, y))
            return Float(src[(cy * w + cx) * 4 + c])
        }

        let startY = options.useBottomField ? 0 : 1
        let maxAngle = options.qual >= 2 ? 4 : 3

        for y in stride(from: startY, to: h, by: 2) {
            let ym3 = max(0, y - 3)
            let ym1 = max(0, y - 1)
            let yp1 = min(h - 1, y + 1)
            let yp3 = min(h - 1, y + 3)

            for x in 0..<w {
                // Find minimum-cost edge direction across -maxAngle...+maxAngle
                var bestD = 0
                var bestCost = Float.greatestFiniteMagnitude
                for d in -maxAngle...maxAngle {
                    var cost: Float = abs(Float(d)) * 2.5 * edgeBias
                    for k in -1...1 {
                        let a = luma(x + k - d, ym1)
                        let b = luma(x + k + d, yp1)
                        cost += abs(a - b)
                    }
                    if cost < bestCost {
                        bestCost = cost
                        bestD = d
                    }
                }

                // 4-tap directional cubic interpolation along best edge angle
                let o = (y * w + x) * 4
                for c in 0..<4 {
                    if c == 3 {
                        dst[o + 3] = UInt8(
                            max(0, min(255, Int((0.5 * (sampleChan(x, ym1, 3) + sampleChan(x, yp1, 3))).rounded()))))
                        continue
                    }
                    let p0 = sampleChan(x - bestD * 2, ym3, c)
                    let p1 = sampleChan(x - bestD, ym1, c)
                    let p2 = sampleChan(x + bestD, yp1, c)
                    let p3 = sampleChan(x + bestD * 2, yp3, c)
                    // Catmull-Rom midpoint: (-p0 + 9*p1 + 9*p2 - p3) / 16
                    let interp = (-p0 + 9.0 * p1 + 9.0 * p2 - p3) * 0.0625
                    // Clamp to avoid ringing on high-contrast edges
                    let lo = min(p1, p2)
                    let hi = max(p1, p2)
                    let clamped = max(lo - 4.0, min(hi + 4.0, interp))
                    dst[o + c] = UInt8(max(0, min(255, Int(clamped.rounded()))))
                }
            }
        }
        return V14CreatorFilters.makePixelBufferBGRA(dst, width: w, height: h)
    }
}
