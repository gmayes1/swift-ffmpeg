"""Run initial release checks. Passing them alone is insufficient for release."""
import argparse
from pathlib import Path
import re
import subprocess
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--swift-cli", default=".build/release/swift-ffmpeg")
parser.add_argument("--ffmpeg", default="ffmpeg")
parser.add_argument("--ffprobe", default="ffprobe")
args = parser.parse_args()

print("Runtime dependency check", flush=True)
libraries = subprocess.check_output(["otool", "-L", args.swift_cli], text=True)
linked = re.findall(r"^\s+\S*/lib(?:av\w+|swscale|swresample)\b[^\s]*", libraries, re.MULTILINE)
print("FAIL: " + ", ".join(linked) if linked else "PASS: no direct FFmpeg library links")

print("\nCLI entry point checks", flush=True)
for reference, flags in [
    (args.ffmpeg, ["-version"]),
    (args.ffmpeg, ["-formats"]),
    (args.ffmpeg, ["-codecs"]),
    (args.ffmpeg, ["-filters"]),
    (args.ffprobe, ["-version"]),
]:
    ref = subprocess.run([reference, *flags], capture_output=True, check=True)
    candidate = subprocess.run([args.swift_cli, *flags], capture_output=True)
    if candidate.returncode == 0 and candidate.stdout:
        print(f"CHECK REQUIRED: {reference} {' '.join(flags)} returned output, semantic parity unverified")
    else:
        print(f"FAIL: {reference} {' '.join(flags)} accepted by reference (exit {ref.returncode}), unsupported by Swift")

print("\nRaw pixel conversion", flush=True)
subprocess.run([
    sys.executable, str(Path(__file__).with_name("rgba.py")),
    "--swift-cli", args.swift_cli, "--ffmpeg", args.ffmpeg,
    "--minimum-speedup", "10",
])

raise SystemExit("\nRELEASE BLOCKED: full FFmpeg parity and suite-wide speedup are unverified.")
