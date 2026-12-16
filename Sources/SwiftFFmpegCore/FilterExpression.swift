import Foundation

public enum FilterGraphTokenizer {
    /// Splits a string on top-level occurrences of `delimiter`, respecting single/double quotes,
    /// balanced parentheses `(...)`, and backslash `\` escapes.
    public static func splitTopLevel(_ input: String, delimiter: Character) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var parenDepth = 0
        var escaped = false

        for ch in input {
            if escaped {
                if ch != delimiter && ch != "'" && ch != "\"" && ch != "\\" {
                    current.append("\\")
                }
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                }
                current.append(ch)
                continue
            }
            if ch == "'" || ch == "\"" {
                quote = ch
                current.append(ch)
                continue
            }
            if ch == "(" {
                parenDepth += 1
                current.append(ch)
                continue
            }
            if ch == ")" {
                if parenDepth > 0 { parenDepth -= 1 }
                current.append(ch)
                continue
            }
            if ch == delimiter && parenDepth == 0 {
                result.append(current)
                current.removeAll(keepingCapacity: true)
                continue
            }
            current.append(ch)
        }
        if escaped {
            current.append("\\")
        }
        result.append(current)
        return result
    }

    public static func splitFilterSpec(_ rawItem: String) -> (name: String, argString: String) {
        let item = rawItem.trimmingCharacters(in: .whitespacesAndNewlines)
        var quote: Character?
        var parenDepth = 0
        var escaped = false

        for idx in item.indices {
            let ch = item[idx]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if let activeQuote = quote {
                if ch == activeQuote { quote = nil }
                continue
            }
            if ch == "'" || ch == "\"" {
                quote = ch
                continue
            }
            if ch == "(" {
                parenDepth += 1
                continue
            }
            if ch == ")" {
                if parenDepth > 0 { parenDepth -= 1 }
                continue
            }
            if ch == "=" && parenDepth == 0 {
                let name = String(item[..<idx]).trimmingCharacters(in: .whitespaces).lowercased()
                let nextIdx = item.index(after: idx)
                let argString = nextIdx < item.endIndex ? String(item[nextIdx...]) : ""
                return (name, argString)
            }
        }
        return (item.lowercased(), "")
    }

    public static func parseArgs(_ argString: String) -> (
        positional: [String], named: [String: String]
    ) {
        guard !argString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ([], [:])
        }
        let tokens = splitTopLevel(argString, delimiter: ":")
        var positional: [String] = []
        var named: [String: String] = [:]

        for rawToken in tokens {
            let token = rawToken.trimmingCharacters(in: .whitespaces)
            var quote: Character?
            var parenDepth = 0
            var escaped = false
            var eqIndex: String.Index?

            for idx in token.indices {
                let ch = token[idx]
                if escaped {
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    escaped = true
                    continue
                }
                if let q = quote {
                    if ch == q { quote = nil }
                    continue
                }
                if ch == "'" || ch == "\"" {
                    quote = ch
                    continue
                }
                if ch == "(" {
                    parenDepth += 1
                    continue
                }
                if ch == ")" {
                    if parenDepth > 0 { parenDepth -= 1 }
                    continue
                }
                if ch == "=" && parenDepth == 0 {
                    eqIndex = idx
                    break
                }
            }

            if let eq = eqIndex {
                let key = String(token[..<eq]).trimmingCharacters(in: .whitespaces).lowercased()
                let after = token.index(after: eq)
                let rawVal = after < token.endIndex ? String(token[after...]) : ""
                named[key] = stripOuterQuotes(rawVal.trimmingCharacters(in: .whitespaces))
            } else {
                positional.append(stripOuterQuotes(token))
            }
        }

        return (positional, named)
    }

    public static func parseKeyValues(_ text: String) -> [String: String] {
        parseArgs(text).named
    }

    public static func stripOuterQuotes(_ text: String) -> String {
        guard text.count >= 2, let first = text.first, let last = text.last else {
            return text
        }
        if (first == "'" && last == "'") || (first == "\"" && last == "\"") {
            return String(text.dropFirst().dropLast())
        }
        return text
    }
}

public struct FilterExpr: Sendable, Equatable {
    public struct Context: Sendable {
        public var variables: [String: Double]

        public init(variables: [String: Double] = [:]) {
            var vars = variables
            if vars["pi"] == nil { vars["pi"] = Double.pi }
            if vars["PI"] == nil { vars["PI"] = Double.pi }
            if vars["nan"] == nil { vars["nan"] = Double.nan }
            if vars["NAN"] == nil { vars["NAN"] = Double.nan }
            self.variables = vars
        }

