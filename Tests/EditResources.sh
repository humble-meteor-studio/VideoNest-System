#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-budget.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "$root"/Sources/VideoNest/{CacheStamp,ClipExport*,Camera/ExportDestination}.swift "$root/Tests/EditResources.swift" -o check
for height in 1080 2160; do
    width=$((height * 16 / 9))
    mkdir -p "$height"/{tmp,home}
    cd "$height"
    for label in first second; do
        rate=25
        [[ $label == second ]] && rate=30
        "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=${width}x${height}:r=$rate:d=2" \
            -f lavfi -i "sine=f=440:r=48000:d=2" -c:v libx264 -preset ultrafast -threads 2 -g "$rate" -bf 0 -c:a aac "$label.mp4"
    done
    shasum -a 256 first.mp4 second.mp4 > before
    HOME="$PWD/home" CFFIXED_USER_HOME="$PWD/home" TMPDIR="$PWD/tmp/" python3 - "$height" <<'PY'
from pathlib import Path
import os, subprocess, sys
def raise_unexpected(error):
    if not isinstance(error, FileNotFoundError):
        raise error
peak = samples = 0
with subprocess.Popen(["../check", sys.argv[1]]) as job:
    while True:
        size = 0
        for folder, _, names in os.walk(".", onerror=raise_unexpected):
            for name in names:
                if folder == "." and name in ("first.mp4", "second.mp4", "before"):
                    continue
                try:
                    size += (Path(folder) / name).stat().st_size
                except FileNotFoundError:
                    pass  # The writer publishes by renaming its private file.
        samples += 1
        peak = max(peak, size)
        if job.poll() is not None:
            break
        try:
            job.wait(timeout=.025)
        except subprocess.TimeoutExpired:
            continue
if job.returncode:
    raise SystemExit(job.returncode)
print("WORKSPACE sampledPeakBytes", peak, "samples", samples)
if samples < 2 or not 0 < peak <= (5 if sys.argv[1] == "1080" else 20) * (1 << 30):
    raise SystemExit("Incomplete or over-budget local workspace")
PY
    shasum -a 256 -c before
    "$ff" -nostdin -loglevel error -xerror -i joined.mp4 -map 0:v:0 -map 0:a:0 -f null -
    print "PASS ${height}p mixed export and decode"
    cd "$scratch"
done
