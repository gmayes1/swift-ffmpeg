# SwiftFFmpeg v0.4: Streaming Parity, Correctness & Unified Pipeline Architecture

*   **Author:** Mayes
*   **Status:** Approved
*   **Date:** 2026-12-16

--------------------------------------------------------------------------------

## Overview

`SwiftFFmpeg` (`swift-ffmpeg` CLI and `SwiftFFmpegCore` library) ports core `ffmpeg`, `ffprobe`, and `ffplay` workflows to Swift 6.4 and Apple media frameworks (`AVFoundation`, `VideoToolbox`, `AudioToolbox`, `AVFAudio`, `Accelerate`, `CoreMedia`, `CoreVideo`, `ImageIO`, `System`) on macOS 27 with zero FFmpeg C library linkage (`libav*`, `libswscale`, `libswresample`). It provides container transcoding, remuxing, media probing, raw pixel streaming (`rgba-to-bgra`, converting 32-bit RGBA packed video frames to BGRA via `vImage`), video/audio filtering, and pure-Swift Matroska/MPEG-TS muxing.

Version 0.3.0 ships working pipelines covering 33 formats, 29 codecs, and 43 filters, compared to Homebrew FFmpeg 9.1's 419 formats, 556 codecs, 483 filters, and 68 protocols. An architectural audit and codebase inspection identified critical defects in v0.3.0: batch memory accumulation on streams and multi-input filtergraphs, silent drops of CLI encoding/muxing flags, routing mismatches (`-f matroska`, `-f mpegts`, `atempo`, premultiplied alpha), missing `AVAssetReader` failure checks, and duplicated writer/staging code across files. Version 0.4 resolves these structural defects while expanding FFmpeg 9.1 parity using Apple frameworks and pure-Swift containers.

## The Problem

1.  **Silent Flag Drops & Corrupted Outputs**: Several parsed flags (`-crf`, `-preset`, `-profile:v`, `-level`, `-shortest`, `-c:s`, `-stream_loop`, `-hls_segment_type`, `-hls_list_size`) are discarded or ignored across multi-input pipelines; `.mkv`/`.webm`/`.ts`/`.m3u8` outputs bypass `-vf`, `-af`, `-c:v`, `-c:a`, and trim options; `-f matroska` fails because routing checks extension `"mkv"` instead of registered format aliases; `atempo` truncates audio in place during container transcodes; premultiplied PNG alpha causes dark borders when composited under straight-alpha assumptions; and several `AVAssetReader` consumption loops omit `reader.status == .failed` verification (including `TranscodePipeline` rawvideo/image/null loops, `FilterComplex`, `AudioPipeline`, `SubtitlePipeline`, `MatroskaContainer`, and `MpegTSContainer`).
2.  **Unbounded Heap Buffering**: `PipeInputSpooler`, `FilterComplexPipeline`, `MatroskaContainer`, and `MpegTSContainer` materialize full streams, decoded frame arrays, or encoded containers in RAM before writing output, while `muxHLS` re-opens and re-reads the source asset from byte zero per segment (`O(N^2)` demux work).
3.  **Duplicated Setup & Capability Drift**: Overwrite checks, `AVAssetWriter` setup (`AVAssetWriterInput`, pixel buffer receivers, encoding settings), color/key-value parsers, and pattern formatters are duplicated across modules with inconsistent `-n` vs. default overwrite behavior, while `Capabilities.swift` advertises unimplemented routes (`mpegts` demux, `format` filter no-op, missing `pcm_f64le` resolver) and omits implemented formats/filters (`webm`, `png`, `tiff`, `webp`, `s24`, `testsrc2`, `smptebars`, `dynaudnorm`).
4.  **Concurrency Escape Hatches & Synchronous CLI Executor Overhead**: `RawPixelPipeline` has an unsynchronized `firstError: vImage_Error` write across concurrent GCD slices alongside `nonisolated(unsafe)` and `@unchecked Sendable` boxes, and `SwiftFFmpegCLI` currently forces `.defaultIsolation(MainActor.self)` and `async` `main()` even on synchronous streaming paths such as `rgba-to-bgra`.
5.  **Test Masking & Missing CLI Subprocess Coverage**: Broad `withKnownIssue` wrappers in `SwiftFFmpegTests.swift` conceal regressions in `TranscodePipeline.transcodeContainer`, missing `ffmpeg`/`ffprobe` binaries cause silent test passes, and subprocess CLI dispatch (`argv[0]` symlink modes, `-n` exit status, `pipe:0` / `pipe:1`) lacks automated coverage.

## Goals

*   Eliminate all silent CLI option drops: map supported encoding/muxing flags (`-crf`, `-q:v`, `-profile:v`, `-level`, `-preset`, `-shortest`, `-hls_segment_type`, `-hls_list_size`, `-stream_loop`, `-c:s`, `-start_number`) to native Apple/Swift behavior or fail with explicit `FFmpegError` usage errors.
*   Achieve bounded memory working sets (`O(1)` active frames/clusters in clip duration) for `PipeInputSpooler` streaming disk spooling, incremental `MatroskaContainer` cluster muxing, single-pass IDR-aligned `muxHLS`, and bounded pull streaming in `FilterComplexPipeline` (noting that seekable `pipe:0` disk spooling and Matroska index metadata remain proportional to stream length).
*   Deliver accurate semantics across supported FFmpeg 9.1 features using Apple frameworks: recursive-descent filter expression evaluation (`iw`, `ih`, `W`, `H`, `ow`, `oh`, `t`, `n`, `PTS`, `between`), `;`-chained `-filter_complex` DAGs with muxed A+V container output, unified straight-alpha pixel buffers with premultiply boundaries around spatial/blend kernels, non-destructive `atempo` sample re-timing with EOF flush, WebM `docType` + RFC 7845 `OpusHead` + B-frame DTS reconstruction, MPEG-TS HEVC VPS/SPS/PPS + PSI bounds fix + TS demuxing, and `MediaProbe` `-show_packets` / `-show_frames` / `-read_intervals`.
*   Drive CLI validation, introspection (`Capabilities.swift`), and pipeline routing from shared canonical descriptors (`FormatInfo`, `CodecInfo`, `FilterInfo`), unifying overwrite staging (`-y`, `-n` exit `1`, default fail), `-loglevel` diagnostics, and `AVAssetReader.status` verification.
*   Remove `.defaultIsolation(MainActor.self)`, make `SwiftFFmpegCLI.main()` synchronous (spawning an async bridge only for async subcommands), latch `IOSurface` XPC availability once per process, preserve `420v` (`nv12`) decode/encode when no pixel filter is active, and eliminate unsafe shared mutable state (`firstError`).
*   Verify all unit, container, DSP, filtergraph, and CLI subprocess paths against reference `ffmpeg`/`ffprobe`, isolating only genuine sandbox-blocked VideoToolbox XPC encode/decode assertions when running inside restricted sandboxes.

## Non-Goals

