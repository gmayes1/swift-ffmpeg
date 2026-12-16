# SwiftFFmpeg

A native Swift 6.4 reimplementation targeting core FFmpeg / FFprobe / FFplay CLI and media pipeline workflows on macOS 27 using Apple's frameworks (`AVFoundation`, `VideoToolbox`, `AudioToolbox`, `AVFAudio`, `Accelerate`, `CoreMedia`, `CoreVideo`, `ImageIO`, `System`) with zero direct FFmpeg C library linkage.

## Architecture

- **`SwiftFFmpegCore`** (`Sources/SwiftFFmpegCore/`):
  - `CLIOptions.swift`, `Capabilities.swift`, `CoreUtilities.swift`: FFmpeg, FFprobe, and FFplay argument parsing with strict unknown-flag rejection, `-y`/`-n` atomic staging (`OutputStaging`), `@TaskLocal` log-level routing (`DiagnosticContext`), `AssetReaderGuard`, and `MediaWriterConfig` (`-crf`/`-q:v`, `-preset`, `-profile:v`, `-level`, `-movflags frag_keyframe+empty_moov`, `-shortest`, `-stream_loop`, `-start_number`, `-hls_segment_type`, `-hls_list_size`).
  - `FilterExpression.swift`: Shared `FilterGraphTokenizer` (quote/paren/escape-aware `;`, `,`, `:` splitting) and bounded recursive-descent `FilterExprEvaluator` (recursion cap 64, AST node cap 256).
  - `RawPixelPipeline.swift`: Raw pixel conversions (`rgba`, `bgra`, `argb`, `abgr`, `rgb24`, `bgr24`, `gray`, `nv12`, `yuv420p`) with BT.601/BT.709 color matrices, `-ss`/`-t`/`-to` frame slicing, `System.FileDescriptor`, `Span`/`RawSpan`, `InlineArray`, `mmap` + `DispatchQueue.concurrentPerform`, and `Accelerate` `vImage`.
  - `MediaProbe.swift`: Container, image (`png`, `jpg`, `gif`, `bmp`, `heic`, `webp`, `tiff`, Netpbm), subtitle (`srt`, `webvtt`, `ass`), Matroska/WebM, MPEG-TS/M2TS, and extensionless file inspection with `json`, `compact`, `default`, and `csv` formatting, `-show_entries`, `-show_chapters`, `-show_packets`, `-show_frames`, `-count_packets`, `-count_frames`, and `-read_intervals`.
  - `RemuxPipeline.swift`, `MatroskaContainer.swift`, `MpegTSContainer.swift`, `OggContainer.swift`, `AVIAndFLVContainer.swift`, `ExtendedContainers.swift`, `SoftwareCodecs.swift`, `NetworkStreaming.swift`, `PipeInputSpooler.swift`: Multi-input `-map` passthrough (`mov`, `mp4`, `m4a`, `m4v`, `3gp`, `caf`, `wav`, `aiff`), streaming EBML Matroska/WebM mux/demux, 188-byte TS / 192-byte BDAV M2TS ES demux/mux, dual-track fMP4 (`#EXT-X-VERSION:7`) & TS HLS segmentation, Ogg/Opus, AVI & FLV mux/demux, MPEG-DASH `.mpd`, MPEG-PS, MXF, ASF/WMV, IVF, VP8/AV1 OBU/Vorbis/Theora/DTS/TrueHD bitstream parsers, UDP/TCP/RTP/RTSP/HLS network streaming, and 64 KiB streaming `pipe:0` spooling.
  - `PureSwiftAudioCodecs.swift`, `AudioDSP.swift` & `AudioPipeline.swift`: Audio decoding/transcoding (`WAV`, `AIFF`, `AAC`, `AAC-HE`, `ALAC`, `FLAC`, `MP3`, `Opus`, `PCM` 8/16/24/32/64-bit LE/BE, pure-Swift G.711 `pcm_mulaw`/`pcm_alaw` & `adpcm_ima_wav`) and `vDSP.Biquad`/OLA DSP (`volume`, `aresample`, `aformat`, `highpass`, `lowpass`, `bandpass`, `bandreject`/`notch`, `allpass`, `equalizer`, `lowshelf`/`bass`, `highshelf`/`treble`, `afade`, `aecho`, `flanger`, `dcshift`, `stereotools`, `speechnorm`, `afftdn`, auto-cascading `atempo`, `loudnorm`/`dynaudnorm`, `acompressor`, `alimiter`, `silencedetect`, `volumedetect`, `anull`).
  - `VideoFilterGraph.swift`, `FilterComplex.swift`, `ImageFormatPipeline.swift`: Straight-BGRA alpha-preserving `vImage.PixelBuffer` + CoreText filters (`scale`, `crop`, `pad`, `hflip`, `vflip`, `transpose`, `rotate`, `negate`, `eq`, `colorchannelmixer`, `sepia`, `hue`, `unsharp`, `gblur`, `boxblur`, `drawbox`, `drawtext`, `fade`, `yadif`, `setpts`, `format`, `fps`, `vignette`, `colorkey`/`chromakey`, `curves`, `lutrgb`, `edgedetect`, `lenscorrection`, `chromashift`, `null`), `;`-chained `-filter_complex` DAG (`overlay`, `hstack`, `vstack`, `concat`, `amix`, `amerge`, `channelsplit`), `image2` sequences, animated GIF, and Netpbm (`ppm`/`pgm`/`pam`).
  - `SubtitlePipeline.swift`, `CaptureAndPlayback.swift`: Subtitle parsing/conversion (`.srt`, `.vtt`, `.ass`/`.ssa`), `tx3g` (`mov_text`) MP4/MOV muxing, `avfoundation` capture device listing/recording, and `ffplay` audio/video playback.
