import Foundation

public enum Capabilities {
    public static let version = "1.9.0"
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
        case "y4m": "yuv4mpegpipe"
        case "ff": "farbfeld"
        case "tga": "targa"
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
        .init(name: "3g2", description: "3GP2 (3GPP2 file format)", canDemux: true, canMux: true),
        .init(name: "3gp", description: "3GP (3GPP file format)", canDemux: true, canMux: true),
        .init(name: "aac", description: "raw ADTS AAC (Advanced Audio Coding)", canDemux: true, canMux: false),
        .init(name: "adpcm_g726", description: "raw ITU-T G.726 32kbps ADPCM", canDemux: true, canMux: true),
        .init(name: "adpcm_ima_wav", description: "raw IMA ADPCM audio", canDemux: true, canMux: true),
        .init(name: "adpcm_ms", description: "raw Microsoft ADPCM audio", canDemux: true, canMux: true),
        .init(name: "adpcm_yamaha", description: "raw Yamaha AICA ADPCM audio", canDemux: true, canMux: true),
        .init(name: "aiff", description: "Audio IFF", canDemux: true, canMux: true),
        .init(name: "alaw", description: "PCM A-law (G.711)", canDemux: true, canMux: true),
        .init(name: "alias_pix", description: "Alias/Wavefront PIX image", canDemux: true, canMux: true),
        .init(
            name: "ass", description: "SSA (SubStation Alpha) subtitle", canDemux: true, canMux: true),
        .init(name: "au", description: "Sun AU", canDemux: true, canMux: true),
        .init(
            name: "avfoundation", description: "AVFoundation input device", canDemux: true, canMux: false),
        .init(name: "avi", description: "AVI (Audio Video Interleaved)", canDemux: true, canMux: true),
        .init(name: "bmp", description: "BMP (Windows and OS/2 bitmap)", canDemux: true, canMux: true),
        .init(name: "caf", description: "Apple Core Audio Format", canDemux: true, canMux: true),
        .init(name: "concat", description: "Virtual concatenation script", canDemux: true, canMux: false),
        .init(name: "crc", description: "CRC testing (Adler-32)", canDemux: false, canMux: true),
        .init(
            name: "dash", description: "MPEG-DASH (Dynamic Adaptive Streaming over HTTP)", canDemux: true,
            canMux: true),
        .init(name: "dfpwm", description: "raw DFPWM1a 1-bit audio", canDemux: true, canMux: true),
        .init(
            name: "f16le", description: "PCM 16-bit floating-point little-endian", canDemux: true,
            canMux: true),
        .init(
            name: "f24le", description: "PCM 24-bit floating-point little-endian", canDemux: true,
            canMux: true),
        .init(
            name: "f32be", description: "PCM 32-bit floating-point big-endian", canDemux: true,
            canMux: true),
        .init(
            name: "f32le", description: "PCM 32-bit floating-point little-endian", canDemux: true,
            canMux: true),
        .init(
            name: "f64be", description: "PCM 64-bit floating-point big-endian", canDemux: true,
            canMux: true),
        .init(
            name: "f64le", description: "PCM 64-bit floating-point little-endian", canDemux: true,
            canMux: true),
        .init(name: "farbfeld", description: "Farbfeld 16-bit RGBA image", canDemux: true, canMux: true),
        .init(name: "ffmetadata", description: "FFmpeg metadata in text", canDemux: true, canMux: true),
        .init(name: "flac", description: "raw FLAC", canDemux: true, canMux: true),
        .init(name: "flv", description: "FLV (Flash Video)", canDemux: true, canMux: true),
        .init(name: "framecrc", description: "framecrc testing (Adler-32)", canDemux: false, canMux: true),
        .init(name: "g722", description: "raw ITU-T G.722 wideband ADPCM", canDemux: true, canMux: true),
        .init(
            name: "gif", description: "CompuServe Graphics Interchange Format (GIF)", canDemux: true,
            canMux: true),
        .init(name: "hash", description: "Hash testing (SHA256)", canDemux: false, canMux: true),
        .init(
            name: "hdr_pipe", description: "piped hdr sequence (Radiance RGBE)", canDemux: true,
            canMux: true),
        .init(
            name: "heic", description: "High Efficiency Image File Format", canDemux: true, canMux: true),
        .init(name: "hls", description: "Apple HTTP Live Streaming", canDemux: true, canMux: true),
        .init(name: "image2", description: "image2 sequence", canDemux: true, canMux: true),
        .init(name: "ivf", description: "On2 IVF (VP8/VP9/AV1 elementary)", canDemux: true, canMux: true),
        .init(name: "jpeg", description: "JPEG image", canDemux: true, canMux: true),
        .init(name: "lavfi", description: "Libavfilter virtual input source", canDemux: true, canMux: false),
        .init(name: "lrc", description: "LRC lyrics", canDemux: true, canMux: true),
        .init(name: "m4a", description: "QuickTime / MOV / M4A", canDemux: true, canMux: true),
        .init(name: "m4v", description: "raw MPEG-4 video / M4V", canDemux: true, canMux: true),
        .init(name: "matroska", description: "Matroska (native EBML)", canDemux: true, canMux: true),
        .init(name: "md5", description: "MD5 testing", canDemux: false, canMux: true),
        .init(name: "microdvd", description: "MicroDVD subtitle format", canDemux: true, canMux: true),
        .init(name: "mov", description: "QuickTime / MOV", canDemux: true, canMux: true),
        .init(name: "mp3", description: "MP3 (MPEG audio layer 3)", canDemux: true, canMux: true),
        .init(name: "mp4", description: "MP4 (MPEG-4 Part 14)", canDemux: true, canMux: true),
        .init(
            name: "mpegts", description: "MPEG-TS (MPEG-2 Transport Stream)", canDemux: true, canMux: true),
        .init(name: "mpl2", description: "MPL2 subtitles", canDemux: true, canMux: false),
        .init(name: "mulaw", description: "PCM mu-law (G.711)", canDemux: true, canMux: true),
        .init(name: "null", description: "raw null video/audio", canDemux: false, canMux: true),
        .init(name: "ogg", description: "Ogg (Opus)", canDemux: true, canMux: true),
        .init(name: "opus", description: "Ogg Opus", canDemux: true, canMux: true),
        .init(name: "pam", description: "PAM (Portable AnyMap) image", canDemux: true, canMux: true),
        .init(name: "pbm_pipe", description: "piped pbm sequence", canDemux: true, canMux: true),
        .init(name: "pcx_pipe", description: "piped pcx sequence", canDemux: true, canMux: true),
        .init(name: "pfm_pipe", description: "piped pfm sequence", canDemux: true, canMux: true),
        .init(name: "pgm", description: "PGM (Portable GrayMap) image", canDemux: true, canMux: true),
        .init(
            name: "phm_pipe", description: "piped phm sequence (Portable HalfMap)", canDemux: true,
            canMux: true),
        .init(name: "png", description: "PNG image", canDemux: true, canMux: true),
        .init(name: "ppm", description: "PPM (Portable PixelMap) image", canDemux: true, canMux: true),
        .init(name: "qoi_pipe", description: "piped qoi sequence", canDemux: true, canMux: true),
        .init(name: "rawvideo", description: "raw video", canDemux: true, canMux: true),
        .init(name: "roq_dpcm", description: "raw id RoQ DPCM audio", canDemux: true, canMux: true),
        .init(
            name: "s16be", description: "PCM signed 16-bit big-endian", canDemux: true, canMux: true),
        .init(
            name: "s16le", description: "PCM signed 16-bit little-endian", canDemux: true, canMux: true),
        .init(
            name: "s24be", description: "PCM signed 24-bit big-endian", canDemux: true, canMux: true),
        .init(
            name: "s24daud", description: "PCM D-Cinema signed 24-bit big-endian", canDemux: true,
            canMux: true),
        .init(
            name: "s24le", description: "PCM signed 24-bit little-endian", canDemux: true, canMux: true),
        .init(
            name: "s32be", description: "PCM signed 32-bit big-endian", canDemux: true, canMux: true),
        .init(
            name: "s32le", description: "PCM signed 32-bit little-endian", canDemux: true, canMux: true),
        .init(name: "s8", description: "PCM signed 8-bit", canDemux: true, canMux: true),
        .init(name: "sbv", description: "YouTube SubViewer subtitle", canDemux: false, canMux: true),
        .init(name: "sgi_pipe", description: "piped sgi sequence", canDemux: true, canMux: true),
        .init(name: "srt", description: "SubRip subtitle", canDemux: true, canMux: true),
        .init(name: "targa", description: "Truevision Targa image", canDemux: true, canMux: true),
        .init(name: "tiff", description: "TIFF image", canDemux: true, canMux: true),
        .init(name: "tta", description: "TTA (True Audio)", canDemux: true, canMux: true),
        .init(name: "ttml", description: "TTML subtitle", canDemux: false, canMux: true),
        .init(
            name: "u16be", description: "PCM unsigned 16-bit big-endian", canDemux: true, canMux: true),
        .init(
            name: "u16le", description: "PCM unsigned 16-bit little-endian", canDemux: true, canMux: true),
        .init(
            name: "u24be", description: "PCM unsigned 24-bit big-endian", canDemux: true, canMux: true),
        .init(
            name: "u24le", description: "PCM unsigned 24-bit little-endian", canDemux: true, canMux: true),
        .init(
            name: "u32be", description: "PCM unsigned 32-bit big-endian", canDemux: true, canMux: true),
        .init(
            name: "u32le", description: "PCM unsigned 32-bit little-endian", canDemux: true, canMux: true),
        .init(name: "u8", description: "PCM unsigned 8-bit", canDemux: true, canMux: true),
        .init(name: "wav", description: "WAV / WAVE (Waveform Audio)", canDemux: true, canMux: true),
        .init(name: "wbmp_pipe", description: "piped wbmp sequence", canDemux: true, canMux: true),
        .init(name: "webm", description: "WebM (native EBML)", canDemux: true, canMux: true),
        .init(name: "webp", description: "WebP image", canDemux: true, canMux: true),
        .init(name: "webvtt", description: "WebVTT subtitle", canDemux: true, canMux: true),
        .init(name: "wv", description: "raw WavPack", canDemux: true, canMux: true),
        .init(name: "xbm_pipe", description: "piped xbm sequence", canDemux: true, canMux: true),
        .init(name: "yuv4mpegpipe", description: "YUV4MPEG pipe", canDemux: true, canMux: true),
        // v1.7 Apple-framework image/pipe formats, text subtitles, raw ES & simple audio containers
        .init(name: "ac3", description: "raw AC-3", canDemux: true, canMux: true),
        .init(name: "adts", description: "ADTS AAC (Advanced Audio Coding)", canDemux: true, canMux: true),
        .init(name: "amr", description: "3GPP AMR", canDemux: true, canMux: true),
        .init(name: "amrnb", description: "raw AMR-NB", canDemux: true, canMux: false),
        .init(name: "amrwb", description: "raw AMR-WB", canDemux: true, canMux: false),
        .init(name: "apng", description: "Animated Portable Network Graphics", canDemux: true, canMux: true),
        .init(name: "aqtitle", description: "AQTitle subtitles", canDemux: true, canMux: false),
        .init(name: "astc", description: "ASTC (Adaptive Scalable Texture Compression)", canDemux: true, canMux: true),
        .init(name: "av1", description: "AV1 Annex B", canDemux: true, canMux: false),
        .init(name: "avr", description: "AVR (Audio Visual Research)", canDemux: true, canMux: false),
        .init(name: "bmp_pipe", description: "piped bmp sequence", canDemux: true, canMux: false),
        .init(name: "data", description: "raw data", canDemux: true, canMux: true),
        .init(name: "dds_pipe", description: "piped dds sequence", canDemux: true, canMux: false),
        .init(name: "dpx_pipe", description: "piped dpx sequence", canDemux: true, canMux: false),
        .init(name: "eac3", description: "raw E-AC-3", canDemux: true, canMux: true),
        .init(name: "exr_pipe", description: "piped exr sequence", canDemux: true, canMux: false),
        .init(name: "f4v", description: "F4V Adobe Flash Video", canDemux: false, canMux: true),
        .init(name: "g726", description: "raw big-endian G.726", canDemux: true, canMux: true),
        .init(name: "gif_pipe", description: "piped gif sequence", canDemux: true, canMux: false),
        .init(name: "h264", description: "raw H.264 video", canDemux: true, canMux: true),
        .init(name: "hevc", description: "raw HEVC video", canDemux: true, canMux: true),
        .init(name: "ico", description: "Microsoft Windows ICO", canDemux: true, canMux: true),
        .init(name: "ilbc", description: "iLBC storage", canDemux: true, canMux: true),
        .init(name: "ipod", description: "iPod H.264 MP4 (MPEG-4 Part 14)", canDemux: false, canMux: true),
        .init(name: "ircam", description: "Berkeley/IRCAM/CARL Sound Format", canDemux: true, canMux: true),
        .init(name: "ismv", description: "ISMV/ISMA (Smooth Streaming)", canDemux: false, canMux: true),
        .init(name: "j2k_pipe", description: "piped j2k sequence", canDemux: true, canMux: false),
        .init(name: "jacosub", description: "JACOsub subtitle format", canDemux: true, canMux: true),
        .init(name: "jpeg_pipe", description: "piped jpeg sequence", canDemux: true, canMux: false),
        .init(name: "jpegxl_pipe", description: "piped jpegxl sequence", canDemux: true, canMux: false),
        .init(name: "mcc", description: "MacCaption", canDemux: true, canMux: true),
        .init(name: "mjpeg", description: "raw MJPEG video", canDemux: true, canMux: true),
        .init(name: "mpjpeg", description: "MIME multipart JPEG", canDemux: true, canMux: true),
        .init(name: "mpsub", description: "MPlayer subtitles", canDemux: true, canMux: false),
        .init(name: "nist", description: "NIST SPHERE", canDemux: true, canMux: false),
        .init(name: "obu", description: "AV1 low overhead OBU", canDemux: true, canMux: true),
        .init(name: "oga", description: "Ogg Audio", canDemux: false, canMux: true),
        .init(name: "ogv", description: "Ogg Video", canDemux: false, canMux: true),
        .init(name: "pam_pipe", description: "piped pam sequence", canDemux: true, canMux: false),
        .init(name: "pgm_pipe", description: "piped pgm sequence", canDemux: true, canMux: false),
        .init(name: "pgmyuv_pipe", description: "piped pgmyuv sequence", canDemux: true, canMux: false),
        .init(name: "pjs", description: "PJS (Phoenix Japanimation Society) subtitles", canDemux: true, canMux: false),
        .init(name: "png_pipe", description: "piped png sequence", canDemux: true, canMux: false),
        .init(name: "ppm_pipe", description: "piped ppm sequence", canDemux: true, canMux: false),
        .init(name: "psd_pipe", description: "piped psd sequence", canDemux: true, canMux: false),
        .init(name: "psp", description: "PSP MP4 (MPEG-4 Part 14)", canDemux: false, canMux: true),
        .init(name: "pvf", description: "PVF (Portable Voice Format)", canDemux: true, canMux: false),
        .init(name: "qdraw_pipe", description: "piped qdraw sequence", canDemux: true, canMux: false),
        .init(name: "realtext", description: "RealText subtitle format", canDemux: true, canMux: false),
        .init(name: "rw2_pipe", description: "piped rw2 sequence", canDemux: true, canMux: false),
        .init(name: "sami", description: "SAMI subtitle format", canDemux: true, canMux: false),
        .init(name: "scc", description: "Scenarist Closed Captions", canDemux: true, canMux: true),
        .init(name: "sox", description: "SoX (Sound eXchange) native", canDemux: true, canMux: true),
        .init(name: "stl", description: "Spruce subtitle format", canDemux: true, canMux: false),
        .init(name: "subviewer", description: "SubViewer subtitle format", canDemux: true, canMux: false),
        .init(name: "subviewer1", description: "SubViewer v1 subtitle format", canDemux: true, canMux: false),
        .init(name: "sunrast_pipe", description: "piped sunrast sequence", canDemux: true, canMux: false),
        .init(name: "tedcaptions", description: "TED Talks captions", canDemux: true, canMux: false),
        .init(name: "tiff_pipe", description: "piped tiff sequence", canDemux: true, canMux: false),
        .init(name: "vidc", description: "PCM Archimedes VIDC", canDemux: true, canMux: true),
        .init(name: "voc", description: "Creative Voice", canDemux: true, canMux: true),
        .init(name: "vplayer", description: "VPlayer subtitles", canDemux: true, canMux: false),
        .init(name: "w64", description: "Sony Wave64", canDemux: true, canMux: true),
        .init(name: "webp_pipe", description: "piped webp sequence", canDemux: true, canMux: false),
        .init(name: "xpm_pipe", description: "piped xpm sequence", canDemux: true, canMux: false),
        .init(name: "xwd_pipe", description: "piped xwd sequence", canDemux: true, canMux: false),
        .init(name: "adx", description: "CRI ADX", canDemux: true, canMux: true),
        .init(name: "alp", description: "LEGO Racers ALP", canDemux: true, canMux: true),
        .init(name: "apm", description: "Ubisoft Rayman 2 APM", canDemux: true, canMux: true),
        .init(name: "argo_asf", description: "Argonaut Games ASF", canDemux: true, canMux: true),
        .init(name: "asf", description: "ASF (Advanced / Active Streaming Format)", canDemux: true, canMux: true),
        .init(name: "asf_stream", description: "ASF (Advanced / Active Streaming Format)", canDemux: false, canMux: true),
        .init(name: "ast", description: "AST (Audio Stream)", canDemux: true, canMux: true),
        .init(name: "avif", description: "AVIF (ImageIO)", canDemux: false, canMux: true),
        .init(name: "bfstm", description: "BFSTM (Binary Cafe Stream)", canDemux: true, canMux: false),
        .init(name: "bitpacked", description: "Bitpacked 10-bit 4:2:2", canDemux: true, canMux: false),
        .init(name: "brstm", description: "BRSTM (Binary Revolution Stream)", canDemux: true, canMux: false),
        .init(name: "daud", description: "D-Cinema audio", canDemux: true, canMux: true),
        .init(name: "dsf", description: "DSD Stream File (DSF)", canDemux: true, canMux: false),
        .init(name: "dvbsub", description: "raw dvbsub", canDemux: true, canMux: false),
        .init(name: "dvd", description: "MPEG-2 PS (DVD VOB)", canDemux: false, canMux: true),
        .init(name: "epaf", description: "Ensoniq Paris Audio File", canDemux: true, canMux: false),
        .init(name: "fifo", description: "FIFO queue pseudo-muxer", canDemux: false, canMux: true),
        .init(name: "filmstrip", description: "Adobe Filmstrip", canDemux: true, canMux: true),
        .init(name: "fits", description: "Flexible Image Transport System", canDemux: true, canMux: true),
        .init(name: "framehash", description: "Per-frame hash testing", canDemux: false, canMux: true),
        .init(name: "framemd5", description: "Per-frame MD5 testing", canDemux: false, canMux: true),
        .init(name: "g726le", description: "raw little-endian G.726 (\"right-justified\")", canDemux: true, canMux: true),
        .init(name: "hds", description: "HDS Muxer", canDemux: false, canMux: true),
        .init(name: "iff", description: "IFF (Interchange File Format)", canDemux: true, canMux: false),
        .init(name: "image2pipe", description: "piped image2 sequence", canDemux: true, canMux: true),
        .init(name: "iterm2", description: "iTerm2 inline image protocol", canDemux: false, canMux: true),
        .init(name: "ktx", description: "KTX 1.0 (Khronos Texture)", canDemux: true, canMux: true),
        .init(name: "kvag", description: "Simon & Schuster Interactive VAG", canDemux: true, canMux: true),
        .init(name: "mkvtimestamp_v2", description: "extract pts as timecode v2 format", canDemux: false, canMux: true),
        .init(name: "mpeg", description: "MPEG-1 Systems / MPEG program stream", canDemux: true, canMux: true),
        .init(name: "mxf", description: "MXF (Material eXchange Format)", canDemux: true, canMux: true),
        .init(name: "mxf_d10", description: "MXF (Material eXchange Format) D-10 Mapping", canDemux: false, canMux: true),
        .init(name: "mxf_opatom", description: "MXF (Material eXchange Format) Operational Pattern Atom", canDemux: false, canMux: true),
        .init(name: "nistsphere", description: "NIST SPeech HEader REsources", canDemux: true, canMux: false),
        .init(name: "qoa", description: "QOA (Quite OK Audio)", canDemux: true, canMux: false),
        .init(name: "rcwt", description: "RCWT (Raw Captions With Time)", canDemux: true, canMux: true),
        .init(name: "rso", description: "Lego Mindstorms RSO", canDemux: true, canMux: true),
        .init(name: "s337m", description: "SMPTE 337M", canDemux: true, canMux: false),
        .init(name: "segment", description: "segment", canDemux: false, canMux: true),
        .init(name: "ser", description: "SER (Simple uncompressed astronomical video)", canDemux: true, canMux: false),
        .init(name: "sln", description: "Asterisk raw pcm", canDemux: true, canMux: false),
        .init(name: "smjpeg", description: "Loki SDL MJPEG", canDemux: true, canMux: true),
        .init(name: "smoothstreaming", description: "Smooth Streaming Muxer", canDemux: false, canMux: true),
        .init(name: "spdif", description: "IEC 61937 (used on S/PDIF - IEC958)", canDemux: true, canMux: true),
        .init(name: "ssegment", description: "streaming segment muxer", canDemux: false, canMux: true),
        .init(name: "stream_segment", description: "streaming segment muxer", canDemux: false, canMux: true),
        .init(name: "streamhash", description: "Per-stream hash testing", canDemux: false, canMux: true),
        .init(name: "sup", description: "raw HDMV Presentation Graphic Stream subtitles", canDemux: true, canMux: true),
        .init(name: "svcd", description: "MPEG-2 PS (SVCD)", canDemux: false, canMux: true),
        .init(name: "tee", description: "Multiple muxer tee", canDemux: false, canMux: true),
        .init(name: "uncodedframecrc", description: "uncoded framecrc testing", canDemux: false, canMux: true),
        .init(name: "v210", description: "Uncompressed 4:2:2 10-bit", canDemux: true, canMux: false),
        .init(name: "v210x", description: "Uncompressed 4:2:2 10-bit", canDemux: true, canMux: false),
        .init(name: "vbn_pipe", description: "piped vbn sequence", canDemux: true, canMux: false),
        .init(name: "vcd", description: "MPEG-1 Systems / MPEG program stream (VCD)", canDemux: false, canMux: true),
        .init(name: "vob", description: "MPEG-2 PS (VOB)", canDemux: false, canMux: true),
        .init(name: "vobsub", description: "VobSub subtitle format", canDemux: true, canMux: false),
        .init(name: "webm_chunk", description: "WebM Chunk Muxer", canDemux: false, canMux: true),
        .init(name: "webm_dash_manifest", description: "WebM DASH Manifest", canDemux: true, canMux: true),
        .init(name: "wsaud", description: "Westwood Studios audio", canDemux: true, canMux: true),
        .init(name: "a64", description: "a64 - video for Commodore 64", canDemux: false, canMux: true),
        .init(name: "adf", description: "Artworx Data Format", canDemux: true, canMux: false),
        .init(name: "ads", description: "Sony PS2 ADS", canDemux: true, canMux: false),
        .init(name: "afc", description: "AFC (GameCube Audio)", canDemux: true, canMux: false),
        .init(name: "aix", description: "CRI AIX", canDemux: true, canMux: false),
        .init(name: "amv", description: "AMV", canDemux: false, canMux: true),
        .init(name: "apc", description: "CRYO APC", canDemux: true, canMux: false),
        .init(name: "aptx", description: "raw aptX (Audio Processing Technology for Bluetooth)", canDemux: true, canMux: true),
        .init(name: "aptx_hd", description: "raw aptX HD (Audio Processing Technology for Bluetooth)", canDemux: true, canMux: true),
        .init(name: "argo_cvg", description: "Argonaut Games CVG", canDemux: true, canMux: true),
        .init(name: "avm2", description: "SWF (ShockWave Flash) (AVM2)", canDemux: false, canMux: true),
        .init(name: "bin", description: "Binary text", canDemux: true, canMux: false),
        .init(name: "cdg", description: "CD Graphics", canDemux: true, canMux: false),
        .init(name: "dcstr", description: "Sega DC STR", canDemux: true, canMux: false),
        .init(name: "derf", description: "Xilam DERF", canDemux: true, canMux: false),
        .init(name: "ea_cdata", description: "Electronic Arts cdata", canDemux: true, canMux: false),
        .init(name: "fwse", description: "Capcom's MT Framework sound", canDemux: true, canMux: false),
        .init(name: "genh", description: "GENeric Header", canDemux: true, canMux: false),
        .init(name: "gxf", description: "GXF (General eXchange Format)", canDemux: true, canMux: true),
        .init(name: "idf", description: "iCE Draw File", canDemux: true, canMux: false),
        .init(name: "iss", description: "Funcom ISS", canDemux: true, canMux: false),
        .init(name: "jpegls_pipe", description: "piped jpegls sequence", canDemux: true, canMux: false),
        .init(name: "latm", description: "LOAS/LATM", canDemux: false, canMux: true),
        .init(name: "loas", description: "LOAS AudioSyncStream", canDemux: true, canMux: false),
        .init(name: "mca", description: "MCA Audio Format", canDemux: true, canMux: false),
        .init(name: "mp2", description: "MP2 (MPEG audio layer 2)", canDemux: false, canMux: true),
        .init(name: "msf", description: "Sony PS3 MSF", canDemux: true, canMux: false),
        .init(name: "mtaf", description: "Konami PS2 MTAF", canDemux: true, canMux: false),
        .init(name: "musx", description: "Eurocom MUSX", canDemux: true, canMux: false),
        .init(name: "nut", description: "NUT", canDemux: true, canMux: true),
        .init(name: "pdv", description: "PlayDate Video", canDemux: true, canMux: true),
        .init(name: "pp_bnk", description: "Pro Pinball Series Soundbank", canDemux: true, canMux: false),
        .init(name: "redspark", description: "RedSpark", canDemux: true, canMux: false),
        .init(name: "rm", description: "RealMedia", canDemux: true, canMux: true),
        .init(name: "roq", description: "raw id RoQ", canDemux: true, canMux: true),
        .init(name: "rsd", description: "GameCube RSD", canDemux: true, canMux: false),
        .init(name: "rtp", description: "RTP output", canDemux: true, canMux: true),
        .init(name: "rtp_mpegts", description: "RTP/mpegts output format", canDemux: false, canMux: true),
        .init(name: "rtsp", description: "RTSP output", canDemux: true, canMux: true),
        .init(name: "sap", description: "SAP output", canDemux: true, canMux: true),
        .init(name: "sbc", description: "raw SBC", canDemux: true, canMux: true),
        .init(name: "sbg", description: "SBaGen binaural beats script", canDemux: true, canMux: false),
        .init(name: "scd", description: "Square Enix SCD", canDemux: true, canMux: false),
        .init(name: "sdns", description: "Xbox SDNS", canDemux: true, canMux: false),
        .init(name: "sdp", description: "SDP", canDemux: true, canMux: false),
        .init(name: "sds", description: "MIDI Sample Dump Standard", canDemux: true, canMux: false),
        .init(name: "sdx", description: "Sample Dump eXchange", canDemux: true, canMux: false),
        .init(name: "sol", description: "Sierra SOL", canDemux: true, canMux: false),
        .init(name: "spx", description: "Ogg Speex", canDemux: false, canMux: true),
        .init(name: "svag", description: "Konami PS2 SVAG", canDemux: true, canMux: false),
        .init(name: "svs", description: "Square SVS", canDemux: true, canMux: false),
        .init(name: "swf", description: "SWF (ShockWave Flash)", canDemux: true, canMux: true),
        .init(name: "tmv", description: "8088flex TMV", canDemux: true, canMux: false),
        .init(name: "tty", description: "Tele-typewriter", canDemux: true, canMux: false),
        .init(name: "vag", description: "Sony PS2 VAG", canDemux: true, canMux: false),
        .init(name: "vpk", description: "Sony PS2 VPK", canDemux: true, canMux: false),
        .init(name: "wady", description: "Marble WADY", canDemux: true, canMux: false),
        .init(name: "wtv", description: "Windows Television (WTV)", canDemux: true, canMux: true),
        .init(name: "wve", description: "Psion 3 audio", canDemux: true, canMux: false),
        .init(name: "xa", description: "Maxis XA", canDemux: true, canMux: false),
        .init(name: "xbin", description: "eXtended BINary text (XBIN)", canDemux: true, canMux: false),
        .init(name: "xmd", description: "Konami XMD", canDemux: true, canMux: false),
        .init(name: "xvag", description: "Sony PS3 XVAG", canDemux: true, canMux: false),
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
            name: "flac", description: "FLAC (AudioToolbox + pure-Swift RFC 9639)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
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
            name: "webp", description: "WebP image (ImageIO decode + pure-Swift VP8L lossless encode)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: true),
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
            name: "dfpwm", description: "DFPWM1a audio (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "pcm_f16le", description: "PCM 16.8/Float16 little-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_zork", description: "PCM Zork (pure Swift)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "sdx2_dpcm", description: "DPCM Squareroot-Delta-Exact (pure Swift)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "xan_dpcm", description: "DPCM Xan (pure Swift)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "s302m", description: "SMPTE 302M (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "v308", description: "Uncompressed packed 4:4:4 (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "v410", description: "Uncompressed 4:4:4 10-bit (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "r210", description: "Uncompressed RGB 10-bit (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "zlib", description: "LCL ZLIB lossless (Apple Compression)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "hdr", description: "HDR (Radiance RGBE) image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "phm", description: "PHM (Portable HalfMap) image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "v210", description: "Uncompressed 4:2:2 10-bit (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "qtrle", description: "QuickTime Animation (RLE) video (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(
            name: "alias_pix", description: "Alias/Wavefront PIX image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "wbmp", description: "WBMP (Wireless Application Protocol Bitmap, pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "xbm", description: "XBM (X BitMap) image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "adpcm_ima_qt", description: "ADPCM IMA QuickTime (AudioToolbox + pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "derf_dpcm", description: "DPCM Xilam DERF (pure Swift)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "gremlin_dpcm", description: "DPCM Gremlin (pure Swift)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "pcm_s24daud", description: "PCM D-Cinema audio signed 24-bit (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_f24le", description: "PCM 24.0 floating point little-endian (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "v408", description: "Uncompressed packed QT 4:4:4:4 (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "ayuv", description: "Uncompressed packed MS 4:4:4:4 (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "r10k", description: "AJA Kona 10-bit RGB Codec (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "cbd2_dpcm", description: "DPCM Cuberoot-Delta-Exact (pure Swift)", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "adpcm_g726", description: "ITU-T G.726 32kbps ADPCM (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "tta", description: "TTA (True Audio, pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "wavpack", description: "WavPack lossless audio (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "adpcm_g722", description: "ITU-T G.722 wideband ADPCM (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "huffyuv", description: "HuffYUV lossless RGB/RGBA video (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "sgi", description: "SGI image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcx", description: "PC Paintbrush PCX image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        // v1.7 Apple ImageIO, AudioToolbox, pure-Swift image, planar/broadcast PCM & text subtitle codecs
        .init(
            name: "amr_nb", description: "AMR-NB (Adaptive Multi-Rate NarrowBand) via AudioToolbox", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "amr_wb", description: "AMR-WB (Adaptive Multi-Rate WideBand) via AudioToolbox", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "apng", description: "APNG (Animated Portable Network Graphics) via ImageIO", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(
            name: "astc", description: "ASTC (Adaptive Scalable Texture Compression) via ImageIO", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "dds", description: "DirectDraw Surface image via ImageIO", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: true),
        .init(
            name: "dpx", description: "DPX (SMPTE 268M Digital Picture Exchange, pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "eia_608", description: "EIA-608 closed captions (pure Swift)", kind: "S",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "exr", description: "OpenEXR image via ImageIO", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: true),
        .init(
            name: "gsm_ms", description: "GSM Microsoft variant via AudioToolbox", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "ilbc", description: "iLBC (Internet Low Bitrate Codec) via AudioToolbox", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "jacosub", description: "JACOsub subtitle (pure Swift)", kind: "S",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "jpeg2000", description: "JPEG 2000 image via ImageIO", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: true),
        .init(
            name: "jpegxl", description: "JPEG XL image via ImageIO", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: true, isLossless: true),
        .init(
            name: "microdvd", description: "MicroDVD subtitle (pure Swift)", kind: "S",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "mp1", description: "MP1 (MPEG audio layer 1) via AudioToolbox", kind: "A",
            canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "mp2", description: "MP2 (MPEG audio layer 2: AudioToolbox decode + pure-Swift ISO 11172-3 encode)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(
            name: "mpl2", description: "MPL2 subtitle (pure Swift)", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_bluray", description: "PCM signed 16|24-bit big-endian for Blu-ray media", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_dvd", description: "PCM signed 16-bit big-endian for DVD-Video media", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s8_planar", description: "PCM signed 8-bit planar (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s16le_planar", description: "PCM signed 16-bit little-endian planar (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s24le_planar", description: "PCM signed 24-bit little-endian planar (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_s32le_planar", description: "PCM signed 32-bit little-endian planar (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pcm_vidc", description: "PCM Archimedes VIDC (pure Swift)", kind: "A",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(
            name: "pgmyuv", description: "PGMYUV (Portable GrayMap YUV) image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "pjs", description: "PJS (Phoenix Japanimation Society) subtitle", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "psd", description: "Photoshop PSD file via ImageIO", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "qdraw", description: "Apple QuickDraw image via ImageIO", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "realtext", description: "RealText subtitle", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "sami", description: "SAMI subtitle", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "ssa", description: "SSA (SubStation Alpha) subtitle", kind: "S",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "stl", description: "Spruce subtitle format", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "subrip", description: "SubRip subtitle", kind: "S",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "subviewer", description: "SubViewer subtitle", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "subviewer1", description: "SubViewer v1 subtitle", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "sunrast", description: "Sun Rasterfile image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "text", description: "raw UTF-8 text subtitle", kind: "S",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "ttml", description: "Timed Text Markup Language subtitle", kind: "S",
            canDecode: false, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "vplayer", description: "VPlayer subtitle", kind: "S",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "xpm", description: "XPM (X PixMap) image (pure Swift)", kind: "V",
            canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(
            name: "xwd", description: "XWD (X Window Dump) image (pure Swift)", kind: "V",
            canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "012v", description: "Uncompressed 4:2:2 10-bit (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "8bps", description: "QuickTime 8BPS video (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "8svx_exp", description: "8SVX exponential (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "8svx_fib", description: "8SVX fibonacci (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "aasc", description: "Autodesk RLE (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "adpcm_adx", description: "SEGA CRI ADX ADPCM (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_argo", description: "ADPCM Argonaut Games (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ct", description: "ADPCM Creative Technology (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_g726le", description: "G.726 ADPCM little-endian (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_alp", description: "ADPCM IMA High Voltage Software ALP (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_amv", description: "ADPCM IMA AMV (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_apm", description: "ADPCM IMA Ubisoft APM (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_oki", description: "ADPCM IMA Dialogic OKI (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_ssi", description: "ADPCM IMA Simon & Schuster Interactive (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_ws", description: "ADPCM IMA Westwood (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_psx", description: "ADPCM Playstation (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_sbpro_2", description: "ADPCM Sound Blaster Pro 2-bit (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_sbpro_3", description: "ADPCM Sound Blaster Pro 2.6-bit (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_sbpro_4", description: "ADPCM Sound Blaster Pro 4-bit (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_swf", description: "ADPCM Shockwave Flash (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_xa", description: "ADPCM CDROM XA (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_zork", description: "ADPCM Zork (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "anull", description: "Null audio codec", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "aura", description: "Auravision AURA (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "aura2", description: "Auravision Aura 2 (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "avrp", description: "Avid 1:1 10-bit RGB Packer (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "avui", description: "Avid Meridien Uncompressed (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "bitpacked", description: "Bitpacked 10-bit 4:2:2 (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "comfortnoise", description: "RFC 3389 Comfort Noise (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "cscd", description: "CamStudio lossless (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "cyuv", description: "Creative YUV (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "dsd_lsbf", description: "DSD (Direct Stream Digital), LSB first (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "dsd_lsbf_planar", description: "DSD, LSB first, planar (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "dsd_msbf", description: "DSD (Direct Stream Digital), MSB first (pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "dsd_msbf_planar", description: "DSD, MSB first, planar (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "dvb_subtitle", description: "DVB subtitles (ETSI EN 300 743, pure Swift)", kind: "S", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "dvd_subtitle", description: "DVD subtitles (SPU, pure Swift)", kind: "S", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "ffvhuff", description: "Huffyuv FFmpeg variant (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "fits", description: "FITS (Flexible Image Transport System, pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "flashsv", description: "Flash Screen Video v1 (Apple Compression)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "frwu", description: "Forward Uncompressed (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "hdmv_pgs_subtitle", description: "HDMV Presentation Graphic Stream subtitles (pure Swift)", kind: "S", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "interplay_dpcm", description: "DPCM Interplay (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "m101", description: "Matrox Uncompressed SD (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "msrle", description: "Microsoft RLE (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "pcm_dvda", description: "PCM signed 16|20|24-bit big-endian for DVD-Audio", kind: "A", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_lxf", description: "PCM signed 20-bit little-endian planar", kind: "A", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_s16be_planar", description: "PCM signed 16-bit big-endian planar", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_s64be", description: "PCM signed 64-bit big-endian", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_s64le", description: "PCM signed 64-bit little-endian", kind: "A", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "pcm_sga", description: "PCM SGA (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "qdm2", description: "QDesign Music Codec 2 via AudioToolbox", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "qdmc", description: "QDesign Music via AudioToolbox", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "qoa", description: "QOA (Quite OK Audio, pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "rpza", description: "QuickTime video (RPZA, pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "sgirle", description: "SGI RLE 8-bit (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "smc", description: "QuickTime Graphics (SMC, pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "targa_y216", description: "Pinnacle TARGA CineWave YUV16 (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "tscc", description: "TechSmith Screen Capture Codec (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "v210x", description: "Uncompressed 4:2:2 10-bit (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "vbn", description: "Vizrt Binary Image (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "vnull", description: "Null video codec", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "westwood_snd1", description: "Westwood Audio (SND1, pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "wrapped_avframe", description: "AVFrame to AVPacket passthrough", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "xface", description: "X-face image (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "xsub", description: "XSUB bitmap subtitle (pure Swift)", kind: "S", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "y41p", description: "Uncompressed YUV 4:1:1 12-bit (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "yuv4", description: "Uncompressed packed 4:2:0 (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "zerocodec", description: "ZeroCodec Lossless Video (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "zmbv", description: "Zip Motion Blocks Video (Apple Compression)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "a64_multi", description: "Multicolor charset for Commodore 64 (pure Swift)", kind: "V", canDecode: false, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "a64_multi5", description: "Multicolor charset for Commodore 64, 5th color (pure Swift)", kind: "V", canDecode: false, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "adpcm_4xm", description: "ADPCM 4X Movie (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_afc", description: "ADPCM Nintendo Gamecube AFC (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_aica", description: "ADPCM Yamaha AICA (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_dtk", description: "ADPCM Nintendo Gamecube DTK (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ea", description: "ADPCM Electronic Arts (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ea_maxis_xa", description: "ADPCM Electronic Arts Maxis CDROM XA (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ea_r1", description: "ADPCM Electronic Arts R1 (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ea_r2", description: "ADPCM Electronic Arts R2 (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ea_r3", description: "ADPCM Electronic Arts R3 (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ea_xas", description: "ADPCM Electronic Arts XAS (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_acorn", description: "ADPCM IMA Acorn Replay (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_apc", description: "ADPCM IMA CRYO APC (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_citrix", description: "ADPCM IMA Citrix (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_cunning", description: "ADPCM IMA Cunning Developments (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_dat4", description: "ADPCM IMA Eurocom DAT4 (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_dk3", description: "ADPCM IMA Duck DK3 (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_dk4", description: "ADPCM IMA Duck DK4 (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_ea_eacs", description: "ADPCM IMA Electronic Arts EACS (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_ea_sead", description: "ADPCM IMA Electronic Arts SEAD (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_escape", description: "ADPCM IMA Acorn Escape (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_iss", description: "ADPCM IMA Funcom ISS (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_mtf", description: "ADPCM IMA Capcom MT Framework (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_pda", description: "ADPCM IMA PlayDate (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_rad", description: "ADPCM IMA Radical (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_smjpeg", description: "ADPCM IMA Loki SDL MJPEG (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_ima_xbox", description: "ADPCM IMA Xbox (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_mtaf", description: "ADPCM MTAF (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_n64", description: "ADPCM Silicon Graphics N64 (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_psxc", description: "ADPCM Playstation C (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_rhetorex", description: "ADPCM Rhetorex (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_sanyo", description: "ADPCM Sanyo (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_thp", description: "ADPCM Nintendo THP (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_thp_le", description: "ADPCM Nintendo THP Little-Endian (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_vima", description: "LucasArts VIMA audio (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "adpcm_xmd", description: "ADPCM Konami XMD (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "ansi", description: "ASCII/ANSI art (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "aptx", description: "aptX (Audio Processing Technology for Bluetooth, pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "aptx_hd", description: "aptX HD (Audio Processing Technology for Bluetooth, pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "bintext", description: "Binary text (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "cdgraphics", description: "CD Graphics video (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "cljr", description: "Cirrus Logic AccuPak (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: true, isLossless: false),
        .init(name: "dxtory", description: "Dxtory lossless video (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "fmvc", description: "FM Screen Capture Codec (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "idf", description: "iCEDraw text (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "jpegls", description: "JPEG-LS LOCO-I lossless image (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "lscr", description: "LEAD Screen Capture (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "mszh", description: "LCL MSZH lossless (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "mwsc", description: "MatchWare Screen Capture Codec (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "pdv", description: "PDV (PlayDate Video, pure Swift + Apple Compression)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "roq", description: "id RoQ video (pure Swift)", kind: "V", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "rscc", description: "innoHeim/Rsupport Screen Capture Codec (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "sbc", description: "SBC (Bluetooth A2DP subband codec, pure Swift)", kind: "A", canDecode: true, canEncode: true, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "srgc", description: "Screen Recorder Gold Codec (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "tmv", description: "8088flex TMV (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "vmnc", description: "VMware Screen Codec (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "wady_dpcm", description: "DPCM Marble WADY (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: true, isLossless: false),
        .init(name: "wavesynth", description: "Wave synthesis pseudo-codec (pure Swift)", kind: "A", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
        .init(name: "wcmv", description: "WinCAM Motion Video (Apple Compression)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: false, isLossy: false, isLossless: true),
        .init(name: "xbin", description: "eXtended BINary text (pure Swift)", kind: "V", canDecode: true, canEncode: false, isIntraOnly: true, isLossy: false, isLossless: true),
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
        .init(name: "acopy", signature: "A->A", description: "Copy the input audio unchanged to the output."),
        .init(name: "adeclip", signature: "A->A", description: "Remove clipping from input audio."),
        .init(name: "adecorrelate", signature: "A->A", description: "Apply decorrelation to input audio."),
        .init(name: "adelay", signature: "A->A", description: "Delay one or more audio channels."),
        .init(name: "adenorm", signature: "A->A", description: "Remedy denormals by adding extremely low-level noise."),
        .init(name: "aderivative", signature: "A->A", description: "Compute derivative of input audio."),
        .init(name: "adrc", signature: "A->A", description: "Audio Spectral Dynamic Range Controller."),
        .init(name: "aemphasis", signature: "A->A", description: "Audio emphasis."),
        .init(
            name: "aeval", signature: "A->A", description: "Filter audio signal according to a specified expression."),
        .init(name: "aevalsrc", signature: "|->A", description: "Generate an audio signal generated by an expression."),
        .init(name: "afreqshift", signature: "A->A", description: "Apply frequency shifting to input audio."),
        .init(name: "aintegral", signature: "A->A", description: "Compute integral of input audio."),
        .init(name: "allrgb", signature: "|->V", description: "Generate all RGB colors."),
        .init(name: "allyuv", signature: "|->V", description: "Generate all YUV colors."),
        .init(name: "aloop", signature: "A->A", description: "Loop audio samples."),
        .init(name: "apad", signature: "A->A", description: "Pad audio with silence."),
        .init(name: "aphaseshift", signature: "A->A", description: "Apply phase shifting to input audio."),
        .init(name: "apsyclip", signature: "A->A", description: "Audio Psychoacoustic Clipper."),
        .init(
            name: "asetnsamples", signature: "A->A",
            description: "Set the number of samples for each output audio frames."),
        .init(name: "asetpts", signature: "A->A", description: "Set PTS for the output audio frame."),
        .init(name: "asetrate", signature: "A->A", description: "Change the sample rate without altering the data."),
        .init(name: "asettb", signature: "A->A", description: "Set timebase for the audio output link."),
        .init(name: "ashowinfo", signature: "A->A", description: "Show textual information for each audio frame."),
        .init(name: "astats", signature: "A->A", description: "Show time domain statistics about audio frames."),
        .init(name: "asubcut", signature: "A->A", description: "Cut subwoofer frequencies."),
        .init(name: "asupercut", signature: "A->A", description: "Cut super frequencies."),
        .init(name: "asuperpass", signature: "A->A", description: "Apply high order Butterworth band-pass filter."),
        .init(name: "asuperstop", signature: "A->A", description: "Apply high order Butterworth band-stop filter."),
        .init(name: "atilt", signature: "A->A", description: "Apply spectral tilt to audio."),
        .init(name: "atrim", signature: "A->A", description: "Pick one continuous section from the input audio."),
        .init(name: "bilateral", signature: "V->V", description: "Apply Bilateral filter."),
        .init(name: "blackdetect", signature: "V->V", description: "Detect video intervals that are (almost) black."),
        .init(name: "blurdetect", signature: "V->V", description: "Determine blurriness of frames."),
        .init(name: "bwdif", signature: "V->V", description: "Deinterlace the input image."),
        .init(name: "cas", signature: "V->V", description: "Contrast Adaptive Sharpen."),
        .init(
            name: "cellauto", signature: "|->V",
            description: "Create pattern generated by an elementary cellular automaton."),
        .init(name: "colorchart", signature: "|->V", description: "Generate color checker chart."),
        .init(name: "colorcontrast", signature: "V->V", description: "Adjust color contrast between RGB components."),
        .init(name: "colorize", signature: "V->V", description: "Overlay a solid color on the video stream."),
        .init(name: "colortemperature", signature: "V->V", description: "Adjust color temperature of video."),
        .init(name: "convolution", signature: "V->V", description: "Apply convolution filter."),
        .init(name: "copy", signature: "V->V", description: "Copy the input video unchanged to the output."),
        .init(name: "cropdetect", signature: "V->V", description: "Auto-detect crop size."),
        .init(name: "deflate", signature: "V->V", description: "Apply deflate effect."),
        .init(name: "drawgrid", signature: "V->V", description: "Draw a colored grid on the input video."),
        .init(name: "gradients", signature: "|->V", description: "Draw a gradients."),
        .init(name: "haldclutsrc", signature: "|->V", description: "Provide an identity Hald CLUT."),
        .init(name: "hilbert", signature: "|->A", description: "Generate a Hilbert transform FIR coefficients."),
        .init(name: "hqdn3d", signature: "V->V", description: "Apply a High Quality 3D Denoiser."),
        .init(name: "inflate", signature: "V->V", description: "Apply inflate effect."),
        .init(name: "life", signature: "|->V", description: "Create life."),
        .init(name: "limiter", signature: "V->V", description: "Limit pixels components to the specified range."),
        .init(name: "mandelbrot", signature: "|->V", description: "Render a Mandelbrot fractal."),
        .init(name: "median", signature: "V->V", description: "Apply Median filter."),
        .init(name: "nullsrc", signature: "|->V", description: "Null video source, return unprocessed video frames."),
        .init(name: "pal75bars", signature: "|->V", description: "Generate PAL 75% color bars."),
        .init(name: "pal100bars", signature: "|->V", description: "Generate PAL 100% color bars."),
        .init(name: "scharr", signature: "V->V", description: "Apply scharr operator."),
        .init(name: "scroll", signature: "V->V", description: "Scroll input video."),
        .init(name: "separatefields", signature: "V->V", description: "Split input video frames into fields."),
        .init(name: "setdar", signature: "V->V", description: "Set the frame display aspect ratio."),
        .init(name: "setsar", signature: "V->V", description: "Set the pixel sample aspect ratio."),
        .init(name: "showinfo", signature: "V->V", description: "Show textual information for each video frame."),
        .init(name: "sierpinski", signature: "|->V", description: "Render a Sierpinski fractal."),
        .init(name: "signalstats", signature: "V->V", description: "Generate statistics from video analysis."),
        .init(
            name: "sinc", signature: "|->A",
            description:
                "Generate a sinc kaiser-windowed low-pass, high-pass, band-pass, or band-reject FIR coefficients."),
        .init(name: "smptehdbars", signature: "|->V", description: "Generate SMPTE HD color bars."),
        .init(name: "swapuv", signature: "V->V", description: "Swap U and V components."),
        .init(name: "vibrance", signature: "V->V", description: "Boost or alter saturation."),
        .init(name: "weave", signature: "V->V", description: "Weave input video fields into frames."),
        .init(name: "yuvtestsrc", signature: "|->V", description: "Generate YUV test pattern."),
        .init(name: "zoneplate", signature: "|->V", description: "Generate zone-plate."),
        .init(
            name: "alphaextract", signature: "V->V",
            description: "Extract an alpha channel as a grayscale image component."),
        .init(name: "aphasemeter", signature: "A->A", description: "Convert input audio to phase meter."),
        .init(name: "chorus", signature: "A->A", description: "Add a chorus effect to the audio."),
        .init(name: "chromahold", signature: "V->V", description: "Turns a certain color range into gray."),
        .init(
            name: "colorcorrect", signature: "V->V",
            description: "Adjust color white balance selectively for blacks and whites."),
        .init(name: "compand", signature: "A->A", description: "Compress or expand audio dynamic range."),
        .init(name: "dblur", signature: "V->V", description: "Apply Directional Blur filter."),
        .init(name: "dialoguenhance", signature: "A->A", description: "Audio Dialogue Enhancement."),
        .init(name: "ebur128", signature: "A->A", description: "EBU R128 loudness scanner."),
        .init(name: "geq", signature: "V->V", description: "Apply generic equation to each pixel."),
        .init(
            name: "lut", signature: "V->V", description: "Compute and apply a lookup table to the RGB/YUV input video."),
        .init(name: "lut3d", signature: "V->V", description: "Adjust colors using a 3D LUT."),
        .init(
            name: "lutyuv", signature: "V->V", description: "Compute and apply a lookup table to the YUV input video."),
        .init(name: "premultiply", signature: "V->V", description: "PreMultiply first stream with alpha."),
        .init(name: "pseudocolor", signature: "V->V", description: "Make pseudocolored video frames."),
        .init(name: "psnr", signature: "VV->V", description: "Calculate the PSNR between two video streams."),
        .init(name: "silenceremove", signature: "A->A", description: "Remove silence."),
        .init(name: "ssim", signature: "VV->V", description: "Calculate the SSIM between two video streams."),
        .init(name: "unpremultiply", signature: "V->V", description: "UnPreMultiply first stream with alpha."),
        .init(name: "virtualbass", signature: "A->A", description: "Audio Virtual Bass."),
        .init(name: "acrossfade", signature: "AA->A", description: "Cross fade two input audio streams."),
        .init(
            name: "afir", signature: "N->N",
            description: "Apply Finite Impulse Response filter with supplied coefficients."),
        .init(
            name: "alphamerge", signature: "VV->V",
            description: "Copy the luma value of the second input into the alpha channel of the first input."),
        .init(name: "amultiply", signature: "AA->A", description: "Multiply two audio streams."),
        .init(name: "apsnr", signature: "AA->A", description: "Measure Audio Peak Signal-to-Noise Ratio."),
        .init(name: "asdr", signature: "AA->A", description: "Measure Audio Signal-to-Distortion Ratio."),
        .init(
            name: "asisdr", signature: "AA->A", description: "Measure Audio Scale-Invariant Signal-to-Distortion Ratio."
        ),
        .init(name: "axcorrelate", signature: "AA->A", description: "Cross-correlate two audio streams."),
        .init(name: "bbox", signature: "V->V", description: "Compute bounding box for each frame."),
        .init(name: "biquad", signature: "A->A", description: "Apply a biquad IIR filter with the given coefficients."),
        .init(name: "blend", signature: "VV->V", description: "Blend two video frames into each other."),
        .init(name: "colorspectrum", signature: "|->V", description: "Generate colors spectrum."),
        .init(name: "compensationdelay", signature: "A->A", description: "Audio Compensation Delay Line."),
        .init(name: "coreimage", signature: "V->V", description: "Video filtering using CoreImage API."),
        .init(name: "coreimagesrc", signature: "|->V", description: "Video source using CoreImage API."),
        .init(name: "corr", signature: "VV->V", description: "Calculate the correlation between two video streams."),
        .init(name: "deesser", signature: "A->A", description: "Apply de-essing to the audio."),
        .init(name: "delogo", signature: "V->V", description: "Remove logo from input video."),
        .init(name: "drmeter", signature: "A->A", description: "Measure audio dynamic range."),
        .init(name: "entropy", signature: "V->V", description: "Measure video frames entropy."),
        .init(name: "epx", signature: "V->V", description: "Scale the input using EPX algorithm."),
        .init(
            name: "grayworld", signature: "V->V", description: "Adjust white balance using LAB gray world algorithm."),
        .init(
            name: "hdcd", signature: "A->A", description: "Apply High Definition Compatible Digital (HDCD) decoding."),
        .init(name: "histogram", signature: "V->V", description: "Compute and draw a histogram."),
        .init(name: "lumakey", signature: "V->V", description: "Turns a certain luma into transparency."),
        .init(name: "mptestsrc", signature: "|->V", description: "Generate various test pattern."),
        .init(name: "msad", signature: "VV->V", description: "Calculate the MSAD between two video streams."),
        .init(name: "normalize", signature: "V->V", description: "Normalize RGB video."),
        .init(name: "palettegen", signature: "V->V", description: "Find the optimal palette for a given stream."),
        .init(
            name: "paletteuse", signature: "VV->V", description: "Use a palette to downsample an input video stream."),
        .init(name: "perlin", signature: "|->V", description: "Generate Perlin noise."),
        .init(name: "pixelize", signature: "V->V", description: "Pixelize video."),
        .init(name: "replaygain", signature: "A->A", description: "ReplayGain scanner."),
        .init(name: "rgbashift", signature: "V->V", description: "Shift RGBA."),
        .init(name: "showwaves", signature: "A->V", description: "Convert input audio to a video output."),
        .init(name: "stereo3d", signature: "V->V", description: "Convert video stereoscopic 3D view."),
        .init(name: "surround", signature: "A->A", description: "Apply audio surround upmix filter."),
        .init(name: "tiltshelf", signature: "A->A", description: "Apply a tilt shelf filter."),
        .init(name: "tonemap", signature: "V->V", description: "Conversion to/from different dynamic ranges."),
        .init(name: "xfade", signature: "VV->V", description: "Cross fade one video with another video."),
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
        // v1.4 Apple Silicon Creator Video, Audio, Complex & FIR Source Filters
        .init(name: "afdelaysrc", signature: "|->A", description: "Generate a fractional delay FIR filter."),
        .init(name: "afirsrc", signature: "|->A", description: "Generate a FIR coefficients audio stream."),
        .init(name: "amplify", signature: "V->V", description: "Amplify changes between successive video frames."),
        .init(
            name: "anlmdn", signature: "A->A", description: "Reduce broadband noise from stream using Non-Local Means."),
        .init(name: "anlms", signature: "AA->A", description: "Apply Normalized Least-Mean-Squares adaptive filter."),
        .init(name: "anullsink", signature: "A->|", description: "Do absolutely nothing with the input audio."),
        .init(
            name: "aspectralstats", signature: "A->A",
            description: "Show frequency domain statistics about audio frames."),
        .init(name: "atadenoise", signature: "V->V", description: "Apply an Adaptive Temporal Averaging Denoiser."),
        .init(name: "channelmap", signature: "A->A", description: "Remap audio channels."),
        .init(name: "chromanr", signature: "V->V", description: "Reduce chrominance noise."),
        .init(
            name: "colorhold", signature: "V->V",
            description: "Turns a certain color range into gray while keeping target color."),
        .init(name: "deblock", signature: "V->V", description: "Deblock video."),
        .init(name: "deflicker", signature: "V->V", description: "Remove temporal frame luminance variations."),
        .init(name: "firequalizer", signature: "A->A", description: "Finite Impulse Response Equalizer via vDSP_conv."),
        .init(name: "mcompand", signature: "A->A", description: "Multiband Compress or expand audio dynamic range."),
        .init(name: "nullsink", signature: "V->|", description: "Do absolutely nothing with the input video."),
        .init(name: "perspective", signature: "V->V", description: "Correct the perspective of video."),
        .init(name: "reverse", signature: "V->V", description: "Reverse a clip."),
        .init(name: "showspectrum", signature: "A->V", description: "Convert input audio to a spectrum video output."),
        .init(
            name: "showspectrumpic", signature: "A->V",
            description: "Convert input audio to a spectrum video output single picture."),
        .init(name: "showvolume", signature: "A->V", description: "Convert input audio volume to video output."),
        .init(
            name: "showwavespic", signature: "A->V",
            description: "Convert input audio to a video output single picture."),
        .init(name: "sidechaincompress", signature: "AA->A", description: "Sidechain compressor."),
        .init(name: "sidechaingate", signature: "AA->A", description: "Audio sidechain gate."),
        .init(
            name: "super2xsai", signature: "V->V",
            description: "Scale the input by 2x using the Super2xSaI pixel art algorithm."),
        .init(
            name: "superequalizer", signature: "A->A", description: "Apply 18 band equalization filter via vDSP.Biquad."
        ),
        .init(name: "swaprect", signature: "V->V", description: "Swap 2 rectangular objects in video."),
        .init(name: "tblend", signature: "V->V", description: "Blend successive frames."),
        .init(name: "tile", signature: "V->V", description: "Tile several successive frames together."),
        .init(name: "tmedian", signature: "V->V", description: "Pick median pixels from successive frames."),
        .init(name: "tmix", signature: "V->V", description: "Mix successive video frames."),
        .init(name: "tpad", signature: "V->V", description: "Temporally pad video frames."),
        .init(name: "trim", signature: "V->V", description: "Pick one continuous section from the input."),
        .init(name: "v360", signature: "V->V", description: "Convert 360 projections of video."),
        .init(name: "vectorscope", signature: "V->V", description: "Video vectorscope."),
        .init(name: "waveform", signature: "V->V", description: "Video waveform monitor."),
        .init(name: "xbr", signature: "V->V", description: "Scale the input using xBR algorithm."),
        .init(
            name: "xpsnr", signature: "VV->V",
            description: "Calculate the extended perceptually weighted PSNR between two video streams."),
        .init(name: "xstack", signature: "N->V", description: "Stack video inputs into custom layout."),
        .init(name: "yaepblur", signature: "V->V", description: "Yet another edge preserving blur filter."),
        .init(name: "zoompan", signature: "V->V", description: "Apply Zoom & Pan effect via Accelerate vImage."),
        // v1.6 Apple Silicon Creator, Broadcast, Scope, Visualizer & Multi-Stream Filters
        .init(name: "a3dscope", signature: "A->V", description: "Convert input audio to 3d scope video output."),
        .init(name: "aap", signature: "AA->A", description: "Apply Affine Projection algorithm to first audio stream."),
        .init(name: "abench", signature: "A->A", description: "Benchmark part of a filtergraph."),
        .init(
            name: "abitscope", signature: "A->V", description: "Convert input audio to audio bit scope video output."),
        .init(
            name: "abuffer", signature: "|->A",
            description: "Buffer audio frames, and make them accessible to the filterchain."),
        .init(
            name: "abuffersink", signature: "A->|",
            description: "Buffer audio frames, and make them available to the end of the filter graph."),
        .init(name: "acrossover", signature: "A->N", description: "Split audio into per-bands streams."),
        .init(name: "acue", signature: "A->A", description: "Delay filtering to match a cue."),
        .init(name: "addroi", signature: "V->V", description: "Add region of interest to frame."),
        .init(name: "adrawgraph", signature: "A->V", description: "Draw a graph using input audio metadata."),
        .init(name: "adynamicequalizer", signature: "A->A", description: "Apply Dynamic Equalization of input audio."),
        .init(
            name: "afftfilt", signature: "A->A",
            description: "Apply arbitrary expressions to samples in frequency domain."),
        .init(
            name: "afireqsrc", signature: "|->A",
            description: "Generate a FIR equalizer coefficients audio stream."),
        .init(name: "afwtdn", signature: "A->A", description: "Denoise audio stream using Wavelets."),
        .init(name: "agraphmonitor", signature: "A->V", description: "Show various filtergraph stats."),
        .init(name: "ahistogram", signature: "A->V", description: "Convert input audio to histogram video output."),
        .init(
            name: "aiir", signature: "A->N",
            description: "Apply Infinite Impulse Response filter with supplied coefficients."),
        .init(name: "ainterleave", signature: "N->A", description: "Temporally interleave audio inputs."),
        .init(name: "alatency", signature: "A->A", description: "Report audio filtering latency."),
        .init(name: "ametadata", signature: "A->A", description: "Manipulate audio frame metadata."),
        .init(name: "amovie", signature: "|->N", description: "Read audio from a movie source."),
        .init(
            name: "anequalizer", signature: "A->N",
            description: "Apply high-order audio parametric multi band equalizer."),
        .init(
            name: "anlmf", signature: "AA->A",
            description: "Apply Normalized Least-Mean-Fourth algorithm to first audio stream."),
        .init(name: "aperms", signature: "A->A", description: "Set permissions for the output audio frame."),
        .init(name: "arealtime", signature: "A->A", description: "Slow down filtering to match realtime."),
        .init(
            name: "arls", signature: "AA->A",
            description: "Apply Recursive Least Squares algorithm to first audio stream."),
        .init(name: "asegment", signature: "A->N", description: "Segment audio stream."),
        .init(name: "aselect", signature: "A->N", description: "Select audio frames to pass in output."),
        .init(name: "asidedata", signature: "A->A", description: "Manipulate audio frame side data."),
        .init(name: "asplit", signature: "A->N", description: "Pass on the audio input to N audio outputs."),
        .init(name: "astreamselect", signature: "N->N", description: "Select audio streams."),
        .init(
            name: "avectorscope", signature: "A->V", description: "Convert input audio to vectorscope video output."),
        .init(name: "avsynctest", signature: "|->AV", description: "Generate an Audio Video Sync Test."),
        .init(name: "backgroundkey", signature: "V->V", description: "Turns a static background into transparency."),
        .init(name: "bench", signature: "V->V", description: "Benchmark part of a filtergraph."),
        .init(name: "bitplanenoise", signature: "V->V", description: "Measure bit plane noise."),
        .init(name: "blackframe", signature: "V->V", description: "Detect frames that are (almost) black."),
        .init(name: "blockdetect", signature: "V->V", description: "Blockdetect filter."),
        .init(name: "bm3d", signature: "N->V", description: "Block-Matching 3D denoiser."),
        .init(
            name: "buffer", signature: "|->V",
            description: "Buffer video frames, and make them accessible to the filterchain."),
        .init(
            name: "buffersink", signature: "V->|",
            description: "Buffer video frames, and make them available to the end of the filter graph."),
        .init(name: "ciescope", signature: "V->V", description: "Video CIE scope."),
        .init(name: "colordetect", signature: "V->V", description: "Detect video color properties."),
        .init(name: "colormap", signature: "VVV->V", description: "Apply custom Color Maps to video stream."),
        .init(name: "colormatrix", signature: "V->V", description: "Convert color matrix."),
        .init(name: "colorspace", signature: "V->V", description: "Convert between colorspaces."),
        .init(
            name: "convolve", signature: "VV->V", description: "Convolve first video stream with second video stream."),
        .init(name: "cover_rect", signature: "V->V", description: "Find and cover a user specified object."),
        .init(name: "cue", signature: "V->V", description: "Delay filtering to match a cue."),
        .init(name: "datascope", signature: "V->V", description: "Video data analysis."),
        .init(name: "dctdnoiz", signature: "V->V", description: "Denoise frames using 2D DCT via vDSP."),
        .init(name: "decimate", signature: "N->V", description: "Decimate frames (post field matching filter)."),
        .init(
            name: "deconvolve", signature: "VV->V",
            description: "Deconvolve first video stream with second video stream."),
        .init(name: "dedot", signature: "V->V", description: "Reduce cross-luminance and cross-color."),
        .init(name: "dejudder", signature: "V->V", description: "Remove judder produced by pullup."),
        .init(name: "deshake", signature: "V->V", description: "Stabilize shaky video."),
        .init(name: "detelecine", signature: "V->V", description: "Apply an inverse telecine pattern."),
        .init(name: "displace", signature: "VVV->V", description: "Displace pixels."),
        .init(
            name: "doubleweave", signature: "V->V",
            description: "Weave input video fields into double number of frames."),
        .init(name: "drawgraph", signature: "V->V", description: "Draw a graph using input video metadata."),
        .init(name: "elbg", signature: "V->V", description: "Apply posterize effect, using the ELBG algorithm."),
        .init(name: "estdif", signature: "V->V", description: "Apply Edge Slope Tracing deinterlace."),
        .init(name: "feedback", signature: "VV->VV", description: "Apply feedback video filter."),
        .init(name: "fftdnoiz", signature: "V->V", description: "Denoise frames using FFT via vDSP."),
        .init(
            name: "fftfilt", signature: "V->V",
            description: "Apply arbitrary expressions to pixels in frequency domain."),
        .init(name: "field", signature: "V->V", description: "Extract a field from the input video."),
        .init(name: "fieldmatch", signature: "N->V", description: "Field matching for inverse telecine."),
        .init(name: "fieldorder", signature: "V->V", description: "Set the field order."),
        .init(name: "find_rect", signature: "V->V", description: "Find a user specified object."),
        .init(name: "floodfill", signature: "V->V", description: "Fill area with same color with another color."),
        .init(name: "framepack", signature: "VV->V", description: "Generate a frame packed stereoscopic video."),
        .init(
            name: "framerate", signature: "V->V",
            description: "Upsamples or downsamples progressive source between frame rates."),
        .init(name: "framestep", signature: "V->V", description: "Select one frame every N frames."),
        .init(name: "freezedetect", signature: "V->V", description: "Detects frozen video input."),
        .init(name: "freezeframes", signature: "VV->V", description: "Freeze video frames."),
        .init(name: "fspp", signature: "V->V", description: "Apply Fast Simple Post-processing filter."),
        .init(name: "gainmap", signature: "VV->V", description: "Generate a gain map from a base/alternate pair."),
        .init(name: "gradfun", signature: "V->V", description: "Debands video quickly using gradients."),
        .init(name: "graphmonitor", signature: "V->V", description: "Show various filtergraph stats."),
        .init(
            name: "greyedge", signature: "V->V", description: "Estimates scene illumination by grey edge assumption."),
        .init(name: "guided", signature: "N->V", description: "Apply Guided filter."),
        .init(name: "haldclut", signature: "VV->V", description: "Adjust colors using a Hald CLUT."),
        .init(
            name: "headphone", signature: "N->A",
            description: "Apply headphone binaural spatialization with HRTFs in additional streams."),
        .init(
            name: "hqx", signature: "V->V",
            description: "Scale the input by 2, 3 or 4 using the hq*x magnification algorithm."),
        .init(name: "hsvhold", signature: "V->V", description: "Turns a certain HSV range into gray."),
        .init(name: "hsvkey", signature: "V->V", description: "Turns a certain HSV range into transparency."),
        .init(name: "huesaturation", signature: "V->V", description: "Apply hue-saturation-intensity adjustments."),
        .init(name: "hwdownload", signature: "V->V", description: "Download a hardware frame to a normal frame."),
        .init(name: "hwmap", signature: "V->V", description: "Map hardware frames."),
        .init(name: "hwupload", signature: "V->V", description: "Upload a normal frame to a hardware frame."),
        .init(
            name: "hysteresis", signature: "VV->V",
            description: "Grow first stream into second stream by connecting components."),
        .init(name: "identity", signature: "VV->V", description: "Calculate the Identity between two video streams."),
        .init(name: "idet", signature: "V->V", description: "Interlace detect Filter."),
        .init(name: "il", signature: "V->V", description: "Deinterleave or interleave fields."),
        .init(name: "interlace", signature: "V->V", description: "Convert progressive video into interlaced."),
        .init(name: "interleave", signature: "N->V", description: "Temporally interleave video inputs."),
        .init(name: "join", signature: "N->A", description: "Join multiple audio streams into multi-channel output."),
        .init(name: "kerndeint", signature: "V->V", description: "Apply kernel deinterlacing to the input."),
        .init(name: "lagfun", signature: "V->V", description: "Slowly update darker pixels."),
        .init(name: "latency", signature: "V->V", description: "Report video filtering latency."),
        .init(
            name: "latticepal", signature: "V->V",
            description: "Convert RGB to PAL8 using a per-frame FCC lattice palette."),
        .init(name: "limitdiff", signature: "N->V", description: "Apply filtering with limiting difference."),
        .init(name: "loop", signature: "V->V", description: "Loop video frames."),
        .init(name: "lut1d", signature: "V->V", description: "Adjust colors using a 1D LUT via vImage."),
        .init(name: "lut2", signature: "VV->V", description: "Compute and apply a lookup table from two video inputs."),
        .init(
            name: "maskedclamp", signature: "VVV->V",
            description: "Clamp first stream with second stream and third stream."),
        .init(
            name: "maskedmax", signature: "VVV->V",
            description: "Apply filtering with maximum difference of two streams."),
        .init(
            name: "maskedmerge", signature: "VVV->V",
            description: "Merge first stream with second stream using third stream as mask."),
        .init(
            name: "maskedmin", signature: "VVV->V",
            description: "Apply filtering with minimum difference of two streams."),
        .init(
            name: "maskedthreshold", signature: "VV->V",
            description: "Pick pixels comparing absolute difference of two streams with threshold."),
        .init(name: "maskfun", signature: "V->V", description: "Create Mask."),
        .init(name: "mcdeint", signature: "V->V", description: "Apply motion compensating deinterlacing."),
        .init(name: "mergeplanes", signature: "N->V", description: "Merge planes."),
        .init(name: "mestimate", signature: "V->V", description: "Generate motion vectors."),
        .init(name: "metadata", signature: "V->V", description: "Manipulate video frame metadata."),
        .init(name: "midequalizer", signature: "VV->V", description: "Apply Midway Equalization."),
        .init(
            name: "minterpolate", signature: "V->V", description: "Frame rate conversion using Motion Interpolation."),
        .init(name: "mix", signature: "N->V", description: "Mix video inputs."),
        .init(name: "morpho", signature: "VV->V", description: "Apply Morphological filter."),
        .init(name: "movie", signature: "|->N", description: "Read from a movie source."),
        .init(name: "mpdecimate", signature: "V->V", description: "Remove near-duplicate frames."),
        .init(
            name: "multiply", signature: "VV->V", description: "Multiply first video stream with second video stream."),
        .init(name: "nlmeans", signature: "V->V", description: "Non-local means denoiser."),
        .init(
            name: "noformat", signature: "V->V",
            description: "Force filtergraph not to use specified pixel formats for the next filter."),
        .init(name: "oscilloscope", signature: "V->V", description: "2D Video Oscilloscope."),
        .init(name: "owdenoise", signature: "V->V", description: "Denoise using wavelets."),
        .init(name: "perms", signature: "V->V", description: "Set permissions for the output video frame."),
        .init(name: "phase", signature: "V->V", description: "Phase shift fields."),
        .init(
            name: "photosensitivity", signature: "V->V",
            description: "Filter out photosensitive epilepsy seizure-inducing flashes."),
        .init(name: "pixdesctest", signature: "V->V", description: "Test pixel format definitions."),
        .init(name: "pixscope", signature: "V->V", description: "Pixel data analysis."),
        .init(name: "pp7", signature: "V->V", description: "Apply Postprocessing 7 filter."),
        .init(
            name: "premultiply_dynamic", signature: "V->V",
            description: "Premultiply or unpremultiply an image in-place."),
        .init(name: "pullup", signature: "V->V", description: "Pullup from field sequence to frames."),
        .init(name: "random", signature: "V->V", description: "Return random frames."),
        .init(
            name: "readeia608", signature: "V->V",
            description: "Read EIA-608 Closed Caption codes from input video and write to frame metadata."),
        .init(
            name: "readvitc", signature: "V->V",
            description: "Read vertical interval timecode and write it to frame metadata."),
        .init(name: "realtime", signature: "V->V", description: "Slow down filtering to match realtime."),
        .init(name: "remap", signature: "VVV->V", description: "Remap pixels."),
        .init(name: "removegrain", signature: "V->V", description: "Remove grain."),
        .init(name: "removelogo", signature: "V->V", description: "Remove a TV logo based on a mask image."),
        .init(
            name: "repeatfields", signature: "V->V", description: "Hard repeat fields based on MPEG repeat field flag."),
        .init(name: "sab", signature: "V->V", description: "Apply shape adaptive blur."),
        .init(name: "scale2ref", signature: "VV->VV", description: "Scale input video size to match reference."),
        .init(name: "scale_vt", signature: "V->V", description: "Scale VideoToolbox/Apple Silicon frames."),
        .init(name: "scdet", signature: "V->V", description: "Detect video scene change."),
        .init(name: "segment", signature: "V->N", description: "Segment video stream."),
        .init(name: "select", signature: "V->N", description: "Select video frames to pass in output."),
        .init(
            name: "selectivecolor", signature: "V->V", description: "Apply CMYK adjustments to specific color ranges."),
        .init(name: "setfield", signature: "V->V", description: "Force field for the output video frame."),
        .init(
            name: "setparams", signature: "V->V",
            description: "Force field, or color property for the output video frame."),
        .init(name: "setrange", signature: "V->V", description: "Force color range for the output video frame."),
        .init(name: "settb", signature: "V->V", description: "Set timebase for the video output link."),
        .init(name: "shear", signature: "V->V", description: "Shear transform the input image via vImage."),
        .init(name: "showcqt", signature: "A->V", description: "Convert input audio to a CQT spectrum video output."),
        .init(name: "showcwt", signature: "A->V", description: "Convert input audio to a CWT spectrum video output."),
        .init(name: "showfreqs", signature: "A->V", description: "Convert input audio to a frequencies video output."),
        .init(name: "showpalette", signature: "V->V", description: "Display frame palette."),
        .init(name: "showspatial", signature: "A->V", description: "Convert input audio to a spatial video output."),
        .init(name: "shuffleframes", signature: "V->V", description: "Shuffle video frames."),
        .init(name: "shufflepixels", signature: "V->V", description: "Shuffle video pixels."),
        .init(name: "sidedata", signature: "V->V", description: "Manipulate video frame side data."),
        .init(name: "signature", signature: "N->V", description: "Calculate the MPEG-7 video signature."),
        .init(
            name: "siti", signature: "V->V",
            description: "Calculate spatial information (SI) and temporal information (TI)."),
        .init(
            name: "smartblur", signature: "V->V", description: "Blur the input video without impacting the outlines."),
        .init(name: "spectrumsynth", signature: "VV->A", description: "Convert input spectrum videos to audio output."),
        .init(name: "split", signature: "V->N", description: "Pass on the input to N video outputs."),
        .init(name: "spp", signature: "V->V", description: "Apply a simple post processing filter."),
        .init(name: "ssim360", signature: "VV->V", description: "Calculate the SSIM between two 360 video streams."),
        .init(name: "streamselect", signature: "N->N", description: "Select video streams."),
        .init(name: "telecine", signature: "V->V", description: "Apply a telecine pattern."),
        .init(name: "thistogram", signature: "V->V", description: "Compute and draw a temporal histogram."),
        .init(name: "thumbnail", signature: "V->V", description: "Select the most representative frame in a sequence."),
        .init(name: "tiltandshift", signature: "V->V", description: "Generate a tilt-and-shift'd video."),
        .init(name: "tinterlace", signature: "V->V", description: "Perform temporal field interlacing."),
        .init(
            name: "tlut2", signature: "V->V",
            description: "Compute and apply a lookup table from two successive frames."),
        .init(name: "tmidequalizer", signature: "V->V", description: "Apply Temporal Midway Equalization."),
        .init(name: "transpose_vt", signature: "V->V", description: "Transpose VideoToolbox/Apple Silicon frames."),
        .init(name: "untile", signature: "V->V", description: "Untile a frame into a sequence of frames."),
        .init(name: "uspp", signature: "V->V", description: "Apply Ultra Simple / Slow Post-processing filter."),
        .init(name: "vaguedenoiser", signature: "V->V", description: "Apply a Wavelet based Denoiser."),
        .init(name: "varblur", signature: "VV->V", description: "Apply Variable Blur filter."),
        .init(name: "vfrdet", signature: "V->V", description: "Variable frame rate detect filter."),
        .init(name: "vif", signature: "VV->V", description: "Calculate the VIF between two video streams."),
        .init(name: "vmafmotion", signature: "V->V", description: "Calculate the VMAF Motion score."),
        .init(name: "w3fdif", signature: "V->V", description: "Apply Martin Weston three field deinterlace."),
        .init(
            name: "xcorrelate", signature: "VV->V",
            description: "Cross-correlate first video stream with second video stream."),
        .init(name: "xmedian", signature: "N->V", description: "Pick median pixels from several video inputs."),
        .init(
            name: "yadif_videotoolbox", signature: "V->V",
            description: "YADIF for VideoToolbox/Apple Silicon frames."),
        // v1.7 Remaining 9 Native FFmpeg 9.1 Filters (482/483 FFmpeg 9.1 filter parity — 99.8%)
        .init(
            name: "arnndn", signature: "A->A", description: "Reduce noise from speech using Recurrent Neural Networks."),
        .init(name: "asendcmd", signature: "A->A", description: "Send commands to audio filters."),
        .init(name: "ccrepack", signature: "V->V", description: "Repack CEA-708 closed caption metadata."),
        .init(name: "codecview", signature: "V->V", description: "Visualize motion vectors, blocks, and QP."),
        .init(name: "fieldhint", signature: "V->V", description: "Field matching using hints."),
        .init(name: "fsync", signature: "V->V", description: "Synchronize video frames from external source."),
        .init(
            name: "nnedi", signature: "V->V",
            description: "Apply neural network edge directed interpolation intra-only deinterlacer."),
        .init(name: "qp", signature: "V->V", description: "Change video quantization parameters."),
        .init(name: "sendcmd", signature: "V->V", description: "Send commands to video filters."),
        .init(name: "libvmaf", signature: "VV->V", description: "Calculate the VMAF between two video streams."),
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
            let paddedName =
                filter.name.count >= 17
                ? filter.name : filter.name.padding(toLength: 17, withPad: " ", startingAt: 0)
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
        var lines = ["Supported file protocols:", "Input:"]
        for proto in ProtocolIO.supportedInputProtocols {
            lines.append("  \(proto)")
        }
        lines.append("Output:")
        for proto in ProtocolIO.supportedOutputProtocols {
            lines.append("  \(proto)")
        }
        return lines.joined(separator: "\n")
    }
}
