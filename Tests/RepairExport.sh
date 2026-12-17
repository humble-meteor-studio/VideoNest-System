#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-repair.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mode=${1:-}
if [[ "$mode" == --fixtures && $# == 2 ]]; then
    ff=${2:A}
    media="$scratch/media"
    "$root/Tests/MakeFormatSamples.sh" "$ff" "$media"
    "$ff" -nostdin -loglevel error -n -i "$media/switches.mp4" -i "$media/captions.srt" \
        -map 0:v:0 -map 0:a:0 -map 0:a:0 -map 1:s:0 -c copy -c:s mov_text \
        -metadata title="Recovery fixture" -metadata:s:a:1 language=swe "$media/tagged.mp4"
    set -- --fixtures "$scratch/copies" "$media"/{interrupted,switches,tagged}.mp4
elif [[ ( "$mode" != --export && "$mode" != --verify ) || $# -lt 3 ]]; then
    print -u2 "Usage: $0 --fixtures /path/to/ffmpeg | --export output-directory input.mp4 … | --verify output-directory input.mp4 …"
    exit 2
fi
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
cp "$root/Tests/RepairExport.swift" "$scratch/RepairExportChecks.swift"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$scratch/RepairExportChecks.swift" -o "$scratch/check"
"$scratch/check" "$@"
