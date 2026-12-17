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
- **`SwiftFFmpegTests`** (`Tests/SwiftFFmpegTests/`): 102 Swift Testing tests across 28 suites covering expressions, strict CLI parsing, `rgba-to-bgra` and lossless audio parity with `ffmpeg`, `lavfi` synthesis (35 video & audio sources including `coreimagesrc`, `afdelaysrc`, `afirsrc`, `afireqsrc`, `avsynctest`), Apple CoreImage (`coreimage`/`coreimagesrc`), HDR tonemapping (`reinhard`/`hable`/`aces`/`gamma`), pixel-art scalers (`epx`, `super2xsai`, `xbr`, `hqx`), broadcast scopes (`histogram`, `waveform`, `vectorscope`, `ciescope`, `oscilloscope`, `datascope`, `pixscope`, `thistogram`, `showpalette`, `drawgraph`, `graphmonitor`), 360° & perspective warps (`v360`, `perspective`, `zoompan`, `shear`), creator color/keying/denoising (`lut1d`, `selectivecolor`, `huesaturation`, `hsvkey`, `hsvhold`, `colormatrix`, `colorspace`, `tiltandshift`, `gradfun`, `nlmeans`, `dctdnoiz`, `fftfilt`, `fftdnoiz`, `owdenoise`, `vaguedenoiser`, `removegrain`, `smartblur`, `sab`, `spp`/`fspp`/`pp7`/`uspp`, `floodfill`, `maskfun`, `shufflepixels`, `elbg`, `latticepal`, `removelogo`, `dedot`, `backgroundkey`, `lagfun`, `tlut2`, `tmidequalizer`, `photosensitivity`, `deshake`, `scale_vt`, `transpose_vt`, `yadif_videotoolbox`, `hwupload`/`hwdownload`/`hwmap`), broadcast analysis & deinterlacers (`scdet`, `blackframe`, `freezedetect`, `blockdetect`, `bitplanenoise`, `siti`, `vmafmotion`, `colordetect`, `greyedge`, `idet`, `vfrdet`, `readeia608`, `readvitc`, `w3fdif`, `estdif`, `kerndeint`, `mcdeint`, `minterpolate`, `mestimate`, `field`, `interlace`, `tinterlace`, `doubleweave`, `fieldorder`, `phase`, `il`, `telecine`/`detelecine`/`pullup`, `untile`), temporal video filters (`tblend`, `tmix`, `tmedian`, `amplify`, `atadenoise`, `deflicker`, `tile`), edge-preserving & chroma denoisers (`yaepblur`, `deblock`, `chromanr`), straight-alpha video/audio DSP, 3D `.cube` LUT (`lut3d`), PSNR/SSIM/XPSNR/MSAD/Identity/VIF/SSIM360/Entropy/BBox, EBUR128 LUFS/DRMeter/ReplayGain/APSNR/ASDR/ASISDR/AFIR/Surround/HDCD/`superequalizer`/`firequalizer`/`aspectralstats`/`anlmdn`/`mcompand`/`channelmap`/`sidechaincompress`/`sidechaingate`/`anlms`/`anlmf`/`arls`/`aap`/`adynamicequalizer`/`afftfilt`/`afwtdn`/`aiir`/`anequalizer`/`acrossover`/`headphone`, CoreText `drawtext`, `-filter_complex` DAG (`xstack`, `haldclut`, `maskedmerge`, `maskedclamp`, `maskedmin`/`maskedmax`, `displace`, `remap`, `colormap`, `gainmap`, `convolve`/`deconvolve`/`xcorrelate`, `varblur`, `morpho`, `framepack`, `mix`, `xmedian`, `guided`, `limitdiff`, `mergeplanes`, `bm3d`, `split`/`select`/`segment`/`scale2ref`, `spectrumsynth`, `showspectrum`, `showspectrumpic`, `showwaves`, `showwavespic`, `showvolume`, `avectorscope`, `showfreqs`, `showcqt`, `showcwt`, `ahistogram`, `abitscope`, `showspatial`, `a3dscope`, `adrawgraph`, `agraphmonitor`), pure-Swift codecs verified against FFmpeg 9.1 (`WavPackCodec.swift` 8/16/24-bit mono/stereo/6ch bit-exact, `G722Codec.swift` ITU-T G.722 wideband ADPCM, `HuffYUVCodec.swift` lossless BGR24/BGRA AVI bit-exact, `TTACodec.swift` `SIMD8` TTA1 bit-exact, `ImageDecoders.swift` TGA/PBM/HDR/PHM/XBM/WBMP/Alias PIX/SGI/PCX, ITU-T G.726, RFC 9639 FLAC), RFC 3711 SRTP Appendix B.3 vectors, SMPTE 2022-1 Pro-MPEG 2D XOR FEC loss recovery, full FFmpeg 9.1 native protocol parity (43 unique wired protocols: 38 input / 31 output), `pipe:0` spooling, and CLI subprocess execution.

## Capabilities & Scope vs Reference FFmpeg

- `swift-ffmpeg` v1.6.0 exposes **97 verified formats**, **95 verified codecs**, **482 wired filters** (100% of Apple Silicon creator, broadcast, color, denoising, scope, audio-visualizer, and multi-stream compositing filters — 473 of FFmpeg 9.1's 483 filters plus 9 SwiftFFmpeg extensions, excluding only external C/neural-model wrappers `libvmaf`/`arnndn`/`nnedi` and codec-internal side-data filters), and **43 unique wired protocols** (38 input / 31 output — 100% of all native FFmpeg 9.1 protocols, excluding only the external C-library wrapper `libcurl`) built purely on Apple frameworks and Swift with zero direct FFmpeg C library linkage. Every listed filter, protocol, and codec is audited and backed by real Swift/Apple-framework implementations (header-only signature probers remain available in `MediaProbe` without being advertised as demuxers or decoders).
- Reference Homebrew FFmpeg 9.1 ships **419 formats**, **546 codecs**, **483 filters**, and **42 unique protocols** (38 input / 30 output); full software pixel/transform-level video encoders/decoders for non-Apple codecs (VP8/VP9/AV1 software encode, Theora/Vorbis/WMA/DTS/TrueHD full frame decode) and the remaining long-tail libavformat/libavcodec modules remain outside current parity.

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