        public static func videoFilter(
            inWidth: Int,
            inHeight: Int,
            outWidth: Int? = nil,
            outHeight: Int? = nil,
            timeSeconds: Double = 0.0,
            frameIndex: Int = 0,
            pts: Double? = nil,
            startPTS: Double = 0.0,
            timebase: Double = 1.0 / 90_000.0
        ) -> Context {
            let iw = Double(inWidth)
            let ih = Double(inHeight)
            let ow = Double(outWidth ?? inWidth)
            let oh = Double(outHeight ?? inHeight)
            let resolvedPTS = pts ?? (timebase > 0 ? timeSeconds / timebase : timeSeconds)
            return Context(variables: [
                "iw": iw, "in_w": iw,
                "ih": ih, "in_h": ih,
                "ow": ow, "out_w": ow, "w": ow,
                "oh": oh, "out_h": oh, "h": oh,
                "t": timeSeconds,
                "n": Double(frameIndex),
                "pts": resolvedPTS, "PTS": resolvedPTS,
                "startpts": startPTS, "STARTPTS": startPTS,
                "tb": timebase,
            ])
        }

        public static func overlay(
            mainWidth: Int,
            mainHeight: Int,
            overlayWidth: Int,
            overlayHeight: Int,
            timeSeconds: Double = 0.0,
            frameIndex: Int = 0,
            pts: Double? = nil,
            startPTS: Double = 0.0,
            timebase: Double = 1.0 / 90_000.0
        ) -> Context {
            let mw = Double(mainWidth)
            let mh = Double(mainHeight)
            let ow = Double(overlayWidth)
            let oh = Double(overlayHeight)
            let resolvedPTS = pts ?? (timebase > 0 ? timeSeconds / timebase : timeSeconds)
            return Context(variables: [
                "W": mw, "main_w": mw, "iw": mw, "in_w": mw,
                "H": mh, "main_h": mh, "ih": mh, "in_h": mh,
                "w": ow, "overlay_w": ow,
                "h": oh, "overlay_h": oh,
                "t": timeSeconds,
                "n": Double(frameIndex),
                "pts": resolvedPTS, "PTS": resolvedPTS,
                "startpts": startPTS, "STARTPTS": startPTS,
                "tb": timebase,
            ])
        }
    }

    fileprivate enum BinaryOp: Sendable, Equatable {
        case add, sub, mul, div, mod, pow
    }

    fileprivate indirect enum Node: Sendable, Equatable {
        case number(Double)
        case variable(String)
        case negate(Node)
        case binary(BinaryOp, Node, Node)
        case call(String, [Node])

        func evaluate(in ctx: Context) -> Double {
            switch self {
            case .number(let val):
                return val
            case .variable(let name):
                if let val = ctx.variables[name] { return val }
                if let lower = ctx.variables[name.lowercased()] { return lower }
                return 0.0
            case .negate(let inner):
                return -inner.evaluate(in: ctx)
            case .binary(let op, let lhs, let rhs):
                let a = lhs.evaluate(in: ctx)
                let b = rhs.evaluate(in: ctx)
                switch op {
                case .add: return a + b
                case .sub: return a - b
                case .mul: return a * b
                case .div: return b == 0 ? .nan : a / b
                case .mod: return b == 0 ? .nan : a.truncatingRemainder(dividingBy: b)
                case .pow: return Foundation.pow(a, b)
                }
            case .call(let fn, let args):
                return evaluateFunction(fn, args: args, in: ctx)
            }
        }
    }

    public let raw: String
    fileprivate let root: Node

    public static func parse(_ raw: String) throws -> FilterExpr {
        let stripped = FilterGraphTokenizer.stripOuterQuotes(
            raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !stripped.isEmpty else {
            throw FFmpegError.unsupportedFilter("Empty filter expression")
        }
        var parser = Parser(source: stripped)
        let root = try parser.parseRoot()
        return FilterExpr(raw: stripped, root: root)
    }

    public func evaluate(in context: Context) -> Double {
        root.evaluate(in: context)
    }

    public var isConstant: Bool {
        switch root {
        case .number: return true
        default: return false
        }
    }
}

public enum FilterExprEvaluator {
    public static let maxRecursionDepth = 64
    public static let maxASTNodes = 256