*   Reimplementing proprietary, patent-encumbered, or non-Apple codecs in pure Swift from scratch (such as VP8, VP9, Theora, Vorbis, WMA, WMV, RealVideo, or software AV1 encode).
*   Porting all 419 formats, 556 codecs, 483 filters, and 68 network protocols (RTMP/RTSP/SRT/SMB) of reference FFmpeg 9.1.
*   Building an interactive Cocoa/Metal video window for `ffplay` beyond headless/audio playback.
*   Modifying `Benchmarks/release_check.py` or `Benchmarks/rgba.py`. (`Benchmarks/rgba.py` compares eight 4K `rgba-to-bgra` frames against single-threaded FFmpeg and currently measures `~2.42x`; `Benchmarks/release_check.py` checks zero `libav*` linkage via `otool -L` and ends unconditionally with a `RELEASE BLOCKED` full-parity/10x gate. v0.4 release verification tracks `otool -L` zero linkage, passing `swift test`, and subprocess parity separately.)

## Open Questions

None.

## Critical User Journeys (CUJs)

### CUJ 1: Filtered Container & Multi-Input `-filter_complex` Transcode

*   **Given**: Multiple media inputs (MP4, MKV, MOV, `lavfi`, or image sequences) passed with `-filter_complex "[0:v]scale=iw/2:ih/2[a];[a][1:v]overlay=W-w-10:H-h-10"` and `-c:v h264 -c:a aac -crf 23 -y out.mkv`.
*   **When**: The user runs `swift-ffmpeg`, producing a composited video stream alongside audio into `.mkv`, `.mp4`, or `.m3u8`.
*   **Then**: `FilterGraphTokenizer` splits quoted/nested expressions safely without breaking inside `between(...)` or `min(...)`, `FilterExprEvaluator` resolves dimensions cleanly at stream initialization, bounded pull iterators stream frames without full-clip RAM buffering, straight alpha blends cleanly without dark edge halos, output routes through `MediaContainerWriter` into `MatroskaContainer` / `AVAssetWriter` / `MpegTSContainer`, and `ffprobe` validates the output streams.

### CUJ 2: Streaming Pipe Ingest, HLS Segmentation & Container Remux

*   **Given**: Media piped to `pipe:0` (WAV, WEBP, MP4, MKV, MPEG-TS, rawvideo) or a multi-second asset exported with `-hls_time 2` (`-hls_segment_type mpegts` or `fmp4`) or `-f matroska` / `-f webm`.
*   **When**: `PipeInputSpooler`, `MpegTSContainer.muxHLS`, or `MatroskaContainer.muxFromAsset` executes.
*   **Then**: `rawvideo` streams directly from `pipe:0` without touching disk; seekable container inputs stream chunk-by-chunk to a temp file after 64-byte header sniffing (distinguishing `RIFF` `WAVE` vs. `WEBP` vs. `AVI`); `muxHLS` scans the input asset once outputting IDR-aligned `.ts` segments (with HEVC VPS/SPS/PPS when HEVC is present) or `init.mp4` + `.m4s` (`fmp4`); and Opus audio in MKV/WebM receives a valid RFC 7845 `OpusHead` header.

### CUJ 3: Audio DSP & Timing-Modifying Filter Transcode

