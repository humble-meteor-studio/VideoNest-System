#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && -f "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
ff=${1:A}
core=${2:A}
results=${3:A}
tests=${0:A:h}
mkdir -p "$results"
scratch=$(mktemp -d /private/tmp/vn-speed-check.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home profile tmp
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home VIDEONEST_REGRESSION_DIR=$scratch/profile TMPDIR=$scratch/tmp/ NSUnbufferedIO=YES
shasum -a 256 "$core/libPlayerCore.dylib" "$tests"/SpeedRamp56.{swift,sh} > "$results/checks.sha256"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/SpeedRamp56.swift" -o probe
# Binary video frame IDs and quarter-second audio pulses form independent clocks.
"$ff" -nostdin -loglevel error -n -f lavfi \
    -i "nullsrc=s=384x192:r=25:d=2,geq=lum='16+219*gt(bitand(N+1,pow(2,floor(X/32))),0)':cb=128:cr=128" \
    -f lavfi -i "aevalsrc='0.5*lt(mod(n,12000),384)':s=48000:d=2" \
    -c:v libx264 -threads 2 -g 24 -pix_fmt yuv420p -bf 2 -ac 2 -c:a pcm_s16le clock.mov
shasum -a 256 clock.mov > before.sha256
./probe 2>&1 | tee "$results/checks.log"
shasum -a 256 -c before.sha256
python3 - "$ff" <<'PY' | tee -a "$results/checks.log"
import array, math, subprocess, sys
def decode(name, *args):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error", "-i", name+".mov", *args, "-"])
for name in ("J-cut", "L-cut"):
    data = decode(name, "-an", "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo")
    assert len(data) == 50*384*192
    for i in range(50):
        bits = sum((data[(192*i+96)*384+16+32*j] > 128) << j for j in range(12))
        target = 0 if i == (0 if name == "J-cut" else 49) else i+1
        assert bits == target, (name,i,bits,target)
    sound = array.array("f", decode(name, "-vn", "-ac", "1", "-ar", "48000", "-f", "f32le"))
    edges = [i for i in range(1,len(sound)) if sound[i-1] <= .15 < sound[i] and i > 100]
    assert len(sound)==96000 and edges==list(range(12000,96000,12000)), (name,edges)
    print("PASS",name,"49 original picture IDs, 1 empty frame and all 7 sound markers at exact sample positions")
for name, lo, mid, hi, turn in (("peak", .4, 1.6, .4, .37), ("dip", 1.6, .4, 1.6, .63),
                               ("custom", .05, 1.95, .8, .29), ("linear", .5, 1., 1.5, .5)):
    def area(t):
        a,b = min(turn,t), max(0,t-turn)
        return a*lo+a*a*(mid-lo)/(2*turn) + b*mid+b*b*(hi-mid)/(2*(1-turn))
    total = area(1)
    data = decode(name, "-an", "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo")
    assert len(data) == 50*384*192
    if name == "peak":
        queued = decode("after", "-an", "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo")
        assert len(queued)==len(data)
        assert [x>128 for x in queued[16::32]]==[x>128 for x in data[16::32]]
    preview = list(map(int, open(name + ".preview").read().split()))
    assert len(preview) == 50
    for i,visible in enumerate(preview):
        bits = sum((data[(192*i+96)*384+16+32*j] > 128) << j for j in range(12))
        target = 50*area(i/50)/total
        assert bits == visible and target - 1e-6 <= bits <= target + 1 + 1e-6, (name,i,visible,bits,target)
    sound = array.array("f", decode(name, "-vn", "-ac", "1", "-ar", "48000", "-f", "f32le"))
    assert len(sound) == 96000, len(sound)
    edges = [i for i in range(1,len(sound)) if sound[i-1] <= .15 < sound[i] and i > 100]
    assert len(edges) == 7, (name,edges)
    errors = []
    for j,sample in enumerate(edges,1):
        a,b = 0.,1.
        for _ in range(48):
            t = (a+b)/2
            if area(t) < total*j/8: a=t
            else: b=t
        errors.append(abs(sample-t*96000))
    assert max(errors) < 3, (name,edges,errors)
    print("PASS",name,"50 preview/export frames and 7 pulse edges, max error %.3f samples at 48 kHz" % max(errors))
PY
