import CoreMedia
import CoreVideo
import Foundation

public struct ColorDescription: Sendable, Hashable {
    public enum Primaries: String, Sendable, Hashable, CaseIterable {
        case bt709, bt2020, displayP3, bt601_525, bt601_625
    }

    public enum Transfer: String, Sendable, Hashable, CaseIterable {
        case bt709, pq, hlg, sRGB, linear
    }

    public enum Matrix: String, Sendable, Hashable, CaseIterable {
        case bt709, bt2020, bt601
    }

    public enum Range: String, Sendable, Hashable {
        case video, full
    }

    public var primaries: Primaries?
    public var transfer: Transfer?
    public var matrix: Matrix?
    public var range: Range
    public var masteringDisplayColorVolume: Data?
    public var contentLightLevel: Data?

    public init(
        primaries: Primaries?, transfer: Transfer?, matrix: Matrix?, range: Range = .video,
        masteringDisplayColorVolume: Data? = nil, contentLightLevel: Data? = nil
    ) {
        self.primaries = primaries
        self.transfer = transfer
        self.matrix = matrix
        self.range = range
        self.masteringDisplayColorVolume = masteringDisplayColorVolume
        self.contentLightLevel = contentLightLevel
    }

    public static let sdr709 = ColorDescription(primaries: .bt709, transfer: .bt709, matrix: .bt709)
    public static let hdr10 = ColorDescription(primaries: .bt2020, transfer: .pq, matrix: .bt2020)
    public static let hlg = ColorDescription(primaries: .bt2020, transfer: .hlg, matrix: .bt2020)
    public static let unspecified = ColorDescription(primaries: nil, transfer: nil, matrix: nil)

    public var isHDR: Bool { transfer == .pq || transfer == .hlg }

    var primariesKey: CFString? {
        guard let primaries else { return nil }
        return switch primaries {
        case .bt709: kCVImageBufferColorPrimaries_ITU_R_709_2
        case .bt2020: kCVImageBufferColorPrimaries_ITU_R_2020
        case .displayP3: kCVImageBufferColorPrimaries_P3_D65
        case .bt601_525: kCVImageBufferColorPrimaries_SMPTE_C
        case .bt601_625: kCVImageBufferColorPrimaries_EBU_3213
        }
    }

    var transferKey: CFString? {
        guard let transfer else { return nil }
        return switch transfer {
        case .bt709: kCVImageBufferTransferFunction_ITU_R_709_2
        case .pq: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        case .hlg: kCVImageBufferTransferFunction_ITU_R_2100_HLG
        case .sRGB: kCVImageBufferTransferFunction_sRGB
        case .linear: kCVImageBufferTransferFunction_Linear
        }
    }

    var matrixKey: CFString? {
        guard let matrix else { return nil }
        return switch matrix {
        case .bt709: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        case .bt2020: kCVImageBufferYCbCrMatrix_ITU_R_2020
        case .bt601: kCVImageBufferYCbCrMatrix_ITU_R_601_4
        }
    }

    init(formatDescription: CMFormatDescription) {
        func string(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(formatDescription, extensionKey: key) as? String
        }
        func data(_ key: CFString) -> Data? {
            CMFormatDescriptionGetExtension(formatDescription, extensionKey: key) as? Data
        }
        let primariesValue = string(kCMFormatDescriptionExtension_ColorPrimaries)
        let transferValue = string(kCMFormatDescriptionExtension_TransferFunction)
        let matrixValue = string(kCMFormatDescriptionExtension_YCbCrMatrix)
        primaries = Primaries.allCases.first { ColorDescription.key(for: $0).map { $0 as String } == primariesValue }
        transfer = Transfer.allCases.first { ColorDescription.key(for: $0).map { $0 as String } == transferValue }
        matrix = Matrix.allCases.first { ColorDescription.key(for: $0).map { $0 as String } == matrixValue }
        let fullRange = CMFormatDescriptionGetExtension(formatDescription, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool
        range = fullRange == true ? .full : .video
        masteringDisplayColorVolume = data(kCMFormatDescriptionExtension_MasteringDisplayColorVolume)
        contentLightLevel = data(kCMFormatDescriptionExtension_ContentLightLevelInfo)
    }

    init(reading buffer: CVBuffer, pixelFormat: GPUPixelFormat) {
        func string(_ key: CFString) -> String? {
            CVBufferCopyAttachment(buffer, key, nil) as? String
        }
        func data(_ key: CFString) -> Data? {
            CVBufferCopyAttachment(buffer, key, nil) as? Data
        }
        let primariesValue = string(kCVImageBufferColorPrimariesKey)
        let transferValue = string(kCVImageBufferTransferFunctionKey)
        let matrixValue = string(kCVImageBufferYCbCrMatrixKey)
        primaries =
            Primaries.allCases.first { ColorDescription.key(for: $0).map { $0 as String } == primariesValue }
        transfer =
            Transfer.allCases.first { ColorDescription.key(for: $0).map { $0 as String } == transferValue }
        matrix = Matrix.allCases.first { ColorDescription.key(for: $0).map { $0 as String } == matrixValue }
        range = pixelFormat.isYCbCr ? .video : .full
        masteringDisplayColorVolume = data(kCVImageBufferMasteringDisplayColorVolumeKey)
        contentLightLevel = data(kCVImageBufferContentLightLevelInfoKey)
    }

    func apply(to buffer: CVBuffer) {
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, primariesKey), (kCVImageBufferTransferFunctionKey, transferKey),
            (kCVImageBufferYCbCrMatrixKey, matrixKey),
        ] {
            if let value {
                CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
            } else {
                CVBufferRemoveAttachment(buffer, key)
            }
        }
        if let masteringDisplayColorVolume {
            CVBufferSetAttachment(
                buffer, kCVImageBufferMasteringDisplayColorVolumeKey, masteringDisplayColorVolume as CFData,
                .shouldPropagate)
        }
        if let contentLightLevel {
            CVBufferSetAttachment(
                buffer, kCVImageBufferContentLightLevelInfoKey, contentLightLevel as CFData, .shouldPropagate)
        }
    }

    private static func key(for value: Primaries) -> CFString? {
        ColorDescription(primaries: value, transfer: nil, matrix: nil).primariesKey
    }

    private static func key(for value: Transfer) -> CFString? {
        ColorDescription(primaries: nil, transfer: value, matrix: nil).transferKey
    }

    private static func key(for value: Matrix) -> CFString? {
        ColorDescription(primaries: nil, transfer: nil, matrix: value).matrixKey
    }

    var lumaCoefficients: (kr: Float, kb: Float) {
        switch matrix {
        case .bt709, nil: (0.2126, 0.0722)
        case .bt2020: (0.2627, 0.0593)
        case .bt601: (0.299, 0.114)
        }
    }
}
