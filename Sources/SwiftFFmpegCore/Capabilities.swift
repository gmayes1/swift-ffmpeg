import Foundation

public enum Capabilities {
    public static let version = "1.0.0"
    public static let swiftVersionDescription =
        "Swift 6.4 / Apple AVFoundation + VideoToolbox + AudioToolbox + Accelerate + ImageIO"

    public static func normalizeFormatAlias(_ name: String) -> String {
        switch name.lowercased() {
        case "mkv": "matroska"
        case "ts", "m2ts", "mts": "mpegts"
        case "m3u8": "hls"
        case "jpg": "jpeg"
        case "tif": "tiff"
        case "vtt": "webvtt"
        default: name.lowercased()
        }
    }

    public struct FormatInfo: Sendable {
        public let name: String
        public let description: String
        public let canDemux: Bool
        public let canMux: Bool
    }

    public struct CodecInfo: Sendable {
        public let name: String
        public let description: String
        public let kind: String  // V, A, S
        public let canDecode: Bool
        public let canEncode: Bool
        public let isIntraOnly: Bool
        public let isLossy: Bool
        public let isLossless: Bool
    }

    public struct FilterInfo: Sendable {
        public let name: String
        public let signature: String
        public let description: String
    }

    public static let formats: [FormatInfo] = [
        .init(name: "aiff", description: "Audio IFF", canDemux: true, canMux: true),
        .init(name: "aac", description: "raw ADTS AAC (Advanced Audio Coding)", canDemux: true, canMux: false),
        .init(name: "asf", description: "ASF (Advanced / Active Streaming Format)", canDemux: true, canMux: false),
        .init(
            name: "ass", description: "SSA (SubStation Alpha) subtitle", canDemux: true, canMux: true),
        .init(name: "au", description: "Sun AU", canDemux: true, canMux: true),
        .init(
            name: "avfoundation", description: "AVFoundation input device", canDemux: true, canMux: false),
        .init(name: "avi", description: "AVI (Audio Video Interleaved)", canDemux: true, canMux: true),
        .init(name: "bmp", description: "BMP (Windows and OS/2 bitmap)", canDemux: true, canMux: true),
        .init(name: "caf", description: "Apple Core Audio Format", canDemux: true, canMux: true),
        .init(name: "concat", description: "Virtual concatenation script", canDemux: true, canMux: false),
        .init(name: "dds_pipe", description: "piped dds sequence", canDemux: true, canMux: false),
        .init(name: "dpx_pipe", description: "piped dpx sequence", canDemux: true, canMux: false),
        .init(name: "exr_pipe", description: "piped exr sequence", canDemux: true, canMux: false),
        .init(name: "fits", description: "Flexible Image Transport System", canDemux: true, canMux: false),
        .init(
            name: "dash", description: "MPEG-DASH (Dynamic Adaptive Streaming over HTTP)", canDemux: true, canMux: true),
        .init(
            name: "f32be", description: "PCM 32-bit floating-point big-endian", canDemux: false,
            canMux: true),
        .init(
            name: "f32le", description: "PCM 32-bit floating-point little-endian", canDemux: false,
            canMux: true),
        .init(
            name: "f64be", description: "PCM 64-bit floating-point big-endian", canDemux: false,
            canMux: true),
        .init(
            name: "f64le", description: "PCM 64-bit floating-point little-endian", canDemux: false,
            canMux: true),
        .init(name: "flac", description: "raw FLAC", canDemux: true, canMux: false),
        .init(name: "farbfeld", description: "Farbfeld 16-bit RGBA image", canDemux: true, canMux: true),
        .init(name: "flv", description: "FLV (Flash Video)", canDemux: true, canMux: true),
        .init(name: "gif", description: "CompuServe Graphics Interchange Format (GIF)", canDemux: true, canMux: true),
        .init(name: "h264", description: "raw H.264 video (Annex-B)", canDemux: true, canMux: false),
        .init(name: "hash", description: "Hash testing (SHA256)", canDemux: false, canMux: true),
        .init(name: "hevc", description: "raw HEVC video (Annex-B)", canDemux: true, canMux: false),
        .init(
            name: "heic", description: "High Efficiency Image File Format", canDemux: true, canMux: true),
        .init(name: "hls", description: "Apple HTTP Live Streaming", canDemux: false, canMux: true),
        .init(name: "iff", description: "IFF (Interchange File Format)", canDemux: true, canMux: false),
        .init(name: "image2", description: "image2 sequence", canDemux: true, canMux: true),
        .init(name: "ivf", description: "On2 IVF (VP8/VP9/AV1 elementary)", canDemux: true, canMux: true),
        .init(name: "jpeg", description: "JPEG image", canDemux: true, canMux: true),
        .init(name: "lavfi", description: "Libavfilter virtual input source", canDemux: true, canMux: false),
        .init(name: "lrc", description: "LRC lyrics", canDemux: true, canMux: true),
        .init(name: "md5", description: "MD5 testing", canDemux: false, canMux: true),
        .init(name: "microdvd", description: "MicroDVD subtitle format", canDemux: true, canMux: true),
        .init(name: "m4a", description: "QuickTime / MOV / M4A", canDemux: true, canMux: true),
        .init(name: "m4v", description: "raw MPEG-4 video / M4V", canDemux: true, canMux: true),
        .init(name: "matroska", description: "Matroska (native EBML)", canDemux: true, canMux: true),
        .init(name: "mov", description: "QuickTime / MOV", canDemux: true, canMux: true),
        .init(name: "mp3", description: "MP3 (MPEG audio layer 3)", canDemux: true, canMux: false),
        .init(name: "mp4", description: "MP4 (MPEG-4 Part 14)", canDemux: true, canMux: true),
        .init(name: "mpeg", description: "MPEG-1/2 Program Stream", canDemux: true, canMux: false),
        .init(
            name: "mpegts", description: "MPEG-TS (MPEG-2 Transport Stream)", canDemux: true, canMux: true
        ),
        .init(name: "mxf", description: "MXF (Material eXchange Format)", canDemux: true, canMux: false),
        .init(name: "null", description: "raw null video/audio", canDemux: false, canMux: true),
        .init(name: "nut", description: "NUT", canDemux: true, canMux: false),
        .init(name: "ogg", description: "Ogg (Vorbis/Opus/Theora)", canDemux: true, canMux: true),
        .init(name: "opus", description: "Ogg Opus", canDemux: true, canMux: true),
        .init(name: "pam", description: "PAM (Portable AnyMap) image", canDemux: true, canMux: true),
        .init(name: "pbm_pipe", description: "piped pbm sequence", canDemux: true, canMux: true),
        .init(name: "pcx_pipe", description: "piped pcx sequence", canDemux: true, canMux: false),
        .init(name: "pfm_pipe", description: "piped pfm sequence", canDemux: true, canMux: true),
        .init(name: "psd_pipe", description: "piped psd sequence", canDemux: true, canMux: false),
        .init(name: "pgm", description: "PGM (Portable GrayMap) image", canDemux: true, canMux: true),
        .init(name: "png", description: "PNG image", canDemux: true, canMux: true),
        .init(name: "ppm", description: "PPM (Portable PixelMap) image", canDemux: true, canMux: true),
        .init(name: "qoi_pipe", description: "piped qoi sequence", canDemux: true, canMux: true),
        .init(name: "rawvideo", description: "raw video", canDemux: true, canMux: true),
        .init(
            name: "s16be", description: "PCM signed 16-bit big-endian", canDemux: false, canMux: true),
        .init(
            name: "s16le", description: "PCM signed 16-bit little-endian", canDemux: false, canMux: true),
        .init(
            name: "s24be", description: "PCM signed 24-bit big-endian", canDemux: false, canMux: true),
        .init(
            name: "s24le", description: "PCM signed 24-bit little-endian", canDemux: false, canMux: true),
        .init(
            name: "s32be", description: "PCM signed 32-bit big-endian", canDemux: false, canMux: true),
        .init(
            name: "s32le", description: "PCM signed 32-bit little-endian", canDemux: false, canMux: true),
        .init(name: "s8", description: "PCM signed 8-bit", canDemux: false, canMux: true),
        .init(name: "sbv", description: "YouTube SubViewer subtitle", canDemux: false, canMux: true),
        .init(name: "sgi_pipe", description: "piped sgi sequence", canDemux: true, canMux: false),
        .init(name: "srt", description: "SubRip subtitle", canDemux: true, canMux: true),
        .init(name: "tiff", description: "TIFF image", canDemux: true, canMux: true),
        .init(name: "ttml", description: "TTML subtitle", canDemux: false, canMux: true),
        .init(name: "u8", description: "PCM unsigned 8-bit", canDemux: false, canMux: true),
        .init(name: "voc", description: "Creative Voice", canDemux: true, canMux: false),
        .init(name: "w64", description: "Sony Wave64", canDemux: true, canMux: false),
        .init(name: "wav", description: "WAV / WAVE (Waveform Audio)", canDemux: true, canMux: true),
        .init(name: "webm", description: "WebM (native EBML)", canDemux: true, canMux: true),
        .init(name: "webvtt", description: "WebVTT subtitle", canDemux: true, canMux: true),
        .init(name: "webp", description: "WebP image", canDemux: true, canMux: false),
        .init(name: "yuv4mpegpipe", description: "YUV4MPEG pipe", canDemux: true, canMux: true),
    ]