*   **Given**: An audio input or `lavfi` generator transcoded with `-af "highpass=f=120,atempo=1.5,acompressor,afade=t=out:st=1:d=0.5" -ar 48000 -ac 2` into `.wav` or `.m4a`.
*   **When**: `AudioPipeline` or `TranscodePipeline` processes decoded PCM buffers.
*   **Then**: `TranscodePipeline` emits newly allocated `CMReadySampleBuffer` objects (`CoreMedia`'s macOS 26/27 typed wrapper over `CMSampleBuffer`) sized to each filtered buffer with recomputed monotonic PTS, auto-cascades `atempo` factors outside `0.5...2.0`, flushes overlap-add tail samples at EOS, resamples `lavfi` sources to `-ar`/`-ac`, and emits `-loglevel`-filtered diagnostics via `DiagnosticContext`.

### CUJ 4: Packet/Frame Probing & Explicit CLI Error Behavior

*   **Given**: A user runs `ffprobe -show_packets -read_intervals %+0.5 -of csv input.mp4`, `swift-ffmpeg -i input.mp4 -n existing.mp4`, or passes an unsupported flag `-bogus`.
*   **When**: `CLIParser`, `MediaProbe`, or `SwiftFFmpegCLI` runs.
*   **Then**: `ffprobe` streams packets/frames within `-read_intervals` using consistent JSON and text (`default`/`compact`/`csv`) field projections; `-n` writes an existence notice to stderr and exits `1` matching FFmpeg without modifying the existing file; and unrecognized flags fail with exit `64` and clear usage diagnostics.

## Technical Plan (Architecture)

To replace duplicated branch-specific code while preserving existing public Swift entry points, `SwiftFFmpegCore` is structured into layered components orchestrated through shared registries, staging, diagnostics, and streaming container/filter contracts:

```text
+------------------------------------------------------------------------+
| CLI Entrypoint (SwiftFFmpegCLI): synchronous main(), tool/arg dispatch |
+------------------------------------------------------------------------+
                                    |
                                    v
+------------------------------------------------------------------------+
| Parsing & Registry: CLIParser -> TranscodeJob / ProbeOptions           |
| Capabilities (`FormatInfo`, `CodecInfo`, `FilterInfo`)                 |
+------------------------------------------------------------------------+
         |                                                |
         v                                                v
+-----------------------------------+    +-------------------------------+
| Shared Services                   |    | Inspection: MediaProbe        |
| - OutputStaging (-y / -n / atomic)|    | (format, stream, chapter,     |
| - DiagnosticContext (LogLevel)    |    |  packet, frame; JSON & text)  |
| - FilterGraphTokenizer & ExprEval |    +-------------------------------+
| - MediaWriterConfig & ReaderGuard |
+-----------------------------------+
         |
         v
+------------------------------------------------------------------------+
| Unified Media Pipelines (TranscodePipeline / RemuxPipeline / RawPixel) |
| - Sources: AVFoundation, PipeInputSpooler, Lavfi, MKV, MPEG-TS, Image2 |
| - Filters: VideoFilterGraph (vImage, straight alpha), AudioDSP (vDSP), |
|            FilterComplex (bounded pull DAG -> A+V compositing/mixing)  |
| - Sinks: AVAssetWriter (MP4/MOV/fMP4 HLS), Matroska (EBML streaming),  |
|          MpegTS (188B TS / single-pass HLS), Raw, Audio, ImageIO       |
+------------------------------------------------------------------------+
```

### Architectural Decisions & Mechanisms

1.  **Synchronous CLI Fast Path & Process-Wide Capabilities Derivation**: `Package.swift` drops `.defaultIsolation(MainActor.self)` and `SwiftFFmpegCLI.main()` becomes synchronous (bridging async commands like `probe`/`remux`/`transcode` via a `DispatchSemaphore` + `Task` wrapper) so `rgba-to-bgra` and introspection execute with zero `MainActor` or cooperative-executor startup. `RawPixelPipeline` remains decoupled from `VideoFilterGraph` and uses lock-free per-slice error slots.
2.  **Shared Infrastructure Consolidation**: `OutputStaging` consolidates `RemuxPipeline.stageAndPublish` with uniform `-y`/`-n`/default fail checks across all file and descriptor outputs. `AssetReaderGuard` enforces `reader.status != .failed` on all `AVAssetReader` loops. `MediaWriterConfig` centralizes `AVAssetWriter` encoding settings (`-crf`, `-q:v`, `-profile:v`, `-level`, `-preset`, `-movflags`, `-metadata`) and one-time `Mutex<Bool>` `IOSurface` probing (avoiding per-frame XPC retries in sandboxes). `DiagnosticContext` passes `LogLevel` explicitly across both async tasks and synchronous GCD blocks.
3.  **Streaming Container, Pipe, and Decode Boundaries**:
    *   *Input Staging Normalization*: A shared pre-dispatch input normalizer spools non-rawvideo `pipe:0` inputs and stages `.mkv`/`.webm`/`.ts`/`.m2ts` inputs (to temporary `.mov` when entering filtered/raw/audio/image/`filter_complex` pipelines) once before branch dispatch, eliminating duplicated input loading across `TranscodePipeline`, `FilterComplex`, and `AudioPipeline`.
    *   `PipeInputSpooler` sniffs the first up-to-64 bytes of `stdin` (distinguishing `RIFF` `WAVE`/`WEBP`/`AVI`, `JPEG`, `BMP`, `Netpbm`, `CAF`, `M2TS`/`TS`, `MKV`, `MP4`) and streams subsequent 64 KiB chunks directly to a temporary `FileDescriptor` without full-stream RAM buffering (skipping disk spooling entirely for `rawvideo`).
    *   `MatroskaContainer` guards EBML lengths, parses Xiph/EBML/fixed-size lacing and `BlockDuration` subtitle timing, sets `docType = "webm"` when muxing `.webm` (validating Opus audio and rejecting AVC/HEVC in WebM), writes RFC 7845 `OpusHead` + inverse CoreAudio magic cookies, reconstructs monotonic decode-order DTS alongside shifted PTS during MKV -> MOV/MP4 demuxing, and writes Clusters incrementally to `FileDescriptor` using a 1-packet-per-track sequential pull loop and EBML size backpatching (`lseek`) or unknown-size `0x01FFFFFFFFFFFFFF` on non-seekable streams. For MKV/WebM transcodes with filters (`-vf`/`-af`/`-c:v`/`-c:a`), inputs stage via `MatroskaContainer.remuxToAVFoundation` to a temporary `.mov` (or extracted `.srt`), keeping direct `VTDecompressionSession` out of v0.4. Note that because v0.4 excludes VP8/VP9/AV1 video encoders (`Non-Goals`), `.webm` muxing accepts Opus audio (or pre-encoded VP8/VP9/AV1 passthrough) and rejects H.264/HEVC into `.webm` upfront before encoding.
    *   `MpegTSContainer` fixes PSI bounds checks, uses `CMVideoFormatDescriptionCreateFromH264ParameterSets` / `HEVCParameterSets` (reusing CoreMedia SPS parsing), injects parameter sets at every IDR frame, interleaves video/audio in PTS order, adds MPEG-TS ES packet demuxing (`MpegTSContainer.remuxToAVFoundation` -> staged `.mov`), and runs `muxHLS` in a single linear pass split at IDR boundaries (supporting both `.ts` and `AVAssetWriterDelegate` `.fmp4` HLS). Transcode outputs targeting `.mkv`/`.ts`/`.m3u8` render filtered tracks via `MediaWriterConfig` (`AVAssetWriter` `.mov`) before container muxing.
4.  **Expression Scoping, Straight-Alpha Invariants & `420v` Fast Path**: `FilterGraphTokenizer` handles balanced `()`, `[]`, quotes, and `\` escapes across all video, audio, `lavfi`, and `filter_complex` parsers. Init-time parameters (`scale`, `crop`, `pad`, `ow`, `oh`, `iw`, `ih`) bind once stream dimensions are known (rejecting time-varying dimensions on fixed `AVAssetWriterInput` geometry), whereas per-frame parameters (`setpts`, `fade`, `overlay` `t`/`enable`) evaluate per frame. Internal `vImage` buffers standardize on straight BGRA8888 alpha: decoding wraps premultiplied `CGImage` sources through `vImageUnpremultiplyData_RGBA8888`, spatial filters (`scale`, `rotate`, `gblur`, `boxblur`) premultiply/unpremultiply when alpha `< 255`, and `overlay` clips ROIs and runs premultiply (`vImagePremultiplyData_RGBA8888`) -> `vImagePremultipliedAlphaBlend_RGBA8888` -> unpremultiply (`vImageUnpremultiplyData_RGBA8888`) safely in BGRA order. Pure temporal/codec transcodes (`fps`, `setpts`, `-c:v`, `-crf` with no spatial/color pixel filter) negotiate `420v` (`nv12`) between reader and writer, skipping BGRA conversion.
5.  **Bounded Pull `-filter_complex` & Canonical Flag Enforcement**: `-filter_complex` parses `;`-separated DAG stages with named pads into a pull scheduler pulling earliest-PTS upstream inputs through a bounded window (max 8 buffered frames per branch, resolving skew deterministically and closing cleanly on `-shortest`), while `CLIOptions` maps or explicitly rejects every option with zero silent drops.

## Alternatives Considered

### Alternative A: Temp-File Staged Passthrough (`remuxToAVFoundation`) vs. Direct `VTDecompressionSession` + `AudioConverter` for MKV/TS Transcodes

*   **Pros of Direct `VTDecompressionSession` / `AudioConverter`**: Decodes MKV/TS packets straight from disk/pipes without writing an intermediate `.mov` file, reducing temporary disk usage.
*   **Cons of Direct `VTDecompressionSession` / `AudioConverter`**: Requires manual H.264/HEVC B-frame DPB reordering queues, explicit audio priming/padding frame trimming, manual time-range seeking, and separate error state machines instead of reusing `AVAssetReader`.
*   **Decision**: Use staged temporary `.mov` passthrough (`MatroskaContainer.remuxToAVFoundation` / `MpegTSContainer.remuxToAVFoundation`) for MKV/TS inputs entering transcode pipelines in v0.4, eliminating B-frame DPB bugs and keeping zero-copy packet transfer fast while deferring raw decoder sessions to a future increment.

### Alternative B: Bounded Pull DAG with `vImage` vs. `AVMutableVideoComposition` / GPU `CoreImage`

*   **Pros of `AVMutableVideoComposition` / `CoreImage`**: Runs hardware Metal shaders on GPU `IOSurface` buffers outside sandboxes.
*   **Cons of `AVMutableVideoComposition` / `CoreImage`**: Inside restricted macOS sandboxes, `CIContext` renders silently as a no-op and Metal/IOSurface allocation fails (`kCVReturnAllocationFailed`); furthermore `AVMutableVideoComposition` cannot drive `lavfi` frame generators, image sequences, or `.rawvideo`/GIF sinks uniformly.
*   **Decision**: Execute filters and multi-input `-filter_complex` DAGs over bounded pull streams using deterministic CPU `vImage` + `vDSP`, ensuring identical pixel behavior inside sandboxes and production hosts while supporting `AVMutableComposition` only for pure zero-filter container passthrough `concat`.

### Alternative C: Full Sequential Pipe Demuxing (`ByteStream`) vs. `PipeInputSpooler` Temp File + `AVURLAsset`

*   **Pros of Pure Sequential `ByteStream`**: Zero temporary disk usage for all piped inputs.
*   **Cons of Pure Sequential `ByteStream`**: `AVURLAsset` and `AVAssetReader` require random-access file URLs (or custom `AVAssetResourceLoaderDelegate` HTTP-range shims) to parse MP4/MOV `moov` atoms and FLAC/M4A headers.
*   **Decision**: Skip disk spooling for inherently sequential `rawvideo` streams and use bounded 64 KiB streaming chunks in `PipeInputSpooler` for container inputs on `pipe:0`, trading disk space bounded by pipe duration for full `AVURLAsset` compatibility and `O(1)` heap memory.

### Alternative D: Immediate 7-Target SwiftPM Split vs. Single-Module Layered Refactor

*   **Pros of 7-Target Split**: Compiler-enforced acyclic imports across syntax, I/O, containers, codecs, filters, and CLI.
*   **Cons of 7-Target Split**: Breaks existing `import SwiftFFmpegCore` consumers/tests and duplicates target boilerplate before interfaces stabilize.
*   **Decision**: Enforce strict layered separation inside `SwiftFFmpegCore` in v0.4 while preserving public entry points; revisit target extraction (`SwiftFFmpegRawCore`) only after pipeline interfaces stabilize.

## Risks & Mitigations

*   **Untrusted Input / Bitstream Exploitation**: Adversarial EBML VINT sizes, truncated MPEG-TS PSI sections, or deeply nested filter expressions (`scale=((((...))))`) could trigger integer traps, OOB reads, or stack overflow.
    *   *Mitigation*: Enforce `Int(exactly:)` and `boundedSize <= limit - offset` on all EBML elements; guard `MpegTSContainer` PSI offsets up to `secStart + 12`; cap `FilterExprEvaluator` recursion depth at `64` and AST nodes at `256`.
*   **Temp Disk Exhaustion & Symlink/TOCTOU Hazards (`PipeInputSpooler` / `OutputStaging`)**: Unbounded `pipe:0` input fills `/tmp`, and existing symlinks at output paths risk unintended target overwrites.
    *   *Mitigation*: Check overwrite flags atomically via `OutputStaging` + `replaceItemAt` and create unique per-run temp directories with guaranteed `defer` cleanup; configure an optional safety cap/error if temp disk writes fail (`ENOSPC`).
*   **Multi-Input DAG Skew & Stalls (`-filter_complex`)**: Unbalanced input FPS/durations (`overlay`, `amix`) or shared same-asset audio/video tracks pulling into `AVAssetWriter` can stall or buffer indefinitely.
    *   *Mitigation*: Bound each DAG edge buffer to at most 8 frames, always pull the upstream edge with lowest head PTS first, repeat/end frames cleanly on EOF or `-shortest`, and pump A/V branches via independent readers/tasks.
*   **Sandbox VideoToolbox / `IOSurface` XPC Denial**: Hardware encode/decode fails inside sandboxed environments (`-12908` / `-12911`), while `.ioSurface` retry per frame adds syscall latency.
    *   *Mitigation*: Latch `.ioSurface` availability once in a process-level `Mutex<Bool>` fallback flag (logging once per diagnostic context when `.memory` fallback engages), surface explicit sandbox guidance on VT XPC failures, and isolate hardware-dependent tests cleanly in `SwiftFFmpegTests`.

## Non-Functional Requirements

*   **Concurrency & Memory Safety**: Zero data races under Swift 6.4 (`NonisolatedNonsendingByDefault`); zero bare `!` or `try!` force-unwraps on runtime inputs; lock-free error arrays in `DispatchQueue.concurrentPerform`.
*   **Memory Bounds**: Streaming `PipeInputSpooler`, cluster-streaming `MatroskaContainer`, single-pass `muxHLS`, and `FilterComplexPipeline` keep active decoded frame/cluster memory bounded (`O(1)` active working set).
*   **Observability & Failure Explicitness**: Every `AVAssetReader` loop verifies `reader.status != .failed` via `AssetReaderGuard`; all warnings/telemetry obey `LogLevel` via `DiagnosticContext` without printing raw messages in `-loglevel quiet`.

## Future Improvements

*   **Micro-CLI / Lazy Media Bundle Split**: Extract `SwiftFFmpegRawCore` behind `@_exported import` and lazy-load `AVFoundation`/`VideoToolbox` frameworks to remove `dyld` launch tax on raw CLI paths (`rgba-to-bgra`).
*   **Direct Hardware Decode into MKV/TS (`VTDecompressionSession`)**: Replace staged `.mov` intermediaries when zero-disk MKV/TS transcode is required.

--------------------------------------------------------------------------------

## Detailed Implementation Plan

Work executes in five sequential, buildable, and testable phases inside `/Users/mayesgillespie/Developer/swift-ffmpeg` with zero external packages added to `Package.swift`.

### Phase 1: Shared Foundation, Concurrency Safety & CLI/Registry Truthfulness

#### 1. `Package.swift` (Modify)
*   **Changes**: Remove `.defaultIsolation(MainActor.self)` from `let executableSwiftSettings` used by `.executableTarget(name: "swift-ffmpeg")`. Keep `.enableUpcomingFeature("NonisolatedNonsendingByDefault")` and `.enableUpcomingFeature("InferIsolatedConformances")`.

#### 2. `Sources/SwiftFFmpegCore/FFmpegError.swift` (Modify)
*   **Changes**:
    *   Add `case outputCancelledExisting(String)` (`exitCode = 1`, `errorDescription = "File '\(path)' already exists. Exiting."`).
    *   Add `case unsupportedOption(String)` (`exitCode = 64` for invalid/unsupported CLI flags, matching `invalidArguments`).
    *   Refine `missingDimensions` message to `"Raw video input size (-s WxH) or geometry change dimensions are required."`

#### 3. `Sources/SwiftFFmpegCore/CoreUtilities.swift` (Create)
*   **Changes**: Extract unified cross-pipeline helpers:
    *   `public struct DiagnosticContext: Sendable`: holds `public let level: LogLevel` plus per-instance `private let warnedKeys = Mutex<Set<String>>([])`; `@TaskLocal public static var current = DiagnosticContext(level: .info)`; `emit(_ msgLevel: LogLevel, prefix: String? = nil, _ message: String)` and `warnOnce(_ key: String, _ message: String)`.
    *   `public enum OutputStaging`:
        *   `prepareDestination(path: String, overwrite: Bool?, diagnostics: DiagnosticContext) throws -> URL?`: returns `nil` when `path == "-" || path == "pipe:1"`; checks `FileManager.default.fileExists` (`nil` -> throws `FFmpegError.outputAlreadyExists(path)`, `false` -> throws `FFmpegError.outputCancelledExisting(path)`, `true` or missing -> creates parent directories and returns `URL(filePath: path)`).
        *   `stageAndPublish(to destination: URL, overwrite: Bool?, diagnostics: DiagnosticContext, body: (URL) async throws -> Void) async throws` (replaces duplicate logic in `RemuxPipeline.stageAndPublish`, keeping `RemuxPipeline.stageAndPublish` forwarding here for API compatibility).
        *   `openWritableDescriptor(path: String, overwrite: Bool?, diagnostics: DiagnosticContext) throws -> (fd: FileDescriptor, shouldClose: Bool)` implementing identical `-y`/`-n`/default fail semantics for `FileDescriptor` sinks (`AudioPipeline`, `FilterComplex`, `RawPixelPipeline`, `MatroskaContainer`, `MpegTSContainer`).
    *   `public enum AssetReaderGuard`: `verifyCompleted(_ reader: AVAssetReader, context: String) throws` throwing `FFmpegError.mediaFailure("\(context): \(err.localizedDescription)")` if `reader.status == .failed` (and warning if `.cancelled`).
    *   `public final class MediaWriterConfig`:
        *   Shared `static let ioSurfaceAvailable = Mutex<Bool>(true)` latched `false` on first `.ioSurface` allocation failure (`kCVReturnAllocationFailed`), logging one `DiagnosticContext` notice.
        *   Shared helpers `buildVideoOutputSettings(codec:dimensions:bitrate:quality:profile:level:preset:)`, `buildPixelBufferAttributes(width:height:)`, `buildMutablePixelBuffer(width:height:diagnostics:)`, and `applyMetadata(_ metadata: [String: String], to writer: AVAssetWriter)`.
    *   Shared `parseColorRGBA(_ text: String) -> (UInt8, UInt8, UInt8, UInt8)` supporting names, `#RRGGBB`, `0xRRGGBB`, and `@0.5`/`#RRGGBBAA` alpha; and `formatSequencePath(pattern: String, index: Int) -> String`.

#### 4. `Sources/SwiftFFmpegCore/Capabilities.swift` (Modify)
*   **Changes**:
    *   Update `version = "0.4.0"` and expose canonical format/codec/filter descriptor lookup helpers (`normalizeFormatAlias(_ name: String) -> String` mapping `mkv` -> `matroska`, `ts`/`m2ts` -> `mpegts`, `m3u8` -> `hls`, `jpg` -> `jpeg`, `tif` -> `tiff`, `vtt` -> `webvtt`) used directly by both CLI introspection and pipeline routing (`RemuxPipeline`, `TranscodePipeline`).
    *   Synchronize catalog entries strictly with actually executable handlers (updated together with Phases 2–4):
        *   Formats: add `webm` (D/E), `png` (D/E), `jpeg` (D/E), `tiff` (D/E), `webp` (D only), plus raw PCM formats `s8`, `s24be`, `s32be`, `f32be`, `f64be` matching `AudioSampleFormat`. (`mpegts` retains `canDemux: true` backed by Phase 2 TS demuxer).
        *   Codecs: add `pcm_f64le`, `pcm_s24be`, `pcm_s32be`, `pcm_f32be`, `pcm_f64be`, `pcm_s8`, `pcm_mulaw`, `pcm_alaw`, `aac_he` (AudioToolbox); `prores_lt`, `prores_hq`, `prores_proxy`, `prores4444` (VideoToolbox); `jpeg`, `tiff`, `webp` (decode only for `webp`).
        *   Sample formats: add `("s8", 8)`, `("s24", 24)`, `("s24be", 24)`, `("s32be", 32)`, `("fltbe", 32)`, `("dblbe", 64)` (`("dbl", 64)` already exists at line 243).
        *   Filters: add `testsrc2`, `smptebars`, `dynaudnorm`, `lowshelf`, `highshelf`, `allpass`, `bandreject`, `notch`, `bass`, `treble`, `acompressor`, `alimiter`, `volumedetect`, `colorchannelmixer`, `sepia`.

#### 5. `Sources/SwiftFFmpegCore/RawPixelPipeline.swift` (Modify)
*   **Changes**:
    *   Fix `permutePackedChunk` error capture race: allocate `var sliceErrors = [vImage_Error](repeating: kvImageNoError, count: workerCount)`, bind `guard let errBase = buf.baseAddress else { ... }` inside `sliceErrors.withUnsafeMutableBufferPointer` with `nonisolated(unsafe) let errPtr = errBase`, write `errPtr[sliceIndex] = status` inside `DispatchQueue.concurrentPerform`, and inspect `sliceErrors` after `concurrentPerform` (`RawPixelPipeline` keeps zero UI/AVFoundation imports).
    *   Keep `runRawVideo` focused on pure raw conversions/trims: slice frames cleanly when `startTimeSeconds` / `durationSeconds` / `toTimeSeconds` apply (defaulting unspecified raw FPS to `25.0`), and route `-vf`-filtered rawvideo jobs through `TranscodePipeline` before `runRawVideo`.
    *   Add optional `VideoColorMatrix` (`bt601` / `bt709`) parameter to `makeYpCbCrToARGBInfo` / `makeARGBToYpCbCrInfo` (defaulting to `bt709` when `width >= 1280` or `bt601` otherwise unless explicitly overridden by `-colorspace`).

#### 6. `Sources/SwiftFFmpegCore/CLIOptions.swift` & `Sources/swift-ffmpeg/SwiftFFmpegCLI.swift` (Modify)
*   **Changes**:
    *   Add fields to `InputSpec`: `public var startNumber: Int?` (`-start_number`).
    *   Add fields to `TranscodeJob`: `public var videoQuality: Double?` (`-crf`/`-q:v`), `public var preset: String?` (`-preset`), `public var videoProfile: String?` (`-profile:v`), `public var videoLevel: String?` (`-level`), `public var shortest: Bool = false` (`-shortest`), `public var hlsSegmentType: String = "mpegts"` (`-hls_segment_type`), `public var hlsListSize: Int?` (`-hls_list_size`), `public var fragmentedMP4: Bool = false` (from `-movflags frag_keyframe+empty_moov`), `public var colorSpace: VideoColorMatrix?` (`-colorspace` / `-color_primaries`).
    *   Eliminate silent flag swallows: wire `-crf`, `-q:v`, `-preset`, `-profile:v`, `-level`, `-shortest`, `-hls_segment_type`, `-hls_list_size`, `-start_number`, `-stream_loop`, `-c:s`; map `-pix_fmt_in` -> `pendingPixelFormat` (`InputSpec.pixelFormat`); accept `-strict -2` / `-strict experimental` / `-strict normal` cleanly and throw `FFmpegError.unsupportedOption` on unknown `-strict` or unsupported `-tune` / unknown `-movflags` tokens / extra positional output arguments / unknown `ffplay` flags.
    *   Update `CLICommand` subcommands: `.rgbaToBgra(threads: Int?, logLevel: LogLevel)`, `.remux(input: String, output: String, overwrite: Bool?, threads: Int?, logLevel: LogLevel)`, `.play(path: String, logLevel: LogLevel)`, enabling `-h`/`-y`/`-n`/`-threads`/`-v` on `rgba-to-bgra`, `remux`, and `play` with proper usage errors instead of falling back to `parseFFmpeg`'s `missingInput`.
    *   Fix `parseFFmpeg` scoping: collect input-scoped options into pending state consumed strictly by the next `-i`, and route options after the last `-i` strictly to output/global state (preserving input-side vs. output-side `-ss`/`-t` cleanly).
    *   Update `parseProbe` + `ProbeOptions`: add `showPackets: Bool`, `showFrames: Bool`, `countFrames: Bool`, `countPackets: Bool`, `readIntervals: String?`; recognize `-show_packets`, `-show_frames`, `-count_frames`, `-count_packets`, `-read_intervals`, `-formats`, `-codecs`; warn/fail (`invalidArguments`) on unsupported `-of` writer key/value sub-options (`=foo=bar` outside `noprint_wrappers`/`nw`/`nokey`/`nk`); and adjust default `showFormat`/`showStreams` logic when only `-show_packets`, `-show_frames`, or `-show_chapters` is specified.
    *   Update `SwiftFFmpegCLI.swift` and `Tests/SwiftFFmpegTests/SwiftFFmpegTests.swift` (`CLICommand` pattern matchers in `CLICapabilitiesTests` so `swift test` compiles cleanly at the end of Phase 1): use synchronous `@main static func main()` (avoiding `MainActor` and async executor init on `rgba-to-bgra` and introspection; bridge async commands via `DispatchSemaphore` + `Task` capturing `Result`), respect `LogLevel` via `DiagnosticContext`, prefix errors with `toolName`, and render mode-specific `-h` help text (`swift-ffmpeg`, `ffprobe`, `ffplay`).

---

### Phase 2: Streaming Pipe Spooler, Matroska/WebM & MPEG-TS/HLS

#### 1. `Sources/SwiftFFmpegCore/PipeInputSpooler.swift` (Modify)
*   **Changes**:
    *   Expose `public static func sniffExtension(header: Data) -> String?` distinguishing `RIFF` (`WAVE` -> `"wav"`, `WEBP` -> `"webp"`, `AVI ` -> `"avi"`), `JPEG` (`FF D8 FF`), `BMP` (`42 4D`), `Netpbm` (`P5`/`P6`/`P7`), `CAF` (`caff`), `MP3` (`ID3` or `FF FB`/`FF F3`/`FF F2`), `FLAC`, `AIFF`, `MKV`, `GIF`, `PNG`, `MP4`, and 188B/192B `TS` sync.
    *   Modify `spoolStandardInput` to read initial bytes until `>= 64` bytes or EOF, determine extension via `formatHint` (normalized through `Capabilities.normalizeFormatAlias`) or `sniffExtension`, open output `FileDescriptor`, and stream remaining 64 KiB chunks directly to disk without holding the full stream in RAM.

#### 2. `Sources/SwiftFFmpegCore/MatroskaContainer.swift` (Modify)
*   **Changes**:
    *   Guard every EBML element size with `guard let bounded = Int(exactly: elemSize), bounded <= limit - bodyStart else { break }` against malformed huge VINTs.
    *   Decode Xiph (`1`), fixed-size (`2`), and EBML (`3`) lacing inside `parseSimpleBlock`/`BlockGroup` (`0xA0`/`0xA1`/`0xA3`), assigning `BlockDuration` (`0x9B`) to extracted subtitle cues and monotonic frame PTS spacing to laced audio frames.
    *   In `probe`: scan `Clusters` only when `includePackets == true`, or inspect only the first Cluster and last 64 KiB for duration estimation if `Info.Duration` is absent; infer pixel/sample format from `CodecID` rather than hardcoding `"yuv420p"` / `"fltp"`; fix redundant `.docType == "webm"` ternary at line 132.
    *   Add RFC 7845 `OpusHead` synthesis for `kAudioFormatOpus` `CodecPrivate` (and inverse magic-cookie wrapper for CoreAudio `kAudioFormatOpus` in `makeAudioFormatDescription`), encode `job.metadata` into EBML `Tags` (`0x1254C367`), set `docType = outExt == "webm" ? "webm" : "matroska"`, validate WebM codecs (accepting `A_OPUS`/`A_VORBIS` audio and `V_VP8`/`V_VP9`/`V_AV1` video; rejecting H.264/HEVC into `.webm` or non-AVC/HEVC decode into `makeVideoFormatDescription` with `FFmpegError.unsupportedCodec`), honor `startTimeSeconds`/`durationSeconds`/`toTimeSeconds` via `RemuxPipeline.resolveTimeRange`, enforce `OutputStaging`, check `AssetReaderGuard.verifyCompleted` in `muxFromAsset`, and implement monotonic DTS reconstruction (`ptsSorted` ascending; reorder delay `shift = max(0, max_i(ptsSorted[i] - pkt[i].ptsMillis))`; `pts = pkt[i].ptsMillis + shift`; `dts = ptsSorted[i]`; duration from adjacent `ptsSorted` deltas) for B-frame streams in `remuxToAVFoundation`.
    *   Implement streaming cluster muxing in `muxFromAsset`: maintain one lookahead packet per track in a sequential async pull loop (picking the earliest-PTS track cleanly without `TaskGroup` / `@unchecked Sendable`), write Clusters incrementally to `FileDescriptor` every ~2s, and backpatch `Segment` size on seekable files (`lseek` + `write`) or write `0x01FFFFFFFFFFFFFF` on non-seekable descriptors.
    *   Route all input URLs via `RemuxPipeline.makeAssetURL(from:)`.

#### 3. `Sources/SwiftFFmpegCore/MpegTSContainer.swift` (Modify)
*   **Changes**:
    *   Fix `probe`: check `secStart + 12 <= offset + packetSize` before accessing bytes `10..11`, support 192-byte BDAV `.m2ts` stride (`offset + 4`), extract first H.264/HEVC Annex-B parameter sets + ADTS header to populate `width`, `height`, `sample_rate`, and `channels` using CoreMedia `CMVideoFormatDescriptionCreateFromH264ParameterSets` / `HEVCParameterSets` + `CMVideoFormatDescriptionGetDimensions`.
    *   Implement MPEG-TS demuxing (`demux(url:)` + `remuxToAVFoundation(job:)`): assemble PAT/PMT + PES packets -> Annex-B NALUs converted to AVCC/HVCC `CMVideoFormatDescription` via CoreMedia + ADTS frames -> AAC `CMAudioFormatDescription`, writing a staged `.mov` or feeding `TranscodePipeline` seamlessly (so `mpegts` `canDemux: true` works end-to-end).
    *   Fix `muxFromAsset` / TS muxer: support H.264 (`0x1B`), HEVC (`0x24`, extracting VPS/SPS/PPS via `CMVideoFormatDescriptionGetHEVCParameterSetAtIndex`), AAC ADTS (`0x0F`), AC3 (`0x81`), EAC3 (`0x87`), and MP3 (`0x03`/`0x04`); read dynamic `nalUnitHeaderLengthOut`; inject H.264/HEVC parameter sets on **every** IDR keyframe (`isSync`); pull/interleave packets in monotonic PTS order; stream directly to `FileDescriptor` (supporting `pipe:1`); verify `AssetReaderGuard.verifyCompleted`; and migrate overwrite checks to `OutputStaging`.
    *   Rewrite `muxHLS`: perform **single-pass** streaming segmentation aligned to video IDR keyframes around `job.hlsSegmentSeconds` (respecting `job.hlsListSize` sliding playlist entries when non-nil), and add `-hls_segment_type fmp4` via `AVAssetWriter(contentType: .mpeg4Movie)` with `outputFileTypeProfile = .mpeg4AppleHLS`, `initialSegmentStartTime = .zero`, `preferredOutputSegmentInterval`, `#EXT-X-VERSION:7`, and a `Mutex`-synchronized `Sendable` `AVAssetWriterDelegate` emitting `init.mp4` + `\(stem)0.m4s` + `#EXT-X-MAP:URI="init.mp4"`.

---

### Phase 3: Expression Evaluator, Video/Alpha & Audio DSP Accuracy

#### 1. `Sources/SwiftFFmpegCore/FilterExpression.swift` (Create)
*   **Changes**:
    *   `FilterGraphTokenizer`: balanced `;`, `,`, and `:`/`parseKeyValues` splitting honoring single/double quotes, `\ ` escapes, and nested `(...)` / `[...]`; replace private duplicates in `VideoFilterGraph`, `AudioDSP`, `FilterComplex`, and `LavfiSource`.
    *   `FilterExprEvaluator`: recursive-descent compiler/evaluator supporting `+ - * / ^`, parentheses, `if(cond, t, f)` / 2-arg `if(cond, t)`, `min`, `max`, `clip`, `between`, `gt`, `lt`, `gte`, `lte`, `eq`, `sin`, `cos`, `abs`, `floor`, `ceil`, `round`, `trunc`, `mod`, `isnan`, both lowercase and uppercase variables (`iw`, `ih`, `in_w`, `in_h`, `ow`, `oh`, `out_w`, `out_h`, `w`, `h`, `main_w`, `main_h`, `overlay_w`, `overlay_h`, `W`, `H`, `t`, `n`, `pts`, `PTS`, `startpts`, `STARTPTS`, `tb`, `pi`, `PI`), with recursion depth cap `64` and AST node cap `256`.

#### 2. `Sources/SwiftFFmpegCore/VideoFilterGraph.swift`, `LavfiSource.swift`, `ImageFormatPipeline.swift` (Modify)
*   **Changes**:
    *   Parse `VideoFilter` arguments (`scale`, `crop`, `pad`, `rotate`, `drawbox`, `setpts`) via `FilterGraphTokenizer` & `FilterExprEvaluator`; evaluate geometry cleanly at stream binding (`outputDimensions(for:)`) and fail fast if output frame geometry tries to change dynamically mid-stream; fix `drawbox` `t=fill` in key=value mode; fix `unsharp=5:5:0.8` positional parameter parsing + weight clamping; fix `format=pix_fmts=...` to perform real `vImage` / `RawPixelPipeline` pixel format collapse (`gray`, `yuv420p`, `nv12`, `rgb24`, etc., setting `isIdentity = false` for `.format`, `.fps`, `.setpts`); implement exact `VideoFilter.fps` frame drop & duplication; add `colorchannelmixer`, `sepia`, and `eq` `gamma` via 256-entry `vImageTableLookUp_ARGB8888`.
    *   Standardize straight BGRA8888 alpha: update `ImageFormatPipeline.decodeImageFramesBGRA` to unpremultiply premultiplied `CGImage` sources via `vImageUnpremultiplyData_RGBA8888` when `.premultipliedFirst` was used; wrap spatial kernels (`scale`, `rotate`, `gblur`, `boxblur`) in premultiply/unpremultiply when non-opaque alpha exists.
    *   Implement distinct `testsrc2` and `smptebars` renderers in `LavfiSource.swift` (updating switches in `LavfiSource`, `FilterComplex`, `TranscodePipeline`).
    *   In `ImageFormatPipeline`: support `-start_number` (`InputSpec.startNumber`) and sequence numbers `> 9999`, honor `maxVideoFrames` and sequence output paths (`frame_%03d.png`) for all frames, use `OutputStaging`, and resolve URLs via `RemuxPipeline.makeAssetURL`.

#### 3. `Sources/SwiftFFmpegCore/AudioDSP.swift` & `Sources/SwiftFFmpegCore/AudioPipeline.swift` (Modify)
*   **Changes**:
    *   Replace stderr writes in `AudioDSPProcessor` with `DiagnosticContext.emit`; add `flush() -> [Float]` so `timeStretchOLAP` drains residual buffered audio cleanly through downstream filter stages at EOS; auto-cascade `atempo` factors outside `0.5...2.0` cleanly.
    *   Add `AudioFilter` filters using `vDSP.Biquad` & `vDSP`: `lowshelf`, `highshelf`, `allpass`, `bandreject`/`notch`, `bass`, `treble`, `acompressor`, `alimiter`, and `volumedetect`.
    *   Add `s8`, `s24be`, `s32be`, `f32be`, `f64be`, `f64le` handling in `AudioSampleFormat` (`AudioPipeline.swift`) and wire `pcm_f64le`, `pcm_s24be`, `pcm_s32be`, `pcm_f32be`, `pcm_f64be`, `pcm_s8`, `pcm_mulaw`, `pcm_alaw`, `aac_he` in `resolveAudioCodecID` & `audioOutputSettings`.
    *   Fix `AudioPipeline` `maxAudioFrames` to count exact PCM frames rather than chunks/packets; snap Opus target sample rates to nearest supported rate (`8000/12000/16000/24000/48000`) *before* `AVAssetReaderTrackOutput` decode settings; resample `lavfi` sources via `AVAudioConverter` whenever `-ar`/`-ac` differs from source spec; enforce `OutputStaging` and `AssetReaderGuard.verifyCompleted`.

---

### Phase 4: Unified Execution, `-filter_complex` DAG, Encoding Flags & `MediaProbe` Parity

#### 1. `Sources/SwiftFFmpegCore/FilterComplex.swift` (Modify)
*   **Changes**:
    *   Parse `;`-separated `FilterComplexGraph` stages mapping `[0:v]`, `[1:a]`, and named intermediate pads across `VideoFilter`, `AudioFilter`, `overlay`, `hstack`, `vstack`, `concat`, and `amix`.
    *   Use clipped ROIs with `vImagePremultiplyData_RGBA8888` -> `vImagePremultipliedAlphaBlend_RGBA8888` -> `vImageUnpremultiplyData_RGBA8888` for straight BGRA8888 `overlay` (handling negative/overflow `x`/`y` and per-frame `FilterExprEvaluator` `t`/`enable` expressions).
    *   Normalize all `job.inputs` upfront (spooling `pipe:0` and staging `.mkv`/`.webm`/`.ts`/`.m2ts` inputs to temp `.mov`) via a shared `InputNormalization` helper so `-filter_complex` handles MKV/TS/pipe/lavfi/image2/MP4 uniformly.
    *   Stream frame/audio pull execution with bounded max 8-frame per-edge lookahead window (pulling earliest-PTS branch first, applying `InputSpec.startTimeSeconds`/`durationSeconds`/`streamLoop`, supporting `concat=n=...:v=1:a=1`, `amix duration=...`, and `-shortest`), writing filtered A+V tracks via shared `MediaWriterConfig` (`AVAssetWriter` `.mp4`/`.mov` or staged `.mov` piped into `MatroskaContainer` / `MpegTSContainer` / `muxHLS`) and `OutputStaging`.

#### 2. `Sources/SwiftFFmpegCore/TranscodePipeline.swift`, `RemuxPipeline.swift`, `SubtitlePipeline.swift`, `CaptureAndPlayback.swift` (Modify)
*   **Changes**:
    *   Add a shared upfront input-normalization boundary in `TranscodePipeline` (and reuse in `FilterComplex` / `AudioPipeline`): spool non-rawvideo `pipe:0` inputs once, normalize format aliases via `Capabilities.normalizeFormatAlias`, and stage `.mkv`/`.webm`/`.ts`/`.m2ts` inputs to temp `.mov` before non-remux/non-subtitle dispatch (`FilterComplex`, `AudioPipeline`, `decodeContainerToRawVideo`, `exportImages`, `runNullSink`, `transcodeContainer`). Reject H.264/HEVC re-encoding directly into `.webm` before encode starts. Route `.mkv`/`.ts`/`.m3u8` transcodes with active `-vf`/`-af`/`-c:v`/`-c:a` flags cleanly through decode -> filter -> encode -> mux, and separate temporal-only (`fps`/`setpts`/codec re-encode) paths to keep `420v` (`nv12`) zero-copy when zero pixel filters are active.
    *   Wire `prores_lt` (`.proRes422LT`), `prores_hq` (`.proRes422HQ`), `prores_proxy` (`.proRes422Proxy`), and `prores4444` (`.proRes4444`) in `resolveAVVideoCodecType` / `MediaWriterConfig`.
    *   Replace `applyAudioDSPInPlace` with non-destructive `transcodeAudioSampleBuffers` (storing `formatDescription`, `sampleRate`, `channels` on `.audioTranscode` jobs) creating newly sized `CMReadySampleBuffer`s (`processedSamples.count / channels`) with monotonic recomputed PTS plus EOS `dsp.flush()`; fix `writeFloatAudioContainer` to compute `actualFrames = chunk.count / channels` and resample mismatched `lavfi` `-ar`/`-ac` inputs.
    *   Wire deterministic encoding & multi-input mappings in `MediaWriterConfig` / `TranscodePipeline`:
        *   `-crf` (`0...51`, clamped): `AVVideoQualityKey = max(0.05, min(1.0, 1.0 - (crf / 51.0)))`; `-q:v` (`1...31`, clamped): `AVVideoQualityKey = max(0.05, min(1.0, 1.0 - ((qv - 1.0) / 30.0)))`.
        *   `-profile:v` + `-level` -> explicit mapping table (`baseline`/`main`/`high` + `3.0`..`5.2` -> `AVVideoProfileLevelH264*`; HEVC `main`/`main10` -> `kVTProfileLevel_HEVC_Main_AutoLevel` / `Main10_AutoLevel`).
        *   `-preset` -> `ultrafast`/`superfast`/`veryfast`/`faster`/`fast` set `kVTCompressionPropertyKey_RealTime = true` & `AVVideoAllowFrameReorderingKey = false`; `medium`/`slow`/`slower`/`veryslow` set `RealTime = false` & `AllowFrameReorderingKey = true`.
        *   `-shortest` (cancel/stop remaining track writers once shortest track finishes), `-movflags frag_keyframe+empty_moov` (`AVAssetWriter` with `movieFragmentInterval`, keeping `shouldOptimizeForNetworkUse = false`), `InputSpec.streamLoop`, multi-input `TranscodePipeline.transcodeContainer` opening `AVURLAsset` + `AVAssetReader` per referenced `inputs[N]` with `RemuxPipeline.matchTracks` resolving `[N:type:idx]`, `-c:s` subtitle muxing (`tx3g`/`srt`/`ass`), `OutputStaging`, `AssetReaderGuard`, and `RemuxPipeline.makeAssetURL` across `SubtitlePipeline`, `ImageFormatPipeline`, and `MatroskaContainer`.

#### 3. `Sources/SwiftFFmpegCore/MediaProbe.swift` (Modify)
*   **Changes**:
    *   Fall back to `PipeInputSpooler.sniffExtension` for extensionless local files when container extension is absent.
    *   Add `MediaProbe.Packet` (`codec_type`, `stream_index`, `pts`, `pts_time`, `dts`, `dts_time`, `duration`, `duration_time`, `size`, `pos`, `flags`), `MediaProbe.Frame` (`media_type`, `stream_index`, `key_frame`, `pts`, `pts_time`, `pkt_dts`, `pkt_dts_time`, `duration`, `duration_time`, `width`, `height`, `pix_fmt`, `nb_samples`, `sample_fmt`), top-level `packets: [Packet]?` & `frames: [Frame]?`, and `Stream.nb_read_frames` / `Stream.nb_read_packets`.
    *   Add `-read_intervals` parsing (`%+dur`, `start%end`) applying `reader.timeRange` for `inspectPackets` / `inspectFrames`, unify JSON and text (`default`, `compact`, `csv`) `-show_entries` projection across `format`, `stream`, `chapter`, `packet`, `frame`, and `tags`, and fix `inferSampleFormat` to emit `"s24"` / `"s32"` / `"flt"` / `"dbl"`.

---

### Phase 5: Split Verification Suites, Subprocess CLI Parity & Drift Audit

#### 1. `Tests/SwiftFFmpegTests/` (Modify & Organize)
*   **Changes**: Promote `TestFixtures` to `internal` (`Tests/SwiftFFmpegTests/TestFixtures.swift`) resolving the compiled CLI binary dynamically beside the test bundle, require external `ffmpeg`/`ffprobe` (`#require(TestFixtures.findFFmpeg())`) for differential parity tests (failing loudly if missing rather than silent skips), keep sandbox-only VideoToolbox XPC isolation tightly around hardware H.264/HEVC encode/decode assertions only, and organize tests across:
    *   `ExpressionAndCLITests.swift` (expression syntax, multi-input scoping, `-start_number`, `-n`/`-y`, alias formats, unsupported option rejections)
    *   `ContainerAndStreamingTests.swift` (RIFF WEBP/WAV/AVI sniffing, streaming `PipeInputSpooler`, MKV lacing/WebM/`OpusHead`/B-frames, TS demux/mux/HEVC/M2TS/single-pass HLS + fMP4 HLS)
    *   `FilterAndDSPTests.swift` (`unsharp=5:5:0.8`, `.format`, straight-alpha `overlay` without dark halos, `testsrc2`/`smptebars`, `atempo` container re-timing + flush, `lowshelf`/`acompressor`/`volumedetect`, `;`-chained `-filter_complex` A+V output)
    *   `CLIParityAndProbeTests.swift` (subprocess CLI exit codes, `ffprobe` `-show_packets`/`-show_frames`/`-read_intervals` parity vs reference `ffprobe`, unified text/JSON projections).

### Verification Plan

*   **Compilation**: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-cache swift build -c release --disable-sandbox` (zero errors/warnings).
*   **Test Suite**: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-cache swift test --disable-sandbox` (100% pass across all new and existing unit, integration, subprocess CLI, and differential `ffmpeg`/`ffprobe` parity tests; only sandbox XPC VideoToolbox calls marked `withKnownIssue`).
*   **Linkage & Benchmarks**: Verify `otool -L .build/release/swift-ffmpeg` shows zero `libav*`/`libswscale`/`libswresample` linkage; run `Benchmarks/rgba.py` and `Benchmarks/release_check.py` (noting `release_check.py`'s hardcoded `RELEASE BLOCKED` full-parity/10x gate).
*   **EGM Drift Verification**: Write `docs/designs/2026-12-16_DRIFT_REPORT.md` reconciling every file, symbol, and capability in `docs/designs/ffmpeg-swift-port.md` against the implemented source code and `README.md`.

--------------------------------------------------------------------------------

*Drafted with EGM*