- **`swift-ffmpeg`** (`Sources/swift-ffmpeg/SwiftFFmpegCLI.swift`): `@main async` CLI entrypoint.
- **`SwiftFFmpegTests`** (`Tests/SwiftFFmpegTests/`): 64 Swift Testing tests across 17 suites covering expressions, strict CLI parsing, `rgba-to-bgra` and lossless audio parity with `ffmpeg`, `lavfi` synthesis (26 video & audio sources), straight-alpha video/audio DSP, 3D `.cube` LUT (`lut3d`), PSNR/SSIM, EBUR128 LUFS, CoreText `drawtext`, `-filter_complex` DAG, `image2`/GIF/Netpbm/QOI/TGA/Farbfeld/PBM/PFM/PHM/HDR/SGI/PCX/PSD/DDS/EXR/DPX/FITS/ICO/JP2/AliasPIX/WBMP/XBM/XPM/XWD/SunRaster, `tx3g`/LRC/TTML/MicroDVD/SBV/SAMI/SCC/SUP/MPL2/JACOsub/RealText subtitles, Matroska/WebM/MPEG-TS/fMP4 HLS/Ogg/AVI/FLV/DASH/MPEG-PS/MXF/ASF/IVF/Y4M/AU/W64/NUT/VOC/IFF/APE/WV/TTA/TAK/DSF/SoX/NIST/AMR/RM/R3D/Bink/Smacker/GXF/LXF/NSV/RoQ/BRSTM/VQF/MMF/PVF/AVR/IRCAM/SBC/Annex-B/ADTS/`ffmetadata`/`crc`/`framecrc` containers, software codec bitstream parsers & pure-Swift + Apple `Compression` codecs (`v210`, `v308`, `v410`, `r210`, `qtrle`, `dfpwm`, `zlib`, `adpcm_ima_qt`, G.711/IMA/MS/Yamaha ADPCM, RoQ/Sol/SDX2/Xan/Derf/Gremlin DPCM, S302M, PackBits), all 40 FFmpeg 9.1 protocols, `pipe:0` spooling, and CLI subprocess execution.

## Capabilities & Scope vs Reference FFmpeg

- `swift-ffmpeg` v1.2.0 exposes **123 formats**, **89 codecs**, **212 filters**, and **40 protocols (100% protocol list coverage vs Homebrew FFmpeg 9.1)** built purely on Apple frameworks and Swift with zero direct FFmpeg C library linkage.
- Reference Homebrew FFmpeg 9.1 ships **419 formats**, **556 codecs**, **483 filters**, and **68 protocols**; full software pixel/transform-level video encoders/decoders for non-Apple codecs (VP8/VP9/AV1 software encode, Theora/Vorbis/WMA/DTS/TrueHD full frame decode) and the remaining long-tail libavfilter/libavformat modules remain outside current parity.

## Build, test, and run

```sh
swift build -c release
swift test
swift format format --in-place --recursive Package.swift Sources Tests
swift format lint --strict --recursive Package.swift Sources Tests

.build/release/swift-ffmpeg -version
.build/release/swift-ffmpeg -formats
.build/release/swift-ffmpeg -codecs
.build/release/swift-ffmpeg -filters
.build/release/swift-ffmpeg -protocols

.build/release/swift-ffmpeg rgba-to-bgra < input.rgba > output.bgra
.build/release/swift-ffmpeg probe input.mp4
.build/release/swift-ffmpeg remux input.mp4 output.mkv
.build/release/swift-ffmpeg -i source.wav -map 0:a:0 -f s16le pipe:1 > samples.pcm
.build/release/swift-ffmpeg -f lavfi -i testsrc2=s=320x240:r=10:d=1 -vf "scale=iw/2:-2,hflip" out.gif

python3 Benchmarks/rgba.py
python3 Benchmarks/release_check.py
```

## Notes on benchmarks and sandbox behavior

- `Benchmarks/rgba.py` compares eight 4K RGBA->BGRA frames against single-threaded FFmpeg rawvideo (`~2.4x` speedup at `~18 ms` vs `~44 ms`, byte-identical output).
- `Benchmarks/release_check.py` verifies zero `libav*` / `libswscale` / `libswresample` runtime linkage (`otool -L`), checks introspection flags, and unconditionally reports `RELEASE BLOCKED` (threshold is 10x raw-pixel speedup and suite-wide parity).
- Hardware VideoToolbox H.264/HEVC encoding/decoding and `IOSurface`-backed `CVPixelBuffer` allocation require standard macOS XPC/IOSurface access outside restricted sandboxes.
