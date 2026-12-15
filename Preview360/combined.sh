#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "${0:A:h}"
[[ $# -ge 1 && $# -le 2 && "$1" == *.app && ! -e "$1" && ! -L "$1" ]]
app=${1:a}
mkdir -p "${app:h}"
scratch=$(mktemp -d "${app:h}/.combined.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
typeset -a flags extra
flags=(-j 4 -target arm64-apple-macosx27.0 -parse-as-library -O -module-cache-path "$scratch/cache")
extra=()
if [[ $# == 2 ]]; then
    [[ "$2" == --test ]]
    flags+=(-D BRIDGE_TEST -Onone)
    extra+=(Tests/Bridge.swift)
fi
bundle="$scratch/System.app"
content="$bundle/Contents"
mkdir -p "$content"/{MacOS,Helpers,Resources/Licenses}
swiftc "${flags[@]}" -enable-bare-slash-regex -D EMBEDDED_360 -module-name Nest360 \
    -emit-module -emit-module-path "$scratch/Nest360.swiftmodule" -emit-library -static \
    *.swift -o "$scratch/libNest360.a"
swiftc "${flags[@]}" -swift-version 6 -D SYSTEM_PREVIEW -I "$scratch" -L "$scratch" -lNest360 \
    ../Sources/VideoNest/*.swift "${extra[@]}" -o "$content/MacOS/VideoNest"
if [[ -z "${VN_AVI_HELPER:-}" ]]; then
    ../Decoder/build.sh "$scratch/decoder" release
    VN_AVI_HELPER="$scratch/decoder/AVIDecoder"
fi
"$VN_AVI_HELPER" --inventory | diff -u ../Decoder/release.txt -
install -m 755 "$VN_AVI_HELPER" "$content/Helpers/AVIDecoder"
cp -X ../Brand/AppIcon.icns Sphere.metal "$content/Resources/"
cp -X ../LICENSE "$content/Resources/Licenses/VideoNest-GPL.txt"
cp -X ../THIRD_PARTY_NOTICES.md "$content/Resources/Licenses/Notices.md"
cp -X ../Decoder/FFmpeg-LGPL-2.1.txt "$content/Resources/Licenses/"
plist="$content/Info.plist"
cp -X ../Info.plist "$plist"
plutil -remove CFBundleDocumentTypes "$plist"
id=app.humblemeteor.videonest.system.preview3
if [[ $# == 2 ]]; then id="$id.test"; fi
plutil -replace CFBundleIdentifier -string "$id" "$plist"
for key in CFBundleName CFBundleDisplayName; do
    plutil -replace "$key" -string "VideoNest System Preview" "$plist"
done
plutil -replace CFBundleShortVersionString -string 3.0.0 "$plist"
plutil -replace CFBundleVersion -string 6 "$plist"
plutil -insert VideoNestReleaseChannel -string "360° Preview 6" "$plist"
for executable in "$content"/{MacOS/VideoNest,Helpers/AVIDecoder}; do
    [[ "$(lipo -archs "$executable")" == arm64 ]]
    otool -L "$executable" | awk 'NR > 1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {exit 1}'
done
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
mv -n "$bundle" "$app"
[[ ! -e "$bundle" ]]
print "Combined preview ready: ${app:t}"
