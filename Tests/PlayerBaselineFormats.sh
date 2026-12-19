#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/PlayerBaselineFormats.sh FFMPEG NEW_REPORT_DIR REFERENCE_SOURCE CANDIDATE_SOURCE [COUNT=100]
# Set VN_BASELINE_FORMATS='mov mkv ts avi webm' for a subset or a different order.
# Other opt-in routes: hevc = MKV HEVC/AAC, asf = MJPEG/PCM in ASF,
# wmv = H.264 Baseline/PCM in an ASF container with a .wmv suffix.
# This last case exercises the ASF writer, not WMV1/2/3, VC-1 or WMA decoding.
# VN_BASELINE_MEDIA_ROOT optionally places only the test media on a separate mounted volume.
# VN_BASELINE_REPEATS=2 alternates AB/BA per format without recompiling.
set -euo pipefail
(( $# == 4 || $# == 5 )) || exit 2
tests=${0:A:h}
ff=${1:A}
out=${2:A}
count=${5:-100}
repeats=${VN_BASELINE_REPEATS:-1}
formats=(${=VN_BASELINE_FORMATS:-mov mkv ts avi webm})
[[ -x $ff && ! -e $out && $count == <1-100> && $repeats == <1-10> && $#formats -gt 0 ]] || exit 2
for ext in $formats; do
    [[ $ext == (mov|mkv|ts|avi|webm|hevc|asf|wmv) ]] || exit 2
done
mkdir -p "$out"
print "$repeats" > "$out/repeats.txt"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-player-formats.XXXXXXXX")
media=$scratch
cleanup() {
    if [[ $media != $scratch && -n $media ]]; then rm -rf -- "$media"; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
if [[ -n ${VN_BASELINE_MEDIA_ROOT:-} ]]; then
    [[ -d $VN_BASELINE_MEDIA_ROOT && -w $VN_BASELINE_MEDIA_ROOT ]] || exit 2
    media=$(mktemp -d "${VN_BASELINE_MEDIA_ROOT:A}/vn-player-media.XXXXXXXX")
fi
cp "$tests"/PlayerBaselineFormats.{swift,sh,py} "$scratch/"
tests=$scratch
summary="$tests/PlayerBaselineFormats.py"
(cd "$tests"; shasum -a 256 PlayerBaselineFormats.{swift,sh,py}) > "$out/instrument.sha256"
for label in reference candidate; do
    root=${3:A}
    if [[ $label == candidate ]]; then root=${4:A}; fi
    mkdir "$scratch/$label"
    cp -R "$root/Sources" "$scratch/$label/"
    (
        cd "$scratch/$label"
        find Sources -name '*.swift' -exec shasum -a 256 {} + | sort > "$out/$label.sha256"
        files=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
        xcrun swiftc -O -j 6 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
            "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" "$tests/PlayerBaselineFormats.swift" -o check
    )
done
cd "$media"
order=(reference candidate)
for ext in $formats; do
    suffix=$ext
    pix=yuv420p
    video=(-c:v libx264 -preset veryfast -profile:v baseline -g 25 -bf 0)
    audio=(-c:a aac)
    case $ext in
        ts) audio=(-c:a ac3 -b:a 192k) ;;
        avi) audio=(-c:a pcm_s16le) ;;
        webm) video=(-c:v libvpx-vp9 -deadline realtime -cpu-used 5 -g 25 -b:v 500k); audio=(-c:a libopus) ;;
        hevc)
            suffix=mkv
            video=(-c:v libx265 -preset veryfast -x265-params 'log-level=error:keyint=25:min-keyint=25:scenecut=0:open-gop=0:bframes=3:pools=2')
            ;;
        asf)
            pix=yuvj420p
            video=(-c:v mjpeg -q:v 3 -tag:v MJPG)
            audio=(-c:a pcm_s16le)
            ;;
        wmv)
            video+=(-tag:v H264)
            audio=(-c:a pcm_s16le -f asf)
            ;;
    esac
    sample="source-$ext.$suffix"
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x180:r=25:d=75" \
        -f lavfi -i "sine=f=440:r=48000:d=75" $video -pix_fmt "$pix" -threads 2 $audio -ac 2 "$sample"
    shasum -a 256 "$sample" >> "$out/media.sha256"
    mkdir "movies-$ext"
    for (( i=0; i<=count; i++ )); do
        cp -c "$sample" "movies-$ext/clip-$i.$suffix"
    done
    pair=($order)
    for (( trial=1; trial<=repeats; trial++ )); do
        report=$out
        if (( repeats > 1 )); then
            report="$out/round-$trial"
            mkdir -p "$report"
        fi
        for label in $pair; do
            dir="$scratch/$trial-$label-$ext"
            mkdir -p "$dir"/{home,tmp,session}
            log="$report/$label-$ext.log"
            HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" VIDEONEST_REGRESSION_DIR="$dir/session" \
                "$scratch/$label/check" "$media/movies-$ext" "$count" "$ext" >"$log" 2>&1 || {
                    print "FAIL process exited $?" >> "$log"
                    tail -5 "$log"
                    # A blocked display session can prevent delivery of all
                    # frames. Do not compare timings without a first frame.
                    if ! grep -q '^MEASURE switch ' "$log"; then exit 1; fi
                }
            for (( i=0; i<=count; i++ )); do
                cmp -s "$sample" "movies-$ext/clip-$i.$suffix" || { print -u2 "Changed media"; exit 1; }
            done
            print "$trial $label $ext originals verified" >> "$out/verification.log"
        done
        pair=("${(@Oa)pair}")
    done
    rm -rf -- "$media/movies-$ext"
    order=("${(@Oa)order}")
done
python3 "$summary" "$out" "$count" $formats | tee "$out/summary.txt"
