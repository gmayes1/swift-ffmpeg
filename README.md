# SwiftFFmpeg

A native Swift 6.4 reimplementation project targeting FFmpeg CLI and pipeline compatibility on macOS 27 using Apple's native media and compute frameworks (`AVFoundation`, `VideoToolbox`, `AudioToolbox`, `AVFAudio`, `Accelerate`, `CoreMedia`, `CoreVideo`, `ImageIO`, and `System`) with zero direct FFmpeg library linkage.

## Architecture

- **`SwiftFFmpegCore`** (`Sources/SwiftFFmpegCore/`):
  - `CLIOptions.swift` & `Capabilities.swift`: FFmpeg and FFprobe argument parsing (`-version`, `-formats`, `-demuxers`, `-muxers`, `-codecs`, `-decoders`, `-encoders`, `-filters`, `-pix_fmts`, `-sample_fmts`, `-i`, `-map`, `-c:v`, `-c:a`, `-b:v`, `-b:a`, `-s`, `-r`, `-ar`, `-ac`, `-vf`, `-af`, `-ss`, `-t`, `-to`, `-frames:v`, `-vn`, `-an`, `-sn`, `-movflags +faststart`, `-y`, `-n`).
  - `RawPixelPipeline.swift`: High-throughput raw pixel conversions (`rgba`, `bgra`, `argb`, `abgr`, `rgb24`, `bgr24`, `gray`, `nv12`, `yuv420p`) using `System.FileDescriptor`, `Span`/`RawSpan`, `InlineArray`, `mmap` + parallel `DispatchQueue.concurrentPerform`, and `Accelerate` `vImage`.
  - `MediaProbe.swift`: FFprobe-compatible `json`, `compact`, and `default` inspection using async `AVURLAsset` property loading and CoreMedia format descriptions.
  - `RemuxPipeline.swift`: Atomic-staged container passthrough (`mov`, `mp4`, `m4a`, `m4v`, `3gp`, `caf`, `wav`, `aiff`) via `AVAssetExportSession` and macOS 26/27 `AVAssetReader.outputProvider(for:)` (`CMReadySampleBuffer`) + `AVAssetWriter.inputReceiver(for:)`.
  - `AudioPipeline.swift`: Audio decoding and transcoding (`WAV`, `AIFF`, `AAC`, `ALAC`, `FLAC`, `MP3`, `PCM MOV`) to raw PCM (`u8`, `s16le`, `s16be`, `s24le`, `s32le`, `f32le`, `f64le`) or containers via `AVAudioFile` fast path, `AVAssetReader.outputProvider(for:)`, and in-process `AudioToolbox` `ExtAudioFile` fallback, with `vDSP` volume filtering and resampling.
  - `VideoFilterGraph.swift` & `TranscodePipeline.swift`: Accelerate `vImage.PixelBuffer` video filtergraph (`scale`, `crop`, `hflip`, `vflip`, `transpose`, `eq`, `gblur`, `boxblur`, `format`, `fps`, `null`), `ImageIO` frame export (`png`, `jpg`, `tiff`, `heic`), and VideoToolbox/AVFoundation transcoding via `CVReadOnlyPixelBuffer`, `CVMutablePixelBuffer`, and `AVAssetWriterInput.PixelBufferReceiver`.
- **`swift-ffmpeg`** (`Sources/swift-ffmpeg/SwiftFFmpegCLI.swift`): `@main` async CLI entrypoint.
- **`SwiftFFmpegTests`** (`Tests/SwiftFFmpegTests/SwiftFFmpegTests.swift`): Swift Testing suite (`import Testing`) covering CLI parsing, raw pixel parity with FFmpeg, audio decoding parity across lossless/lossy formats, video filters, probing, and remuxing.

## Build, test, and run

```sh
swift build -c release
swift test

.build/release/swift-ffmpeg -version
.build/release/swift-ffmpeg -formats
.build/release/swift-ffmpeg -codecs
.build/release/swift-ffmpeg -filters

.build/release/swift-ffmpeg rgba-to-bgra < input.rgba > output.bgra
.build/release/swift-ffmpeg probe input.mp4
.build/release/swift-ffmpeg remux input.mp4 output.mov
.build/release/swift-ffmpeg -i source.wav -map 0:a:0 -f s16le pipe:1 > samples.pcm
.build/release/swift-ffmpeg -i input.mp4 -vf "scale=1280:-2,hflip" -c:v hevc -c:a aac output.mp4

python3 Benchmarks/rgba.py
python3 Benchmarks/release_check.py
```

## Notes on compatibility and benchmarks

- `Benchmarks/rgba.py` compares eight 4K RGBA->BGRA frames against single-threaded FFmpeg rawvideo.
- `Benchmarks/release_check.py` verifies no `libav*` / `libswscale` / `libswresample` runtime linkage, checks CLI introspection flags, and gates on suite-wide parity and the 10× raw-pixel threshold (process startup and kernel pipe/file I/O bound the 4K raw-pixel CLI benchmark below 10×).
- Hardware VideoToolbox video encoding/decoding and `IOSurface`-backed `CVPixelBuffer` allocation require standard macOS XPC/IOSurface access (outside restricted sandboxes).
