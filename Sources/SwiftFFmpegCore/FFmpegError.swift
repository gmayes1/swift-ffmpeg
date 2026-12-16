import Accelerate
import Foundation
import System

public enum FFmpegError: Error, LocalizedError, Sendable {
    case invalidArguments(String)
    case unsupportedOption(String)
    case missingInput
    case missingOutput
    case outputAlreadyExists(String)
    case outputCancelledExisting(String)
    case inputNotFound(String)
    case unsupportedFormat(String)
    case unsupportedCodec(String)
    case unsupportedPixelFormat(String)
    case unsupportedSampleFormat(String)
    case unsupportedFilter(String)
    case incompletePixelData
    case invalidDimensions(String)
    case missingDimensions
    case ioError(operation: String, errno: Errno)
    case vImageError(vImage_Error)
    case mediaFailure(String)
    case changedTrackInventory
    case noMatchingStream(String)

    public var exitCode: Int32 {
        switch self {
        case .invalidArguments, .unsupportedOption, .missingInput, .missingOutput, .missingDimensions,
            .invalidDimensions:
            64
        default:
            1
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidArguments(let message):
            "Invalid arguments: \(message)"
        case .unsupportedOption(let message):
            "Unsupported option: \(message)"
        case .missingInput:
            "Missing input (-i <input>)."
        case .missingOutput:
            "Missing output destination."
        case .outputAlreadyExists(let path):
            "Output file already exists: \(path). Use -y to overwrite."
        case .outputCancelledExisting(let path):
            "File '\(path)' already exists. Exiting."
        case .inputNotFound(let path):
            "Input file not found or unreadable: \(path)"
        case .unsupportedFormat(let name):
            "Unsupported format: \(name)"
        case .unsupportedCodec(let name):
            "Unsupported codec: \(name)"
        case .unsupportedPixelFormat(let name):
            "Unsupported pixel format: \(name)"
        case .unsupportedSampleFormat(let name):
            "Unsupported sample format: \(name)"
        case .unsupportedFilter(let name):
            "Unsupported filter: \(name)"
        case .incompletePixelData:
            "Input stream ended mid-pixel or with incomplete frame data."
        case .invalidDimensions(let value):
            "Invalid dimensions '\(value)'. Expected WxH (e.g. 1920x1080)."
        case .missingDimensions:
            "Raw video input size (-s WxH) or geometry change dimensions are required."
        case .ioError(let operation, let code):
            "I/O failure during \(operation): \(code.localizedDescription)"
        case .vImageError(let code):
            "Accelerate vImage conversion failed with status \(code)."
        case .mediaFailure(let message):
            message
        case .changedTrackInventory:
            "The export changed the number or media types of the tracks."
        case .noMatchingStream(let spec):
            "Stream specifier '\(spec)' matched no streams in input."
        }
    }
}

public enum LogLevel: Int, Comparable, Sendable {
    case quiet = -8
    case panic = 0
    case fatal = 8
    case error = 16
    case warning = 24
    case info = 32
    case verbose = 40
    case debug = 48

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init?(ffmpegValue: String) {
        switch ffmpegValue.lowercased() {
        case "quiet", "-8": self = .quiet
        case "panic", "0": self = .panic
        case "fatal", "8": self = .fatal
        case "error", "16": self = .error
        case "warning", "24": self = .warning
        case "info", "32": self = .info
        case "verbose", "40": self = .verbose
        case "debug", "48": self = .debug
        default: return nil
        }
    }
}
