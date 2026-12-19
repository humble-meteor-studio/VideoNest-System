#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/Projects80.sh CORE71 CORE80 FFMPEG FFPROBE NEW_OUTPUT
set -euo pipefail
umask 077
[[ $# == 5 && -d "$1" && -d "$2" && -x "$3" && -x "$4" && ! -e "$5" ]] || exit 2
tests=$0:A:h
out=$5:A
ff=$3:A
probe=$4:A
legacy=$1:A
core=$2:A
mkdir -p "$out/projects80-fixtures"
scratch=$(mktemp -d /private/tmp/vn-projects80.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/projects80-fixtures"
cd "$scratch/projects80-fixtures"
mkdir home tmp profile A B
export HOME=$PWD/home CFFIXED_USER_HOME=$PWD/home TMPDIR=$PWD/tmp/ VIDEONEST_REGRESSION_DIR=$PWD/profile
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules")
src=$core/Sources/VideoNest
if [[ ! -d "$src" ]]; then src=$core:h/Sources/VideoNest; fi
grep -n 'model.reviewExport()' "$src"/{SequenceWorkspace,StudioDesk}.swift | tee "$out/routes.log"
grep -q 'Button("Export… .*model.reviewExport()' "$src/SequenceWorkspace.swift"
grep -q 'Button { model.reviewExport() }' "$src/SequenceWorkspace.swift"
grep -q 'Button { model.reviewExport() }' "$src/StudioDesk.swift"
shasum -a 256 "$legacy/libPlayerCore.dylib" "$core/libPlayerCore.dylib" "$tests"/Projects80.{sh,swift} > "$out/inputs.sha256"
xcrun swiftc "$flags[@]" -D LEGACY -I "$legacy" -L "$legacy" -lPlayerCore "$tests/Projects80.swift" -o "$out/legacy"
xcrun swiftc "$flags[@]" -I "$core" -L "$core" -lPlayerCore "$tests/Projects80.swift" -o "$out/current"
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x180:r=25:d=0.6,drawtext=fontfile=/System/Library/Fonts/Monaco.ttf:text='A %{n}':fontcolor=white:fontsize=32:x=32:y=20:box=1:boxcolor=black" \
     -f lavfi -i "aevalsrc=if(lt(mod(n\,13440)\,96)\,0.65\,0):s=48000:d=0.6" -ac 2 -c:a pcm_s16le \
     -c:v libx264 -preset ultrafast -threads 2 -g 5 -bf 0 A/Scene.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=180x320:r=30:d=1 -c:v libx264 -threads 2 B/Scene.mov
shasum -a 256 A/Scene.mov B/Scene.mov > "$out/originals.sha256"
"$out/legacy" seed
shasum -a 256 Legacy.vnedit >> "$out/originals.sha256"
"$out/current"
"$out/legacy" check
shasum -a 256 -c "$out/originals.sha256"
for file in Toolbar.mov Command-E.mov Podcast.mp4; do
    "$probe" -v error -show_streams -show_format -of json "$file" > "$out/$file.json"
    "$ff" -v error -xerror -i "$file" -map 0:v:0 -f framemd5 "$out/$file.framemd5"
    "$ff" -v error -xerror -i "$file" -map 0:a:0 -ac 1 -ar 48000 -f f32le "$out/$file.f32"
done
cp *.png *.mov *.mp4 "$out/projects80-fixtures/"
# ProRes is lossy. Compare every decoded frame numerically and retain hashes.
"$ff" -loglevel error -i Toolbar.mov -i Command-E.mov -lavfi "psnr=stats_file=$out/psnr.txt" -f null -
if cmp -s "$out/Toolbar.mov.framemd5" "$out/Command-E.mov.framemd5"; then
    echo "Frame digests identical"
else
    echo "Frame digests differ. See per-frame PSNR."
fi
cmp "$out/Toolbar.mov.f32" "$out/Command-E.mov.f32"
cd "$out"
python3 - <<'PY'
import array, json, re
psnr = [float(re.search(r"psnr_avg:([^ ]+)", line)[1]) for line in open("psnr.txt")]
print("ProRes frame PSNR (dB)", psnr, "minimum", min(psnr))
assert len(psnr)==15 and min(psnr)>60
for file in ["Toolbar.mov", "Command-E.mov", "Podcast.mp4"]:
    data = json.load(open(file+".json"))
    v, a = [next(x for x in data["streams"] if x["codec_type"] == kind) for kind in ("video", "audio")]
    audio = array.array('f', open(file+".f32", "rb").read())
    print(file, data["format"]["format_name"], v["codec_name"], v["profile"], v["width"], v["height"], v["pix_fmt"], v["r_frame_rate"], v.get("color_space"), v.get("color_primaries"), v.get("color_transfer"), v["start_time"], v["duration"], a["codec_name"], a["channels"], a["sample_rate"], len(audio))
    assert all(v.get(key)=="bt709" for key in ["color_space","color_primaries","color_transfer"])
    assert v["r_frame_rate"]=="25/1" and int(v["nb_frames"])==15 and float(v["start_time"])==0 and float(v["duration"])==0.6
    assert a["channels"]==2 and a["sample_rate"]=="48000"
    if file.endswith("mov"):
        assert v["codec_name"]=="prores" and v["pix_fmt"]=="yuv422p10le" and v["width"]==3840 and v["height"]==2160 and a["codec_name"].startswith("pcm_")
    else:
        assert v["codec_name"]=="h264" and v["width"]==1920 and v["height"]==1080 and a["codec_name"]=="aac"
    for frame in [0,7,14]:
        sample=frame*1920
        actual=next(i for i in range(max(0,sample-1500),sample+1500) if abs(audio[i])>0.15)
        print("click",frame,"offset",round((actual-sample)/48,3),"ms",(actual-sample)/1920,"frames")
        assert abs(actual-sample)<48
print("PASS separate probes, first/middle/last clicks, full decode, ProRes frame comparison and identical decoded PCM")
PY
