#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
(( $# > 0 )) || { print -u2 "Pass local CFR clips of 3s or longer. Optional mode before clips: --any, --original, --recovered, --interrupted, --system, --decoder, --silent, --review, --alternates, --disabled or --reject."; exit 2; }
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-profiles.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Contents/Helpers"
if [[ -n "${VN_AVI_HELPER:-}" ]]; then
    decoder="$VN_AVI_HELPER"
else
    "$root/Decoder/build.sh" "$scratch/decoder"
    decoder="$scratch/decoder/AVIDecoder"
fi
"$decoder" --inventory > "$scratch/inventory.txt"
cmp -s "$root/Decoder/release.txt" "$scratch/inventory.txt" || cmp -s "$root/Decoder/baseline.txt" "$scratch/inventory.txt" || diff -u "$root/Decoder/inventory.txt" "$scratch/inventory.txt"
install -m 755 "$decoder" "$scratch/Contents/Helpers/AVIDecoder"
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
testSource="$root/Tests/PlaybackProfiles.swift"
if [[ "${VN_ROUTING:-0}" == 1 ]]; then testSource="$root/Tests/Routing.swift"; fi
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$testSource" -o "$scratch/check"
mkdir "$scratch"/{home,tmp,session}
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "$@"