    public static func evaluate(_ expression: String, in context: FilterExpr.Context = .init()) throws
        -> Double
    {
        let parsed = try FilterExpr.parse(expression)
        return parsed.evaluate(in: context)
    }
}

private func evaluateFunction(_ name: String, args: [FilterExpr.Node], in ctx: FilterExpr.Context)
    -> Double
{
    switch name {
    case "min":
        guard !args.isEmpty else { return .nan }
        return args.dropFirst().reduce(args[0].evaluate(in: ctx)) { min($0, $1.evaluate(in: ctx)) }
    case "max":
        guard !args.isEmpty else { return .nan }
        return args.dropFirst().reduce(args[0].evaluate(in: ctx)) { max($0, $1.evaluate(in: ctx)) }
    case "clip":
        guard args.count >= 3 else { return .nan }
        let x = args[0].evaluate(in: ctx)
        let lo = args[1].evaluate(in: ctx)
        let hi = args[2].evaluate(in: ctx)
        if x.isNaN || lo.isNaN || hi.isNaN { return .nan }
        return min(max(x, lo), hi)
    case "if":
        guard args.count >= 2 else { return .nan }
        let cond = args[0].evaluate(in: ctx)
        let isTrue = cond.isFinite && cond != 0.0
        if isTrue {
            return args[1].evaluate(in: ctx)
        } else if args.count >= 3 {
            return args[2].evaluate(in: ctx)
        } else {
            return 0.0
        }
    case "ifnot":
        guard args.count >= 2 else { return .nan }
        let cond = args[0].evaluate(in: ctx)
        let isFalse = !cond.isFinite || cond == 0.0
        if isFalse {
            return args[1].evaluate(in: ctx)
        } else if args.count >= 3 {
            return args[2].evaluate(in: ctx)
        } else {
            return 0.0
        }
    case "between":
        guard args.count >= 3 else { return .nan }
        let x = args[0].evaluate(in: ctx)
        let lo = args[1].evaluate(in: ctx)
        let hi = args[2].evaluate(in: ctx)
        return (x >= lo && x <= hi) ? 1.0 : 0.0
    case "gt":
        guard args.count >= 2 else { return .nan }
        return args[0].evaluate(in: ctx) > args[1].evaluate(in: ctx) ? 1.0 : 0.0
    case "lt":
        guard args.count >= 2 else { return .nan }
        return args[0].evaluate(in: ctx) < args[1].evaluate(in: ctx) ? 1.0 : 0.0
    case "gte":
        guard args.count >= 2 else { return .nan }
        return args[0].evaluate(in: ctx) >= args[1].evaluate(in: ctx) ? 1.0 : 0.0
    case "lte":
        guard args.count >= 2 else { return .nan }
        return args[0].evaluate(in: ctx) <= args[1].evaluate(in: ctx) ? 1.0 : 0.0
    case "eq":
        guard args.count >= 2 else { return .nan }
        return args[0].evaluate(in: ctx) == args[1].evaluate(in: ctx) ? 1.0 : 0.0
    case "not":
        guard args.count >= 1 else { return .nan }
        let v = args[0].evaluate(in: ctx)
        return (v == 0.0 || v.isNaN) ? 1.0 : 0.0
    case "sin":
        guard args.count >= 1 else { return .nan }
        return Foundation.sin(args[0].evaluate(in: ctx))
    case "cos":
        guard args.count >= 1 else { return .nan }
        return Foundation.cos(args[0].evaluate(in: ctx))
    case "abs":
        guard args.count >= 1 else { return .nan }
        return Swift.abs(args[0].evaluate(in: ctx))
    case "floor":
        guard args.count >= 1 else { return .nan }
        return Foundation.floor(args[0].evaluate(in: ctx))
    case "ceil":
        guard args.count >= 1 else { return .nan }
        return Foundation.ceil(args[0].evaluate(in: ctx))
    case "round":
        guard args.count >= 1 else { return .nan }
        return Foundation.round(args[0].evaluate(in: ctx))
    case "trunc":
        guard args.count >= 1 else { return .nan }
        return Foundation.trunc(args[0].evaluate(in: ctx))
    case "mod":
        guard args.count >= 2 else { return .nan }
        let a = args[0].evaluate(in: ctx)
        let b = args[1].evaluate(in: ctx)
        return b == 0 ? .nan : a.truncatingRemainder(dividingBy: b)
    case "isnan":
        guard args.count >= 1 else { return .nan }
        return args[0].evaluate(in: ctx).isNaN ? 1.0 : 0.0
    case "sqrt":
        guard args.count >= 1 else { return .nan }
        return Foundation.sqrt(args[0].evaluate(in: ctx))
    case "pow":
        guard args.count >= 2 else { return .nan }
        return Foundation.pow(args[0].evaluate(in: ctx), args[1].evaluate(in: ctx))
    default:
        return .nan
    }
}

private enum ExprToken {
    case number(Double)
    case identifier(String)
    case plus, minus, star, slash, percent, caret
    case lParen, rParen, comma
}

private struct Parser {
    private static let supportedFunctions: [String: ClosedRange<Int>] = [
        "min": 1...16,
        "max": 1...16,
        "clip": 3...3,
        "if": 2...3,
        "ifnot": 2...3,
        "between": 3...3,
        "gt": 2...2,
        "lt": 2...2,
        "gte": 2...2,
        "lte": 2...2,
        "eq": 2...2,
        "not": 1...1,
        "sin": 1...1,
        "cos": 1...1,
        "abs": 1...1,
        "floor": 1...1,
        "ceil": 1...1,
        "round": 1...1,
        "trunc": 1...1,
        "mod": 2...2,
        "isnan": 1...1,
        "sqrt": 1...1,
        "pow": 2...2,
    ]

