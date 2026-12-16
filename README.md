# SwiftFFmpeg

A native Swift 6.4 reimplementation targeting core FFmpeg / FFprobe / FFplay CLI and media pipeline workflows on macOS 27 using Apple's frameworks (`AVFoundation`, `VideoToolbox`, `AudioToolbox`, `AVFAudio`, `Accelerate`, `CoreMedia`, `CoreVideo`, `ImageIO`, `System`) with zero direct FFmpeg C library linkage.

## Architecture

- **`SwiftFFmpegCore`** (`Sources/SwiftFFmpegCore/`):
  - `CLIOptions.swift` & `Capabilities.swift`: FFmpeg, FFprobe, and FFplay argument parsing (`-version`, `-formats`, `-demuxers`, `-muxers`, `-codecs`, `-decoders`, `-encoders`, `-filters`, `-pix_fmts`, `-sample_fmts`, `-protocols`, `-list_devices`, multi-input `-i`, `-filter_complex`, `-lavfi`, `-hls_time`, `-stream_loop`, `-c:v`, `-c:a`, `-c:s`, `-vf`, `-af`, `-show_entries`, `-show_chapters`, `-of default=noprint_wrappers=1:nokey=1`, `csv`).
  - `RawPixelPipeline.swift`: Raw pixel conversions (`rgba`, `bgra`, `argb`, `abgr`, `rgb24`, `bgr24`, `gray`, `nv12`, `yuv420p`) using `System.FileDescriptor`, `Span`/`RawSpan`, `InlineArray`, `mmap` + `DispatchQueue.concurrentPerform`, and `Accelerate` `vImage`.
  - `MediaProbe.swift`: Container, image (`png`, `jpg`, `gif`, `bmp`, `heic`, `webp`, `tiff`, Netpbm), subtitle (`srt`, `webvtt`, `ass`), Matroska/WebM, and MPEG-TS inspection with `json`, `compact`, `default`, and `csv` formatting plus `-show_entries` and `-show_chapters`.
  - `RemuxPipeline.swift`, `MatroskaContainer.swift`, `MpegTSContainer.swift`: Container passthrough (`mov`, `mp4`, `m4a`, `m4v`, `3gp`, `caf`, `wav`, `aiff`), native EBML Matroska/WebM mux/demux, and 188-byte MPEG-TS muxing + `.m3u8` HLS segmentation.
  - `LavfiSource.swift`: Synthetic sources (`testsrc`, `testsrc2`, `smptebars`, `rgbtestsrc`, `color`, `sine`, `anullsrc`, `anoisesrc`).
  - `AudioDSP.swift` & `AudioPipeline.swift`: Audio decoding/transcoding (`WAV`, `AIFF`, `AAC`, `ALAC`, `FLAC`, `MP3`, `Opus`, `PCM MOV`) and `vDSP.Biquad`/overlap-add DSP (`volume`, `aresample`, `aformat`, `highpass`, `lowpass`, `bandpass`, `equalizer`, `afade`, `atempo`, `loudnorm`, `silencedetect`, `anull`).
  - `VideoFilterGraph.swift`, `FilterComplex.swift`, `ImageFormatPipeline.swift`: `vImage.PixelBuffer` filters (`scale`, `crop`, `pad`, `hflip`, `vflip`, `transpose`, `rotate`, `negate`, `eq`, `hue`, `unsharp`, `gblur`, `boxblur`, `drawbox`, `fade`, `yadif`, `setpts`, `format`, `fps`, `null`), multi-input `-filter_complex` (`overlay`, `hstack`, `vstack`, `concat`, `amix`), `image2` sequences, animated GIF, and Netpbm (`ppm`/`pgm`/`pam`).
  - `SubtitlePipeline.swift`, `PipeInputSpooler.swift`, `CaptureAndPlayback.swift`: Subtitle parsing/conversion (`.srt`, `.vtt`, `.ass`/`.ssa`), magic-byte `pipe:0` container spooling, `avfoundation` capture device listing/recording, and `ffplay` audio/video playback.
- **`swift-ffmpeg`** (`Sources/swift-ffmpeg/SwiftFFmpegCLI.swift`): `@main` async CLI entrypoint.
- **`SwiftFFmpegTests`** (`Tests/SwiftFFmpegTests/SwiftFFmpegTests.swift`): 21 Swift Testing tests across 5 suites covering CLI parsing, `rgba-to-bgra` and lossless audio parity with `ffmpeg`, `lavfi` synthesis, video/audio DSP, `-filter_complex`, `image2`/GIF/Netpbm, subtitles, `MatroskaContainer`/`MpegTSContainer`/HLS validated with `ffprobe`, and `pipe:0` spooling.

## Capabilities & Scope vs Reference FFmpeg

- `swift-ffmpeg` exposes **33 formats**, **29 codecs**, **43 filters**, and **file/http/https/pipe protocols** built purely on Apple frameworks and Swift.
- Reference Homebrew FFmpeg 9.1 ships **419 formats**, **556 codecs**, **483 filters**, and **68 protocols**; third-party/legacy codecs (e.g., VP8/VP9/Theora/WMA/Vorbis/AV1 software encode), streaming network muxers/protocols (RTMP/RTSP/SRT/UDP/TCP), and domain-specific libavfilter filters outside the list above remain unimplemented.

## Build, test, and run

```sh
swift build -c release
swift test

.build/release/swift-ffmpeg -version
.build/release/swift-ffmpeg -formats
.build/release/swift-ffmpeg -codecs
.build/release/swift-ffmpeg -filters
.build/release/swift-ffmpeg -protocols

.build/release/swift-ffmpeg rgba-to-bgra < input.rgba > output.bgra
.build/release/swift-ffmpeg probe input.mp4
.build/release/swift-ffmpeg remux input.mp4 output.mkv
.build/release/swift-ffmpeg -i source.wav -map 0:a:0 -f s16le pipe:1 > samples.pcm
.build/release/swift-ffmpeg -f lavfi -i testsrc=s=320x240:r=10:d=1 -vf "scale=160:120,hflip" out.gif

python3 Benchmarks/rgba.py
python3 Benchmarks/release_check.py
```

## Notes on benchmarks and sandbox behavior

- `Benchmarks/rgba.py` compares eight 4K RGBA->BGRA frames against single-threaded FFmpeg rawvideo (`~2.4x` speedup at `~18 ms` vs `~44 ms`, byte-identical output).
- `Benchmarks/release_check.py` verifies zero `libav*` / `libswscale` / `libswresample` runtime linkage (`otool -L`), checks introspection flags, and unconditionally reports `RELEASE BLOCKED` (threshold is 10x raw-pixel speedup and suite-wide parity).
- Hardware VideoToolbox H.264/HEVC encoding/decoding and `IOSurface`-backed `CVPixelBuffer` allocation require standard macOS XPC/IOSurface access outside restricted sandboxes.
