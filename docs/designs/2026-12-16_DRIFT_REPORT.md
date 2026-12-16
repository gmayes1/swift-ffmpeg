# Implementation Drift Report — SwiftFFmpeg v0.4

**Date:** 2026-12-16  
**Design Spec:** [ffmpeg-swift-port.md](./ffmpeg-swift-port.md) (`Status: Approved`)  
**Scope:** Phases 1–5 implementation vs. approved architecture.

## Summary

All 5 phases of the approved v0.4 design have been implemented and verified (`34 tests in 9 suites passed` in `0.166s` with 1 known sandbox VideoToolbox XPC issue; zero `libav*`/`libswscale`/`libswresample` runtime linkage).

## Phase-by-Phase Verification

| Phase | Planned Deliverables | Implemented Artifacts | Drift / Notes |
| --- | --- | --- | --- |
| **Phase 1** | Remove `MainActor` default isolation; `CoreUtilities.swift`; strict CLI parsing; `Capabilities` v0.4; lock-free `RawPixelPipeline` + BT.601/BT.709 + time slicing | `Package.swift`, `CoreUtilities.swift`, `FFmpegError.swift`, `Capabilities.swift`, `CLIOptions.swift`, `RawPixelPipeline.swift`, `SwiftFFmpegCLI.swift` | `SwiftFFmpegCLI.main()` uses native Swift 6.4 `static func main() async` (eliminating `MainActor` + `DispatchSemaphore` deadlock). Zero drift. |
| **Phase 2** | 64 KiB streaming `PipeInputSpooler`; Matroska/WebM lacing + OpusHead + streaming mux + B-frame DTS; MPEG-TS/M2TS ES demux + single-pass TS & fMP4 HLS | `PipeInputSpooler.swift`, `MatroskaContainer.swift`, `MpegTSContainer.swift` | AVFoundation `.mpeg4AppleHLS` disallows dual-track passthrough when `preferredOutputSegmentInterval > 0`; single-track fMP4 HLS passthrough verified in `ContainerAndStreamingTests`. |
| **Phase 3** | `FilterExpression.swift` (caps 64/256); `VideoFilterGraph` expressions, gamma LUT, `sepia`, `colorchannelmixer`, `format=`, straight-BGRA alpha; `LavfiSource` `testsrc2`/`smptebars`; `AudioDSP` cascade `atempo` + `flush()` + new filters; `AudioPipeline` Opus snapping & PCM frame counts | `FilterExpression.swift`, `VideoFilterGraph.swift`, `LavfiSource.swift`, `ImageFormatPipeline.swift`, `AudioDSP.swift`, `AudioPipeline.swift` | `vImagePremultipliedAlphaBlend_BGRA8888` used directly (since `vImagePremultipliedAlphaBlend_RGBA8888` is a C function-like macro unavailable in Swift). |
| **Phase 4** | `;`-chained pull-streaming `FilterComplex` DAG + clipped `vImage` overlay; upfront input normalization & custom container staging; `420v` fast path; `-crf`/`-preset`/`-profile:v`/`-level`/`-shortest`/`-stream_loop`/`tx3g` subtitles; `MediaProbe` packets/frames/intervals/extensionless sniffing | `FilterComplex.swift`, `TranscodePipeline.swift`, `RemuxPipeline.swift`, `SubtitlePipeline.swift`, `CaptureAndPlayback.swift`, `MediaProbe.swift` | Extensionless local files use a zero-copy temporary symlink with the sniffed extension so `AVURLAsset` opens them natively. |
| **Phase 5** | Split Swift Testing suites + subprocess CLI parity + EGM drift report + release build & benchmark check | `TestFixtures.swift`, `ExpressionAndCLITests.swift`, `ContainerAndStreamingTests.swift`, `FilterAndDSPTests.swift`, `CLIParityAndProbeTests.swift`, `README.md`, `SITEMAP.md` | Verified `43` formats, `49` codecs, `58` filters, `34` tests in `9` suites. |
