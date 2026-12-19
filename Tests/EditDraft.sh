#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ ( $# == 1 || ( $# == 2 && "${2:-}" == --disk ) ) && -x "$1" ]] ||
    { print -u2 "Usage: $0 /path/to/ffmpeg [--disk]"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-draft.XXXXXXXX")
cleanup() {
    # Never recursively remove a directory containing a mount point.
    if [[ -d "$scratch/volume" ]]; then
        if [[ $(stat -f %d "$scratch/volume") != $(stat -f %d "$scratch") ]]; then
            hdiutil detach "$scratch/volume" || return 1
        fi
        [[ ! -d "$scratch/volume" ]] || rmdir "$scratch/volume" || return 1
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
cd "$scratch"
mkdir home tmp session
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x180:r=25:d=4" \
    -f lavfi -i "sine=f=440:r=48000:d=4" -c:v libx264 -threads 2 -g 25 -bf 0 -c:a aac Sample.mp4
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
flags=()
if [[ "${VN_EDIT_DRAFT_OPTIMIZED:-}" == 1 ]]; then flags=(-O); fi
xcrun swiftc "${flags[@]}" -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/EditDraftChecks.swift" -o check
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
unset VN_EDIT_DRAFT_DISK
if [[ "${2:-}" == --disk ]]; then
    export VN_EDIT_DRAFT_DISK=1
    hdiutil create -size 128m -fs APFS -volname VnDraftTest "$scratch/image.dmg"
    mkdir volume
    hdiutil attach -nobrowse -mountpoint "$scratch/volume" "$scratch/image.dmg"
    cp Sample.mp4 volume/
    shasum -a 256 Sample.mp4 volume/Sample.mp4 > before
else
    shasum -a 256 Sample.mp4 > before
fi
# Force a process exit after a completed checkpoint, without closing the editor.
if ./check capture; then exit 1; else [[ $? == 88 ]] || exit 1; fi
./check recover
shasum -a 256 -c before
