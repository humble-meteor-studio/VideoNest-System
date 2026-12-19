#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-media.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session inputs copies
# Only fixture generation and independent decoding use the developer's FFmpeg.
generate() { "$ff" -nostdin -loglevel error -n "$@"; }
fixture() {
    local name="$1"
    shift
    generate -f lavfi -i "color=red:s=192x128:r=25:d=4,drawbox=c=lime:t=fill:enable='gte(t,2)'" \
        -f lavfi -i sine=f=520:r=48000:d=4 -t 4 -ac 2 -g 25 -threads 2 "$@" "inputs/$name"
}
fixture native.mp4 -c:v libx264 -preset ultrafast -c:a aac
generate -i inputs/native.mp4 -c copy inputs/native.mov
generate -i inputs/native.mp4 -c copy inputs/native.m4v
fixture avc.mkv -c:v libx264 -preset ultrafast -c:a aac
fixture silent.mkv -c:v libx264 -preset ultrafast -an
fixture flac.mkv -c:v libx264 -preset ultrafast -c:a flac
fixture hevc.mkv -c:v libx265 -preset veryfast -x265-params 'log-level=error:pools=2' -c:a aac
fixture mjpeg.avi -c:v mjpeg -q:v 3 -c:a pcm_s16le
fixture avc.avi -c:v libx264 -profile:v baseline -preset ultrafast -c:a pcm_s16le
fixture mjpeg.asf -c:v mjpeg -q:v 3 -c:a pcm_s16le
fixture wma.asf -c:v mjpeg -q:v 3 -c:a wmav2
fixture windows.wmv -c:v wmv2 -c:a wmav2
fixture vp9.webm -c:v libvpx-vp9 -deadline realtime -cpu-used 5 -c:a libopus
fixture vp8.webm -c:v libvpx -deadline realtime -cpu-used 5 -c:a libopus
fixture vorbis.webm -c:v libvpx-vp9 -deadline realtime -cpu-used 5 -c:a libvorbis
generate -i inputs/flac.mkv -map 0:v -map 0:a -map 0:a -c:v copy -strict experimental \
    -c:a:0 dca -c:a:1 aac inputs/alternate-dts.mkv
printf '1\n00:00:00,000 --> 00:00:02,000\nOpening\n' > captions.srt
generate -i inputs/avc.mkv -i captions.srt -map 0:v -map 0:a -map 1:s -c copy inputs/captions.mkv
generate -i inputs/avc.mkv -c copy -attach captions.srt -metadata:s:t mimetype=text/plain inputs/attachment.mkv
shasum -a 256 inputs/* > before
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 6 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/EditMediaChecks.swift" -o check
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
./check
shasum -a 256 -c before
python3 - "$ff" <<'PY'
import array, pathlib, subprocess, sys
for file in sorted(pathlib.Path("copies").iterdir()):
    def decode(*args):
        return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error", "-i", str(file), *args, "-"])
    data = decode("-vf", "scale=8:8", "-fps_mode", "passthrough", "-pix_fmt", "rgb24", "-f", "rawvideo")
    assert abs(len(data) // 192 - 50) <= 1, (file, len(data))
    for sample, channel in [(data[:3],0), (data[-3:],1)]:
        assert sample[channel] > 170 and sum(sample) - sample[channel] < 100, (file, tuple(sample))
    if not file.name.startswith("silent."):
        audio = array.array("h", decode("-ac", "1", "-ar", "8000", "-f", "s16le"))
        for start in [800, 14000]:
            window = audio[start:start+800]
            frequency = 10 * sum(x < 0 <= y for x,y in zip(window, window[1:]))
            assert abs(frequency - 520) <= 20, (file, frequency)
    print("PASS independent decode", file.name)
PY
