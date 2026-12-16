# SwiftFFmpeg

A native Swift reimplementation project targeting FFmpeg compatibility. The
current release-mode executable provides lossless raw-pixel conversion using
Apple Accelerate, plus local media probing and passthrough remuxing using
AVFoundation. It also streams raw PCM from supported audio files using
AVFAudio. The executable runs without FFmpeg. The benchmark invokes FFmpeg as an independent reference.

## Build and run

```sh
swift build -c release
.build/release/swift-ffmpeg rgba-to-bgra < input.rgba > output.bgra
.build/release/swift-ffmpeg probe input.mp4
.build/release/swift-ffmpeg remux input.mp4 output.mov
.build/release/swift-ffmpeg -i source.wav -map 0:a:0 -f s16le pipe:1 > samples.pcm
python3 Benchmarks/rgba.py
```

The input is a byte stream of interleaved, eight-bit RGBA pixels. The converter
swaps red and blue, preserves green and alpha exactly, and accepts any number
of complete pixels. It reports an error if the stream ends mid-pixel. It
allocates two 1 MiB buffers regardless of input size.

The probe emits JSON with file size and duration, track IDs and types, video
dimensions, and audio sample rates and channel counts when available. The
optional `media_subtype` is the Core Media format identifier, which may differ
from the codec tag stored in the container. The probe covers local files that
AVFoundation can open and its JSON schema is still a subset.

The remux command supports AVFoundation passthrough combinations with MOV,
MP4, and M4A output. It stages the export next to the destination and publishes
it only when export succeeds. An existing destination is preserved.

For a four-second 720p H.264/AAC MP4 fixture, MOV and MP4 output matched
the input packet payloads in per-stream order (120 video and 189 audio
packets, compared using SHA-256). For MOV output, median CLI time over
eight runs was 28.5 ms with Swift and 23.4 ms with FFmpeg 9.1
(`-map 0 -c copy`). Container metadata and timestamp parity remain
unverified. Those timings predate the track-inventory check, which rejects
exports that alter the track counts or media types. A separate AAC-only
fixture produced an M4A with identical packet payloads.

Run `python3 Benchmarks/release_check.py` to check direct runtime linkage,
sample CLI entry points, and the 10× threshold for raw pixel conversion.
The check exits unsuccessfully while suite-wide parity remains unverified.
[FFmpeg FATE](https://ffmpeg.org/fate.html) provides downstream regression
fixtures for expanding coverage.

The audio command uses a reusable AVAudioPCMBuffer to stream interleaved,
signed 16-bit little-endian PCM without resampling. The tested inputs are
16-bit PCM WAV and AIFF files. Their output matched FFmpeg byte for byte.
Median speedups were 4.04× for an eight-second 44.1 kHz mono WAV, 5.23× for a
48 kHz stereo WAV, and 3.29× for a 48 kHz stereo AIFF. The current decoder path
rejected the tested AAC, ALAC, FLAC, and PCM MOV inputs.

## Compatibility and performance

The full project scope includes the FFmpeg command-line tools, codecs, file
formats, filters, streaming protocols, device I/O, scaling and resampling.
The current commands cover a subset. The remux operation also accepts the
exact FFmpeg-style argument sequence `-i input -map 0 -c copy output`.

The benchmark checks exact output bytes, then measures median end-to-end CLI
wall time over ten runs per implementation with eight 4K frames. It includes
process startup and routing output to the null device. The FFmpeg command
uses a single output thread for rawvideo encoding. This benchmark measures
one operation on the host machine. The 10× project goal needs representative
workloads and matching output quality before it can be evaluated across the
suite.

On the development Mac, FFmpeg 9.1 took 48.3 ms and Swift took 21.5 ms in
one benchmark run, a 2.25× speedup. The output matched byte for byte.
