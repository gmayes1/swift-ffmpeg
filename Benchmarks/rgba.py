"""Compare release CLI conversion with FFmpeg using complete raw 4K frames."""
import argparse
import random
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--swift-cli", default=".build/release/swift-ffmpeg")
parser.add_argument("--ffmpeg", default="ffmpeg")
parser.add_argument("--minimum-speedup", type=float, default=0.0)
args = parser.parse_args()

width, height, frames = 3840, 2160, 8
commands = {
    "Swift": [args.swift_cli, "rgba-to-bgra"],
    "FFmpeg": [
        args.ffmpeg, "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgba",
        "-s", f"{width}x{height}", "-i", "pipe:0", "-pix_fmt", "bgra",
        "-threads", "1", "-f", "rawvideo", "pipe:1",
    ],
}

with tempfile.TemporaryFile() as source:
    rng = random.Random(2026)
    for _ in range(frames):
        source.write(rng.randbytes(width * height * 4))

    with tempfile.TemporaryFile() as actual, tempfile.TemporaryFile() as reference:
        for command, output in zip(commands.values(), (actual, reference)):
            source.seek(0)
            subprocess.run(command, stdin=source, stdout=output, check=True)
            if output.tell() != width * height * frames * 4:
                raise SystemExit("Unexpected output size")
            output.seek(0)

        while chunk := actual.read(1 << 20):
            if chunk != reference.read(len(chunk)):
                raise SystemExit("Pixel mismatch")

    runs = {name: [] for name in commands}
    for index in range(10):
        order = list(commands) if index % 2 == 0 else list(reversed(commands))
        for name in order:
            source.seek(0)
            start = time.perf_counter()
            subprocess.run(commands[name], stdin=source, stdout=subprocess.DEVNULL, check=True)
            runs[name].append(time.perf_counter() - start)

    medians = {name: statistics.median(samples) for name, samples in runs.items()}
    for name, duration in medians.items():
        print(f"{name}: {duration * 1000:.1f} ms")
    speedup = medians["FFmpeg"] / medians["Swift"]
    print(f"Speedup: {speedup:.2f}x, byte-identical output", flush=True)
    if speedup < args.minimum_speedup:
        raise SystemExit(f"FAIL: speedup below {args.minimum_speedup:g}x")