    let source: String
    var tokens: [ExprToken] = []
    var index = 0
    var nodeCount = 0

    init(source: String) {
        self.source = source
    }

    mutating func parseRoot() throws -> FilterExpr.Node {
        tokens = try tokenize(source)
        guard !tokens.isEmpty else {
            throw FFmpegError.unsupportedFilter("Empty filter expression '\(source)'")
        }
        let node = try parseAddSub(depth: 1)
        if index < tokens.count {
            throw FFmpegError.unsupportedFilter("Unexpected token in expression '\(source)'")
        }
        return node
    }

    private mutating func bumpNodeCount() throws {
        nodeCount += 1
        if nodeCount > FilterExprEvaluator.maxASTNodes {
            throw FFmpegError.unsupportedFilter(
                "Expression '\(source)' exceeds max AST nodes (\(FilterExprEvaluator.maxASTNodes))")
        }
    }

    private mutating func parseAddSub(depth: Int) throws -> FilterExpr.Node {
        guard depth <= FilterExprEvaluator.maxRecursionDepth else {
            throw FFmpegError.unsupportedFilter(
                "Expression '\(source)' exceeds recursion limit (\(FilterExprEvaluator.maxRecursionDepth))")
        }
        var left = try parseMulDiv(depth: depth + 1)
        while index < tokens.count {
            switch tokens[index] {
            case .plus:
                index += 1
                let right = try parseMulDiv(depth: depth + 1)
                try bumpNodeCount()
                left = .binary(.add, left, right)
            case .minus:
                index += 1
                let right = try parseMulDiv(depth: depth + 1)
                try bumpNodeCount()
                left = .binary(.sub, left, right)
            default:
                return left
            }
        }
        return left
    }

    private mutating func parseMulDiv(depth: Int) throws -> FilterExpr.Node {
        guard depth <= FilterExprEvaluator.maxRecursionDepth else {
            throw FFmpegError.unsupportedFilter(
                "Expression '\(source)' exceeds recursion limit (\(FilterExprEvaluator.maxRecursionDepth))")
        }
        var left = try parsePower(depth: depth + 1)
        while index < tokens.count {
            switch tokens[index] {
            case .star:
                index += 1
                let right = try parsePower(depth: depth + 1)
                try bumpNodeCount()
                left = .binary(.mul, left, right)
            case .slash:
                index += 1
                let right = try parsePower(depth: depth + 1)
                try bumpNodeCount()
                left = .binary(.div, left, right)
            case .percent:
                index += 1
                let right = try parsePower(depth: depth + 1)
                try bumpNodeCount()
                left = .binary(.mod, left, right)
            default:
                return left
            }
        }
        return left
    }

    private mutating func parsePower(depth: Int) throws -> FilterExpr.Node {
        guard depth <= FilterExprEvaluator.maxRecursionDepth else {
            throw FFmpegError.unsupportedFilter(
                "Expression '\(source)' exceeds recursion limit (\(FilterExprEvaluator.maxRecursionDepth))")
        }
        let base = try parseUnary(depth: depth + 1)
        if index < tokens.count, case .caret = tokens[index] {
            index += 1
            let exp = try parsePower(depth: depth + 1)
            try bumpNodeCount()
            return .binary(.pow, base, exp)
        }
        return base
    }

