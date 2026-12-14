#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
inventory=release.txt
if [[ "${1:-}" == --format-preview ]]; then inventory=inventory.txt; shift; fi
[[ $# == 1 ]] || { print -u2 "Usage: $0 [--format-preview] system.app"; exit 2; }
app=${1:A}
root=${0:A:h:h}
codesign --verify --deep --strict --verbose=2 "$app"
cd "$app/Contents"
[[ -z "$(find .. ! -type d ! -type f -print)" ]]
actual=$(find .. -type f | LC_ALL=C sort)
expected=$(printf '%s\n' ../Contents/{Info.plist,MacOS/VideoNest,Helpers/AVIDecoder,Resources/Licenses/FFmpeg-LGPL-2.1.txt,Resources/AppIcon.icns,Resources/Licenses/VideoNest-GPL.txt,Resources/Licenses/Notices.md,_CodeSignature/CodeResources} | LC_ALL=C sort)
[[ "$actual" == "$expected" ]] || { print -u2 "Unexpected inventory $actual"; exit 1; }
if [[ $inventory == inventory.txt ]]; then
    plutil -replace VideoNestReleaseChannel -string "Format Preview" -o - "$root/Info.plist" | cmp Info.plist -
else
    cmp Info.plist "$root/Info.plist"
    if plutil -extract VideoNestReleaseChannel raw Info.plist &>/dev/null; then exit 1; fi
fi
cmp Resources/AppIcon.icns "$root/Brand/AppIcon.icns"
cmp Resources/Licenses/VideoNest-GPL.txt "$root/LICENSE"
[[ "$(plutil -extract CFBundleIdentifier raw Info.plist)" == app.humblemeteor.videonest.system ]]
[[ "$(plutil -extract CFBundleShortVersionString raw Info.plist)" == 2.1.0 ]]
[[ "$(plutil -extract CFBundleVersion raw Info.plist)" == 11 ]]
[[ "$(plutil -extract CFBundleDisplayName raw Info.plist)" == "VideoNest System" ]]
cmp Resources/Licenses/Notices.md "$root/THIRD_PARTY_NOTICES.md"
for i in 0 1; do
    [[ "$(plutil -extract CFBundleDocumentTypes.$i.LSHandlerRank raw Info.plist)" == Alternate ]]
    [[ "$(plutil -extract CFBundleDocumentTypes.$i.CFBundleTypeRole raw Info.plist)" == Viewer ]]
done
cmp Resources/Licenses/FFmpeg-LGPL-2.1.txt "$root/Decoder/FFmpeg-LGPL-2.1.txt"
codesign --verify --strict Helpers/AVIDecoder
Helpers/AVIDecoder --inventory | diff -u "$root/Decoder/$inventory" -
for bin in Helpers/AVIDecoder MacOS/VideoNest; do
[[ "$(lipo -archs "$bin")" == arm64 ]]
xcrun vtool -show-build "$bin" | awk '/platform/ {p=$2} /minos/ {ok=(p=="MACOS" && $2=="27.0")} END {exit !ok}'
otool -L "$bin" | awk 'NR > 1 {print $1; if ($1 !~ /^\/(System\/Library|usr\/lib)\//) exit 1}'
otool -l "$bin" | awk '/cmd LC_RPATH$/ {getline; getline; if ($2 !~ /^\/(System\/Library|usr\/lib)\//) exit 1}'
done
if nm MacOS/VideoNest | grep -Ei ' (_av(codec|format|util)_|_dav1d_|_x26[45]_)' >/dev/null; then exit 1; fi
shasum -a 256 Info.plist MacOS/VideoNest Helpers/AVIDecoder Resources/{AppIcon.icns,Licenses/VideoNest-GPL.txt}
print "PASS system identity, file inventory, local signature and system dependencies"