    public static let codecs: [CodecInfo] = [
        .init(
            name: "aac", description: "AAC (Advanced Audio Coding) via AudioToolbox", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "aac_he", description: "HE-AAC via AudioToolbox", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "ac3", description: "ATSC A/52A (AC-3) via AudioToolbox", kind: "A", canDecode: true,
            canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "alac", description: "ALAC (Apple Lossless Audio Codec)", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(
            name: "ass", description: "ASS (Advanced SubStation Alpha) subtitle", kind: "S",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "av1", description: "Alliance for Open Media AV1 (hardware decode)", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "bmp", description: "BMP (Windows and OS/2 bitmap)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "eac3", description: "ATSC A/52B (E-AC-3) via AudioToolbox", kind: "A", canDecode: true,
            canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "flac", description: "FLAC (Free Lossless Audio Codec)", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(
            name: "gif", description: "CompuServe GIF (ImageIO)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "h264", description: "H.264 / AVC / MPEG-4 AVC (VideoToolbox)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "heic", description: "HEIC image (ImageIO)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "hevc", description: "H.265 / HEVC (VideoToolbox)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "jpeg", description: "JPEG image (ImageIO)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "mjpeg", description: "Motion JPEG (VideoToolbox)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "mov_text", description: "3GPP Timed Text subtitle", kind: "S", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "mp3", description: "MP3 (MPEG audio layer 3)", kind: "A", canDecode: true,
            canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "opus", description: "Opus (in CAF/MP4/MKV via AudioToolbox)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "pam", description: "PAM (Portable AnyMap) image", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_alaw", description: "PCM A-law (G.711) via AudioToolbox", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "pcm_f32be", description: "PCM 32-bit floating point big-endian", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_f32le", description: "PCM 32-bit floating point little-endian", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_f64be", description: "PCM 64-bit floating point big-endian", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_f64le", description: "PCM 64-bit floating point little-endian", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_mulaw", description: "PCM mu-law (G.711) via AudioToolbox", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "pcm_s16be", description: "PCM signed 16-bit big-endian", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s16le", description: "PCM signed 16-bit little-endian", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s24be", description: "PCM signed 24-bit big-endian", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s24le", description: "PCM signed 24-bit little-endian", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s32be", description: "PCM signed 32-bit big-endian", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s32le", description: "PCM signed 32-bit little-endian", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s8", description: "PCM signed 8-bit", kind: "A", canDecode: true, canEncode: true,
            isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_u8", description: "PCM unsigned 8-bit", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pgm", description: "PGM (Portable GrayMap) image", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "png", description: "PNG (Portable Network Graphics) image", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "ppm", description: "PPM (Portable PixelMap) image", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "prores", description: "Apple ProRes 422 (VideoToolbox)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "prores4444", description: "Apple ProRes 4444 (VideoToolbox)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "prores_hq", description: "Apple ProRes 422 HQ (VideoToolbox)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "prores_lt", description: "Apple ProRes 422 LT (VideoToolbox)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "prores_proxy", description: "Apple ProRes 422 Proxy (VideoToolbox)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "rawvideo", description: "raw uncompressed video", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "srt", description: "SubRip subtitle", kind: "S", canDecode: true, canEncode: true,
            isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "tiff", description: "TIFF image (ImageIO)", kind: "V", canDecode: true,
            canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "webp", description: "WebP image (ImageIO decode)", kind: "V", canDecode: true,
            canEncode: false, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "webvtt", description: "WebVTT subtitle", kind: "S", canDecode: true, canEncode: true,
            isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "adpcm_ima_wav", description: "ADPCM IMA WAV (pure Swift)", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "adpcm_ms", description: "ADPCM Microsoft (pure Swift)", kind: "A", canDecode: true,
            canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "pcm_u16le", description: "PCM unsigned 16-bit little-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "mp2", description: "MP2 (MPEG audio layer 2) header parser", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "qoi", description: "QOI (Quite OK Image, pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "targa", description: "Truevision Targa image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "roq_dpcm", description: "DPCM id RoQ (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "farbfeld", description: "Farbfeld 16-bit RGBA image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pbm", description: "PBM (Portable BitMap) image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_u24le", description: "PCM unsigned 24-bit little-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_u32le", description: "PCM unsigned 32-bit little-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "sol_dpcm", description: "DPCM Sol (pure Swift)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "adpcm_yamaha", description: "ADPCM Yamaha AICA (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "pcm_u16be", description: "PCM unsigned 16-bit big-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_u24be", description: "PCM unsigned 24-bit big-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_u32be", description: "PCM unsigned 32-bit big-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pfm", description: "PFM (Portable FloatMap) HDR image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "dts", description: "DCA (DTS Coherent Acoustics) bitstream parser", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "theora", description: "Theora bitstream parser (Ogg)", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "truehd", description: "TrueHD bitstream parser", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(
            name: "vorbis", description: "Vorbis bitstream parser (Ogg)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "vp8", description: "On2 VP8 bitstream parser (IVF/WebM)", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "vp9", description: "Google VP9 bitstream parser (IVF/WebM)", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
    ]

    public static let filters: [FilterInfo] = [
        .init(
            name: "acompressor", signature: "A->A", description: "Dynamic range compressor via vDSP."),
        .init(name: "aecho", signature: "A->A", description: "Add echoing to the audio."),
        .init(name: "afade", signature: "A->A", description: "Fade the input audio in or out."),
        .init(name: "afftdn", signature: "A->A", description: "Denoise audio samples with spectral gating."),
        .init(name: "acrusher", signature: "A->A", description: "Reduce audio bit resolution."),
        .init(name: "agate", signature: "A->A", description: "Audio noise gate."),
        .init(name: "asubboost", signature: "A->A", description: "Boost subwoofer frequencies."),
        .init(name: "avgblur", signature: "V->V", description: "Apply Average Blur filter."),
        .init(name: "colorbalance", signature: "V->V", description: "Adjust the color balance."),
        .init(name: "colorlevels", signature: "V->V", description: "Adjust the color levels."),
        .init(name: "crossfeed", signature: "A->A", description: "Apply headphone crossfeed filter."),
        .init(name: "deband", signature: "V->V", description: "Debands video."),
        .init(name: "extractplanes", signature: "V->V", description: "Extract planes as grayscale frames."),
        .init(
            name: "extrastereo", signature: "A->A", description: "Increase difference between stereo audio channels."),
        .init(name: "fillborders", signature: "V->V", description: "Fill borders of the input video."),
        .init(name: "histeq", signature: "V->V", description: "Apply global color histogram equalization."),
        .init(name: "pan", signature: "A->A", description: "Remix channels with coefficients."),
        .init(name: "shuffleplanes", signature: "V->V", description: "Shuffle video planes."),
        .init(name: "tremolo", signature: "A->A", description: "Apply sinusoidal amplitude modulation."),
        .init(name: "aphaser", signature: "A->A", description: "Add a phasing effect to the audio."),
        .init(name: "apulsator", signature: "A->A", description: "Audio pulsator."),
        .init(name: "dilation", signature: "V->V", description: "Apply dilation effect."),
        .init(name: "erosion", signature: "V->V", description: "Apply erosion effect."),
        .init(name: "haas", signature: "A->A", description: "Apply Haas Stereo Enhancer."),
        .init(name: "noise", signature: "V->V", description: "Add noise."),
        .init(name: "sobel", signature: "V->V", description: "Apply sobel operator."),
        .init(name: "vibrato", signature: "A->A", description: "Sinusoidal phase modulation."),
        .init(name: "aexciter", signature: "A->A", description: "Enhance high frequency part of audio."),
        .init(name: "asoftclip", signature: "A->A", description: "Audio Soft Clipper."),
        .init(name: "crystalizer", signature: "A->A", description: "Simple audio noise sharpening filter."),
        .init(name: "earwax", signature: "A->A", description: "Widen the stereo image."),
        .init(name: "posterize", signature: "V->V", description: "Reduce number of color levels."),
        .init(name: "prewitt", signature: "V->V", description: "Apply prewitt operator."),
        .init(name: "roberts", signature: "V->V", description: "Apply roberts cross operator."),
        .init(name: "solarize", signature: "V->V", description: "Apply Sabattier solarization effect."),
        .init(name: "stereowiden", signature: "A->A", description: "Apply stereo widening effect."),
        .init(name: "threshold", signature: "V->V", description: "Threshold first video stream."),
        .init(name: "aclip", signature: "A->A", description: "Hard clip audio samples."),
        .init(
            name: "acontrast", signature: "A->A",
            description: "Simple audio dynamic range compression/expansion filter."),
        .init(name: "adeclick", signature: "A->A", description: "Remove impulsive noise from input audio."),
        .init(name: "adynamicsmooth", signature: "A->A", description: "Apply Dynamic Smoothing of input audio."),
        .init(name: "areverse", signature: "A->A", description: "Reverse an audio clip."),
        .init(name: "bs2b", signature: "A->A", description: "Bauer stereo-to-binaural filter."),
        .init(name: "despill", signature: "V->V", description: "Despill video."),
        .init(name: "emboss", signature: "V->V", description: "Apply emboss convolution filter."),
        .init(name: "exposure", signature: "V->V", description: "Adjust exposure of the video stream."),
        .init(name: "kirsch", signature: "V->V", description: "Apply kirsch operator."),
        .init(name: "laplacian", signature: "V->V", description: "Apply laplacian edge operator."),
        .init(name: "monochrome", signature: "V->V", description: "Convert video to gray using custom color filter."),
        .init(
            name: "amerge", signature: "N->A",
            description: "Merge two or more audio streams into a single multi-channel stream."),
        .init(name: "channelsplit", signature: "A->N", description: "Split audio into per-channel streams."),
        .init(name: "chromakey", signature: "V->V", description: "Turns a certain color into transparency."),
        .init(name: "chromashift", signature: "V->V", description: "Shift chroma channels horizontally."),
        .init(name: "colorkey", signature: "V->V", description: "Turns a certain color into transparency."),
        .init(name: "curves", signature: "V->V", description: "Adjust components curves via LUT."),
        .init(name: "dcshift", signature: "A->A", description: "Apply a DC shift to the audio."),
        .init(name: "drawtext", signature: "V->V", description: "Draw text on top of video frames using CoreText."),
        .init(name: "edgedetect", signature: "V->V", description: "Detect edges via vImage convolution."),
        .init(name: "flanger", signature: "A->A", description: "Apply a flanging effect to the audio."),
        .init(name: "lenscorrection", signature: "V->V", description: "Rectify image by correcting lens distortion."),
        .init(name: "lutrgb", signature: "V->V", description: "Compute and apply expression LUT to RGB channels."),
        .init(name: "speechnorm", signature: "A->A", description: "Speech normalizer."),
        .init(name: "stereotools", signature: "A->A", description: "Adjust stereo balance and phase."),
        .init(name: "vignette", signature: "V->V", description: "Make or reverse a vignette effect."),
        .init(
            name: "aformat", signature: "A->A",
            description: "Convert audio sample format, sample rate, or channels."),
        .init(name: "alimiter", signature: "A->A", description: "Peak limiter via vDSP."),
        .init(
            name: "allpass", signature: "A->A",
            description: "Apply a two-pole all-pass filter via vDSP.Biquad."),
        .init(name: "amix", signature: "N->A", description: "Audio mixing via vDSP."),
        .init(name: "anoisesrc", signature: "|->A", description: "Generate audio noise signal."),
        .init(
            name: "anull", signature: "A->A", description: "Pass audio source unchanged to the output."),
        .init(name: "anullsrc", signature: "|->A", description: "Null audio source."),
        .init(
            name: "aresample", signature: "A->A", description: "Resample audio data via AudioToolbox."),
        .init(
            name: "atempo", signature: "A->A", description: "Adjust audio tempo without changing pitch."),
        .init(
            name: "bandpass", signature: "A->A",
            description: "Apply a two-pole Butterworth band-pass filter via vDSP.Biquad."),
        .init(
            name: "bandreject", signature: "A->A",
            description: "Apply a band-reject notch filter via vDSP.Biquad."),
        .init(
            name: "bass", signature: "A->A", description: "Boost or cut low frequencies via vDSP.Biquad."),
        .init(
            name: "boxblur", signature: "V->V",
            description: "Blur the input video using Accelerate vImage box convolution."),
        .init(name: "color", signature: "|->V", description: "Provide an uniformly colored input."),
        .init(
            name: "colorchannelmixer", signature: "V->V",
            description: "Adjust video channels via Accelerate color matrix."),
        .init(name: "concat", signature: "N->N", description: "Concatenate audio and video streams."),
        .init(name: "crop", signature: "V->V", description: "Crop the input video to W:H[:X:Y]."),
        .init(
            name: "drawbox", signature: "V->V", description: "Draw a colored box on the input video."),
        .init(
            name: "dynaudnorm", signature: "A->A", description: "Dynamic RMS loudness normalization."),
        .init(
            name: "eq", signature: "V->V",
            description: "Adjust brightness, contrast, saturation, and gamma via Accelerate vImage."),
        .init(
            name: "equalizer", signature: "A->A",
            description: "Apply two-pole peaking equalization filter via vDSP.Biquad."),
        .init(name: "fade", signature: "V->V", description: "Fade-in/out applied to input video."),
        .init(
            name: "format", signature: "V->V",
            description: "Convert the input video to one of the specified pixel formats."),
        .init(name: "fps", signature: "V->V", description: "Force constant frame rate."),
        .init(
            name: "gblur", signature: "V->V",
            description: "Apply Gaussian-like blur via Accelerate vImage tent convolution."),
        .init(name: "hflip", signature: "V->V", description: "Horizontally flip the input video."),
        .init(
            name: "highpass", signature: "A->A", description: "Apply a high-pass filter via vDSP.Biquad."),
        .init(
            name: "highshelf", signature: "A->A",
            description: "Apply a high-shelf equalization filter via vDSP.Biquad."),
        .init(name: "hstack", signature: "N->V", description: "Stack video inputs horizontally."),
        .init(
            name: "hue", signature: "V->V",
            description: "Adjust the hue, saturation, and brightness of the input video."),
        .init(name: "loudnorm", signature: "A->A", description: "Dynamic RMS loudness normalization."),
        .init(
            name: "lowpass", signature: "A->A", description: "Apply a low-pass filter via vDSP.Biquad."),
        .init(
            name: "lowshelf", signature: "A->A",
            description: "Apply a low-shelf equalization filter via vDSP.Biquad."),
        .init(name: "negate", signature: "V->V", description: "Negate (invert) input video."),
        .init(name: "notch", signature: "A->A", description: "Apply a notch filter via vDSP.Biquad."),
        .init(
            name: "null", signature: "V->V", description: "Pass video source unchanged to the output."),
        .init(
            name: "overlay", signature: "VV->V",
            description: "Overlay a video source on top of the input."),
        .init(name: "pad", signature: "V->V", description: "Pad the input video."),
        .init(name: "rgbtestsrc", signature: "|->V", description: "Generate RGB test pattern."),
        .init(
            name: "rotate", signature: "V->V",
            description: "Rotate the input image via Accelerate vImage."),
        .init(
            name: "scale", signature: "V->V",
            description: "Scale the input video size via Accelerate vImage."),
        .init(
            name: "sepia", signature: "V->V",
            description: "Apply sepia color tone via Accelerate color matrix."),
        .init(name: "setpts", signature: "V->V", description: "Set PTS for the output video frame."),
        .init(name: "silencedetect", signature: "A->A", description: "Detect silence in audio stream."),
        .init(name: "sine", signature: "|->A", description: "Generate sine wave audio signal."),
        .init(name: "smptebars", signature: "|->V", description: "Generate SMPTE color bars pattern."),
        .init(name: "testsrc", signature: "|->V", description: "Generate test video pattern."),
        .init(name: "testsrc2", signature: "|->V", description: "Generate test2 video pattern."),
        .init(
            name: "transpose", signature: "V->V",
            description: "Transpose rows with columns and optionally flip."),
        .init(
            name: "treble", signature: "A->A",
            description: "Boost or cut high frequencies via vDSP.Biquad."),
        .init(
            name: "unsharp", signature: "V->V",
            description: "Sharpen input video via Accelerate vImage convolution."),
        .init(name: "vflip", signature: "V->V", description: "Vertically flip the input video."),
        .init(
            name: "volume", signature: "A->A",
            description: "Change input audio volume (linear multiplier or dB)."),
        .init(
            name: "volumedetect", signature: "A->A",
            description: "Detect mean and peak volume in audio stream."),
        .init(name: "vstack", signature: "N->V", description: "Stack video inputs vertically."),
        .init(name: "yadif", signature: "V->V", description: "Deinterlace the input image."),
    ]

    public static func renderVersion(toolName: String) -> String {
        """
        \(toolName) version \(version) (SwiftFFmpeg, FFmpeg 9.1 CLI compatibility)
        built with \(swiftVersionDescription)
        configuration: --native-swift --enable-avfoundation --enable-videotoolbox --enable-audiotoolbox --enable-accelerate --enable-imageio --enable-avfaudio
        AVFoundation   native macOS 27
        VideoToolbox   native macOS 27
        AudioToolbox   native macOS 27
        Accelerate     native vImage + vDSP
        ImageIO        native CGImageDestination
        """
    }

    public static func renderFormats(demuxersOnly: Bool = false, muxersOnly: Bool = false) -> String {
        var lines = [
            "File formats:",
            " D. = Demuxing supported",
            " .E = Muxing supported",
            " --",
        ]
        for fmt in formats {
            if demuxersOnly && !fmt.canDemux { continue }
            if muxersOnly && !fmt.canMux { continue }
            let d = fmt.canDemux ? "D" : " "
            let e = fmt.canMux ? "E" : " "
            let padded = fmt.name.padding(toLength: 15, withPad: " ", startingAt: 0)
            lines.append(" \(d)\(e) \(padded) \(fmt.description)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderCodecs(decodersOnly: Bool = false, encodersOnly: Bool = false) -> String {
        var lines = [
            "Codecs:",
            " D..... = Decoding supported",
            " .E.... = Encoding supported",
            " ..V... = Video codec",
            " ..A... = Audio codec",
            " ..S... = Subtitle codec",
            " ...I.. = Intra frame-only codec",
            " ....L. = Lossy compression",
            " .....S = Lossless compression",
            " -------",
        ]
        for codec in codecs {
            if decodersOnly && !codec.canDecode { continue }
            if encodersOnly && !codec.canEncode { continue }
            let d = codec.canDecode ? "D" : "."
            let e = codec.canEncode ? "E" : "."
            let i = codec.isIntraOnly ? "I" : "."
            let l = codec.isLossy ? "L" : "."
            let s = codec.isLossless ? "S" : "."
            let padded = codec.name.padding(toLength: 20, withPad: " ", startingAt: 0)
            lines.append(" \(d)\(e)\(codec.kind)\(i)\(l)\(s) \(padded) \(codec.description)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderFilters() -> String {
        var lines = [
            "Filters:",
            "  T.. = Timeline support",
            "  .S. = Slice threading",
            "  A = Audio input/output",
            "  V = Video input/output",
            "  N = Dynamic number and/or type of input/output",
            "  | = Source or sink filter",
            "  ------",
        ]
        for filter in filters {
            let paddedName = filter.name.padding(toLength: 17, withPad: " ", startingAt: 0)
            let paddedSig = filter.signature.padding(toLength: 10, withPad: " ", startingAt: 0)
            lines.append(" ... \(paddedName) \(paddedSig) \(filter.description)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderPixelFormats() -> String {
        var lines = [
            "Pixel formats:",
            "I.... = Supported Input  format for conversion",
            ".O... = Supported Output format for conversion",
            "FLAGS NAME            NB_COMPONENTS BITS_PER_PIXEL",
            "-----",
        ]
        for fmt in RawPixelFormat.allCases {
            let padded = fmt.rawValue.padding(toLength: 15, withPad: " ", startingAt: 0)
            lines.append("IO... \(padded) \(fmt.componentCount)             \(fmt.bitsPerPixel)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderSampleFormats() -> String {
        let samples: [(String, Int)] = [
            ("u8", 8),
            ("s8", 8),
            ("s16", 16),
            ("s24", 24),
            ("s24be", 24),
            ("s32", 32),
            ("s32be", 32),
            ("flt", 32),
            ("fltbe", 32),
            ("dbl", 64),
            ("dblbe", 64),
        ]
        var lines = ["name   depth"]
        for (name, depth) in samples {
            let padded = name.padding(toLength: 6, withPad: " ", startingAt: 0)
            lines.append("\(padded) \(depth)")
        }
        return lines.joined(separator: "\n")
    }

    public static func renderProtocols() -> String {
        """
        Supported file protocols:
        Input:
          cache
          concat
          crypto
          data
          file
          http
          https
          md5
          pipe
          rtmp
          rtp
          rtsp
          sha256
          subfile
          tcp
          tee
          udp
        Output:
          file
          pipe
          rtmp
          rtp
          tcp
          tee
          udp
        """
    }
}