    private mutating func parseUnary(depth: Int) throws -> FilterExpr.Node {
        guard depth <= FilterExprEvaluator.maxRecursionDepth else {
            throw FFmpegError.unsupportedFilter(
                "Expression '\(source)' exceeds recursion limit (\(FilterExprEvaluator.maxRecursionDepth))")
        }
        if index < tokens.count {
            switch tokens[index] {
            case .plus:
                index += 1
                return try parseUnary(depth: depth + 1)
            case .minus:
                index += 1
                let inner = try parseUnary(depth: depth + 1)
                try bumpNodeCount()
                return .negate(inner)
            default:
                break
            }
        }
        return try parsePrimary(depth: depth + 1)
    }

    private mutating func parsePrimary(depth: Int) throws -> FilterExpr.Node {
        guard depth <= FilterExprEvaluator.maxRecursionDepth else {
            throw FFmpegError.unsupportedFilter(
                "Expression '\(source)' exceeds recursion limit (\(FilterExprEvaluator.maxRecursionDepth))")
        }
        guard index < tokens.count else {
            throw FFmpegError.unsupportedFilter("Unexpected end of expression '\(source)'")
        }

        switch tokens[index] {
        case .number(let value):
            index += 1
            try bumpNodeCount()
            return .number(value)

        case .identifier(let name):
            index += 1
            if index < tokens.count, case .lParen = tokens[index] {
                index += 1
                var args: [FilterExpr.Node] = []
                if index < tokens.count, case .rParen = tokens[index] {
                    index += 1
                } else {
                    while true {
                        let arg = try parseAddSub(depth: depth + 1)
                        args.append(arg)
                        guard index < tokens.count else {
                            throw FFmpegError.unsupportedFilter("Unclosed function call '\(name)' in '\(source)'")
                        }
                        if case .comma = tokens[index] {
                            index += 1
                            continue
                        }
                        if case .rParen = tokens[index] {
                            index += 1
                            break
                        }
                        throw FFmpegError.unsupportedFilter(
                            "Expected ',' or ')' in function '\(name)' in '\(source)'")
                    }
                }
                let lower = name.lowercased()
                guard let arity = Self.supportedFunctions[lower], arity.contains(args.count) else {
                    throw FFmpegError.unsupportedFilter(
                        "Unsupported function '\(name)' with \(args.count) args in '\(source)'")
                }
                try bumpNodeCount()
                return .call(lower, args)
            }
            try bumpNodeCount()
            return .variable(name)

        case .lParen:
            index += 1
            let inner = try parseAddSub(depth: depth + 1)
            guard index < tokens.count, case .rParen = tokens[index] else {
                throw FFmpegError.unsupportedFilter("Unclosed '(' in expression '\(source)'")
            }
            index += 1
            return inner

        default:
            throw FFmpegError.unsupportedFilter("Invalid syntax in expression '\(source)'")
        }
    }

    private func tokenize(_ text: String) throws -> [ExprToken] {
        var result: [ExprToken] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                let start = i
                var hasDot = (c == ".")
                i += 1
                while i < chars.count {
                    let next = chars[i]
                    if next.isNumber {
                        i += 1
                    } else if next == "." && !hasDot {
                        hasDot = true
                        i += 1
                    } else if (next == "e" || next == "E") && i + 1 < chars.count {
                        i += 1
                        if chars[i] == "+" || chars[i] == "-" { i += 1 }
                    } else {
                        break
                    }
                }
                // Optional SI suffix (k, M) is not common in expressions; keep plain number
                guard let val = Double(String(chars[start..<i])) else {
                    throw FFmpegError.unsupportedFilter("Invalid number in expression '\(text)'")
                }
                result.append(.number(val))
                continue
            }
            if c.isLetter || c == "_" {
                let start = i
                i += 1
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                result.append(.identifier(String(chars[start..<i])))
                continue
            }
            switch c {
            case "+": result.append(.plus)
            case "-": result.append(.minus)
            case "*": result.append(.star)
            case "/": result.append(.slash)
            case "%": result.append(.percent)
            case "^": result.append(.caret)
            case "(": result.append(.lParen)
            case ")": result.append(.rParen)
            case ",": result.append(.comma)
            default:
                throw FFmpegError.unsupportedFilter("Unexpected character '\(c)' in expression '\(text)'")
            }
            i += 1
        }
        return result
    }
}
