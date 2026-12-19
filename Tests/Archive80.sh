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
scratch=$(mktemp -d /tmp/vn-archive80.XXXXXXXX)
cd "$scratch"
print -r -- "$scratch" > "$results/session.path"
mkdir clips
manifest="$core/inputs.sha256"
[[ -f "$manifest" ]] || manifest="${core:h}/inputs.sha256"
cp "$manifest" "$results/inputs.sha256"
shasum -a 256 "$core/libPlayerCore.dylib" "$tests"/{FileActions,FolderNavigation,DuplicateFolders,DuplicateReview,DuplicateCleanupChecks,ReviewWorkflow,HealthWorkflow,RepairExport,PlayerTransport}.swift "$tests"/{MakeFormatSamples,Archive80}.sh > "$results/checks.sha256"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x240:r=25 -t 8 -c:v libx264 -threads 2 -g 25 clip.mp4
function run_archive_probe() {
    local probe=$1
    shift
    local dir=$scratch/$probe
    mkdir "$dir" "$dir"/{home,tmp,session}
    local bin=$dir/check-$(uuidgen)
    { print '@testable import PlayerCore'; cat "$tests/$probe.swift"; } > "$dir/Probe.swift"
    if ! xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$dir/Probe.swift" -o "$bin" > "$results/$probe-build.log" 2>&1; then
        print "BUILD ERROR $probe" | tee -a "$results/status.log"
        return
    fi
    local -x HOME=$dir/home CFFIXED_USER_HOME=$dir/home VIDEONEST_REGRESSION_DIR=$dir/session TMPDIR=$dir/tmp/ NSUnbufferedIO=YES
    if [[ $probe == DuplicateReview ]]; then
        local phase
        for phase in save resume changed cleared; do
            if ! "$bin" "$phase" >> "$results/$probe.log" 2>&1; then
                print "FAIL $probe $phase" | tee -a "$results/status.log"
                return
            fi
        done
        print "PASS $probe" | tee -a "$results/status.log"
    elif "$bin" "$@" > "$results/$probe.log" 2>&1; then
        print "PASS $probe" | tee -a "$results/status.log"
    else
        print "FAIL $probe" | tee -a "$results/status.log"
    fi
}
VN_REPAIR_ONLY=1 zsh "$tests/MakeFormatSamples.sh" "$ff" "$scratch/media"
for shape in 320x180 640x360; do
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=${shape}:r=25:d=3" -an \
        -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 25 -bf 0 -x264-params repeat-headers=1 \
        -f h264 "media/$shape.h264"
done
cat media/{320x180,640x360,320x180}.h264 > media/switches.h264
for name in 320x180 switches; do
    duration=3
    if [[ $name == switches ]]; then duration=9; fi
    "$ff" -nostdin -loglevel error -n -fflags +genpts -r 25 -i "media/$name.h264" \
        -f lavfi -i "anullsrc=r=48000:cl=stereo:d=$duration" -map 0:v -map 1:a -c:v copy -c:a aac \
        -movflags +faststart "media/$name.mp4"
done
printf '1\n00:00:00,000 --> 00:00:01,000\nFixture\n\n' > media/captions.srt
"$ff" -nostdin -loglevel error -n -i media/switches.mp4 -i media/captions.srt \
    -map 0:v:0 -map 0:a:0 -map 0:a:0 -map 1:s:0 -c copy -c:s mov_text \
    -metadata title="Recovery fixture" -metadata:s:a:1 language=swe media/tagged.mp4
shasum -a 256 media/*.mp4 > "$results/originals.sha256"
run_archive_probe RepairExport --fixtures "$scratch/copies" "$scratch/media"/{interrupted,switches,tagged}.mp4
run_archive_probe HealthWorkflow "$scratch/media"
shasum -a 256 -c "$results/originals.sha256" | tee "$results/after.log"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=size=480x270:rate=25:duration=10 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=10 \
    -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 25 -c:a aac clips/native.mp4 \
    -c:v libx265 -preset veryfast -pix_fmt yuv420p -c:a aac \
    -x265-params 'log-level=error:keyint=25:min-keyint=25:scenecut=0:open-gop=0:bframes=3:pools=2' clips/direct.mkv
"$ff" -nostdin -loglevel error -n -i clips/direct.mkv -map 0:v:0 -c copy clips/silent.mkv
"$ff" -nostdin -loglevel error -n -i clips/native.mp4 -map 0:a:0 -c copy clips/sound.m4a
run_archive_probe PlayerTransport "$scratch/clips"
run_archive_probe FileActions "$scratch/clip.mp4" "$scratch/FileActions/tmp/Videos"
run_archive_probe DuplicateFolders
run_archive_probe DuplicateReview
run_archive_probe DuplicateCleanupChecks
run_archive_probe ReviewWorkflow "$scratch/clip.mp4" "$scratch/ReviewWorkflow/tmp/Videos"
run_archive_probe FolderNavigation "$scratch/clip.mp4" "$scratch/FolderNavigation/tmp/Videos"
! grep -E '^FAIL|^BUILD ERROR' "$results/status.log"
