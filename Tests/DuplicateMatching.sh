#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
(( $# == 1 )) || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
ffmpeg=${1:A}
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-matching.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
function synthetic_video() {
    "$ffmpeg" -nostdin -v error -threads 2 "$@" -c:v libx264 -preset ultrafast -threads 2 -pix_fmt yuv420p -c:a aac "$target.mp4"
}
target=original synthetic_video -f lavfi -i testsrc2=size=320x180:rate=24:duration=24 \
    -f lavfi -i 'aevalsrc=0.2*sin(2*PI*(200*t+21*t*t)):duration=24:sample_rate=44100'
cp original.mp4 exact.mp4
target=reencoded synthetic_video -i original.mp4 -vf scale=176:100 -crf 28 -af volume=0.5
target=mirror synthetic_video -i original.mp4 -vf hflip -an
target=rotated synthetic_video -i original.mp4 -vf transpose=clock -an
target=excerpt synthetic_video -ss 8.25 -i original.mp4 -t 6
target=titles synthetic_video -i original.mp4 -vf 'tpad=start_duration=2:stop_duration=3' -an
target=other synthetic_video -f lavfi -i testsrc=size=320x180:rate=24:duration=24 -i original.mp4 -map 0:v -map 1:a
target=dub synthetic_video -i original.mp4 -f lavfi -i 'sine=frequency=1100:duration=24' -map 0:v -map 1:a
target=two synthetic_video -i original.mp4 -vf 'select=eq(n\,0)+eq(n\,144),tpad=stop_mode=clone:stop_duration=6' -an
target=still synthetic_video -i original.mp4 -vf 'select=eq(n\,0),tpad=stop_mode=clone:stop_duration=12' -an
target=blank synthetic_video -f lavfi -i color=black:size=320x180:duration=6
target=intro synthetic_video -i original.mp4 -i other.mp4 \
    -filter_complex '[0:v]trim=end=4[a];[1:v]trim=end=20[b];[a][b]concat=n=2:v=1:a=0[v]' -map '[v]'
printf 'not a video' > damaged.mp4
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
    { print '@testable import PlayerCore'; cat "$root/Tests/DuplicateMatching.swift"; } > Probe.swift
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o check
    ./check "$scratch"
    exit
fi
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/DuplicateMatching.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
