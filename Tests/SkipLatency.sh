#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Muted, local test on macOS. VN_SKIP_LOOPS=1 (1–10), VN_SKIP_SETTLE_MS=500 (0–5000).
# VN_SKIP_SECONDS=5 (1–3600, must fit a triple skip from 36% into the clip).
# Reproduce rapid WebM forward and backward bursts with VN_SKIP_BURSTS_ONLY=1
# VN_SKIP_LOOPS=10 VN_SKIP_SETTLE_MS=70 on a VP8/Opus clip. This skips only
# the single-key measurements. The target frame and motion checks still apply.
# VN_SKIP_HOLD=1 VN_SKIP_SECONDS=2 VN_SKIP_SETTLE_MS=180 on clips of 70+ seconds
# tests 18 repeated skips in each direction with 35 ms between commands.
# VN_SKIP_REVERSALS=1 adds a forward, backward, forward burst (off by default).
# VN_SKIP_STRESS=1 adds rapid same-turn, 7 ms and 20 ms reversals plus a
# clamped skip to the beginning followed by an immediate forward skip.
# STRESS lines include a check for stale seeks after the requested picture.
# Use a separate run for VN_SKIP_COLD_MS. The default SKIP rows are unchanged.
# VN_SKIP_COLD_MS=6000 (5500–30000) runs only the first skip after the specified
# playback interval. This tests expired prediction, not a cold OS file cache.
# Set VN_SKIP_SYSTEM=1 to allow system playback controls alongside decoded clips.
# Times from the final skip call to the first fresh frame, .playing and the next
# moving frame. AVPlayer can report .playing while its clock is still stopped.
set -euo pipefail
(( $# > 0 )) && [[ -x "${VN_AVI_HELPER:-}" ]] || {
    print -u2 "Use VN_AVI_HELPER=/path/to/AVIDecoder VN_SKIP_SYSTEM=1 Tests/SkipLatency.sh clip.mpg [clip.ts clip.avi ...]. Use constant-rate clips with sound, at least 60 seconds long."
    exit 2
}
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-skip.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch"/{Contents/Helpers,home,tmp,session}
install -m 755 "$VN_AVI_HELPER" "$scratch/Contents/Helpers/AVIDecoder"
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/SkipLatency.swift" -o "$scratch/check"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "$@"
