#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Pass the path to a test FFmpeg with libx264 and libx265."; exit 2; }
tests=${0:A:h}
root=${VN_PRECISION_BASE:-${tests:h}}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-precision.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
# Twelve black/white squares encode each frame number. Boost the pitch-specific
# audio carrier for 10 ms in each frame adjacent to a whole-second cut.
for fps in 25 60 24; do
    "$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=192x96:r=$fps:d=60,geq=lum='16+219*gt(bitand(N,pow(2,floor(X/16))),0)':cb=128:cr=128" \
      -f lavfi -i "sine=f=330:r=48000:d=30[a];sine=f=880:r=48000:d=30[b];[a][b]concat=n=2:v=0:a=1,aeval='val(0)*(1+2*lt(mod(t+0.98,1),0.01)+2*lt(mod(t+0.02,1),0.01))':c=mono" -c:v libx264 -threads 2 -g "$fps" -bf 0 -c:a aac "Sample$fps.mp4"
done
"$ff" -nostdin -loglevel error -n -i Sample60.mp4 \
    -f lavfi -i "sine=f=880:r=48000:d=5,aeval='val(0)*(1+2*lt(mod(t+0.98,1),0.01)+2*lt(mod(t+0.02,1),0.01))':c=mono" \
    -map 0:v -map 1:a -t 5 -vf "select='lt(mod(n,4),2)+between(n,178,179)'" -fps_mode vfr -c:v libx264 -bf 0 -c:a aac VFR.mp4
"$ff" -nostdin -loglevel error -n -i Sample25.mp4 -t 5 -vf transpose=clock -c:v libx264 -bf 0 -c:a copy Portrait.mp4
if [[ -z "${VN_PRECISION_BASE:-}" ]]; then
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x192:r=25:d=3" \
        -f lavfi -i "aevalsrc=sin(440*2*PI*t)|sin(660*2*PI*t)|sin(880*2*PI*t)|0|0|0:c=5.1:s=48000:d=3" \
        -c:v libx265 -pix_fmt yuv420p10le -tag:v hvc1 -color_primaries bt2020 -colorspace bt2020nc \
        -color_trc smpte2084 -x265-params "pools=1:frame-threads=1:log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc" -c:a aac HDR.mp4
fi
shasum -a 256 *.mp4 > before
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
defines=()
if [[ -n "${VN_PRECISION_BASE:-}" ]]; then defines=(-D BASELINE); fi
xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${defines[@]}" "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$tests/Precision.swift" -o check
./check
shasum -a 256 -c before
if [[ -n "${VN_PRECISION_BASE:-}" ]]; then exit 0; fi
python3 - "$ff" <<'PY'
import array, re, subprocess, sys
def decode(file, options):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-v", "error", "-i", file, *options, "-"])
def indices(file):
    raw = decode(file, ["-vf", "scale=12:1:flags=neighbor", "-fps_mode", "passthrough", "-enc_time_base", "1:600000", "-f", "rawvideo", "-pix_fmt", "gray"])
    return [sum((byte > 128) << i for i, byte in enumerate(raw[x:x+12])) for x in range(0, len(raw), 12)]
expected = list(range(250,500)) + list(range(1000,1250))
for file in ("Joined.mp4", "DirectJoined.mp4"):
    rows = indices(file)
    assert rows == expected, (file, len(rows), [(i,a,b) for i,(a,b) in enumerate(zip(expected,rows)) if a!=b][:6])
for file, number in (("Frame.mp4",600), ("Direct.mp4",600), ("Frame24.mp4",240), ("FrameVFR.mp4",1),
                     ("Round25.mp4",41), ("Round60.mp4",247)):
    frames = indices(file)
    assert frames == [number], (file, frames)
print("PASS independent decoding: all 500 joined frames in order via both input methods and 24, 60 and VFR frame IDs")
# Respect the MP4 edit list and skip_samples metadata for AAC priming, then
# align decoded PCM with playback time zero. No measured offset is subtracted.
def pulse_offsets(file, checks):
    pcm = array.array("h", decode(file, ["-af", "aresample=48000:async=1:first_pts=0", "-ac", "1", "-f", "s16le"]))
    offsets = []
    for start, freq in checks:
        sample = pcm[round(start*48000):round((start+.04)*48000)]
        count = sum(x < 0 <= y for x,y in zip(sample,sample[1:]))
        assert len(sample) >= 1880 and abs(count - freq*.04) < 3, (file, start, freq, count)
        onset = next(i for i,v in enumerate(sample) if abs(v)>8200)
        offsets.append(round((onset-960)/48,3))
    assert max(map(abs, offsets)) < 5 and max(offsets) - min(offsets) < 3, (file, offsets)
    return offsets
for file in ("Joined.mp4", "DirectJoined.mp4"):
    offsets = pulse_offsets(file, [(0,330),(9.96,330),(10,880),(19.96,880)])
    print("PASS", file, "330/880 Hz tones and pulse offsets (ms) at start, both sides of join and end", offsets)
rates = [(25,250,330), (60,2400,880), (24,288,330), (60,120,880)]
mixed = [(base+i, second + i/rate) for second,(rate,base,_) in enumerate(rates)
         for i in range(rate) if second != 3 or i%4 < 2 or i >= 58]
for file in ("MixedHigh.mp4", "MixedBalanced.mp4", "MixedCompact.mp4",
             "MutedHigh.mp4", "MutedBalanced.mp4", "MutedCompact.mp4"):
    rows = indices(file)
    assert rows == [i for i,_ in mixed], (file, len(rows), [(j,i,a) for j,((i,_),a) in enumerate(zip(mixed,rows)) if i!=a][:6])
    trace = subprocess.run([sys.argv[1], "-nostdin", "-hide_banner", "-i", file, "-an", "-vf", "showinfo",
                            "-fps_mode", "passthrough", "-enc_time_base", "1:600000", "-f", "null", "-"], capture_output=True, text=True, check=True).stderr
    pts = [float(t) for t in re.findall(r"pts_time:\s*([0-9.e+-]+)", trace)]
    assert len(pts) == len(mixed), (file, len(pts))
    errors = [abs(t-expected) for t,(_,expected) in zip(pts,mixed)]
    assert max(errors) < .002, (file, max(errors))
    offsets = []
    if file.startswith("Mixed"):
        offsets = pulse_offsets(file, [(t,freq) for i,(_,_,freq) in enumerate(rates) for t in (i,i+.96)])
    print("PASS", file, len(rows), "frame IDs, max PTS error (s)", max(errors), "pulse offsets (ms)", offsets)
frac = indices("Fractional.mp4")
assert frac == list(range(250,254)) + list(range(2400,2432)), frac
print("PASS fractional join frame IDs", len(frac))
for file in ("HDR.mp4", "Balanced.mp4", "Compact.mp4"):
    info = subprocess.run([sys.argv[1], "-nostdin", "-hide_banner", "-i", file], capture_output=True, text=True).stderr
    video = next(line for line in info.splitlines() if "Video:" in line)
    audio = next(line for line in info.splitlines() if "Audio:" in line)
    if file == "HDR.mp4":
        assert "smpte2084" in video and "yuv420p10" in video and "5.1" in audio, (video, audio)
    else:
        assert re.search(r"yuv420p\b", video) and "stereo" in audio, (video, audio)
    print("PASS", file, video.strip(), audio.strip())
PY
