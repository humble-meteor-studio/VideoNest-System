#!/bin/zsh
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later

set -euo pipefail

project="${0:A:h}"
export MACOSX_DEPLOYMENT_TARGET=27.0
[[ "$(uname -m)" == arm64 && "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 &&
   "$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1)" -ge 27 &&
   "$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$project/Info.plist")" == "$MACOSX_DEPLOYMENT_TARGET" ]] || {
    print -u2 "VideoNest requires native Apple silicon, macOS 27 or later and the macOS 27 SDK or later."
    exit 1
}
profile=release
candidate=0
if [[ "${1:-}" == --candidate ]]; then candidate=1; shift; fi
if (( !candidate )) && [[ "${1:-}" == --format-preview ]]; then profile=preview; shift; fi
[[ $# -le 1 && "${1:-}" != --* ]] || { print -u2 "Usage: ./build.sh [--candidate | --format-preview] [new-output.app]"; exit 2; }
suffix=""
if (( candidate )); then suffix=" Local Test"; fi
if [[ $profile == preview ]]; then suffix=" preview"; fi
output="${1:-$project/outputs/VideoNest$suffix.app}"
output="${output:a}"
scratch="${VIDEONEST_BUILD_PATH:-$project/.build}"
if [[ -e "$output" || -L "$output" ]]; then
    print -u2 "Build output already exists: $output"
    exit 1
fi

mkdir -p "$scratch" "${output:h}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$scratch/clang-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$scratch/manifest-cache}"
swift build --arch arm64 --manifest-cache local -debug-info-format none --package-path "$project" --scratch-path "$scratch" -c release
bin=$(swift build --arch arm64 --manifest-cache local --package-path "$project" --scratch-path "$scratch" -c release --show-bin-path)

staging=$(mktemp -d "${TMPDIR:-/tmp}/videonest.XXXXXX")
trap 'rm -rf -- "$staging"' EXIT
app="$staging/VideoNest.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources/Licenses" "$contents/Helpers"
"$project/Decoder/build.sh" "$staging/decoder" "$profile"
install -m 755 "$staging/decoder/AVIDecoder" "$contents/Helpers/AVIDecoder"
cp -X "$project/Decoder/FFmpeg-LGPL-2.1.txt" "$contents/Resources/Licenses/"
install -m 755 "$bin/VideoNest" "$contents/MacOS/VideoNest"
cp -X "$project/Info.plist" "$contents/Info.plist"
if (( candidate )); then
    plutil -replace CFBundleIdentifier -string app.humblemeteor.videonest.system.dev102.b86 "$contents/Info.plist"
    plutil -insert VideoNestReleaseChannel -string "Local Test" "$contents/Info.plist"
    plutil -remove CFBundleDocumentTypes "$contents/Info.plist"
fi
cp -X "$project/Sources/Nest360/Sphere.metal" "$contents/Resources/"
if [[ $profile == preview ]]; then
    plutil -replace VideoNestReleaseChannel -string "Format Preview" "$contents/Info.plist"
fi
# Launch Services opens a file URL. Use small entry pages so browsers keep the section anchor.
guide="$contents/Resources/UserGuide"
mkdir -p "$guide"
cp -X "$project/Manual/index.html" "$guide/index.html"
for topic in settings media queue sources health duplicates library review panorama quick inspector cut edit effects color audio deliver player first-trim first-movie; do
    LC_ALL=C grep -Fq "id=\"$topic\"" "$guide/index.html" || { print -u2 "Missing help topic $topic"; exit 1; }
    printf '<!doctype html><html lang="en"><meta charset="utf-8"><title>VideoNest User Guide</title><meta http-equiv="refresh" content="0;url=index.html#%s"><a href="index.html#%s">Open guide</a></html>' "$topic" "$topic" > "$guide/$topic.html"
done
mkdir "$contents/Resources/Home"
cp -X "$project"/Brand/Home/*.jpg "$contents/Resources/Home/"
cp -X "$project/Brand/cinema-skargard.jpg" "$contents/Resources/"
cp -X "$project/Brand/AppIcon.icns" "$contents/Resources/AppIcon.icns"
cp -X "$project/LICENSE" "$contents/Resources/Licenses/VideoNest-GPL.txt"
# SwiftPM can add its development toolchain as a fallback search path.
# This build uses only absolute system libraries. Fail closed if that changes.
cp -X "$project/THIRD_PARTY_NOTICES.md" "$contents/Resources/Licenses/Notices.md"
binary="$contents/MacOS/VideoNest"
[[ "$(lipo -archs "$binary")" == arm64 &&
   "$(xcrun vtool -show-build "$binary" | awk '/platform/ {p=$2} /minos/ {print p, $2}')" == "MACOS 27.0" ]] || {
    print -u2 "Expected arm64 and a macOS 27.0 deployment target for ${binary:t}."
    exit 1
}
otool -L "$binary" | awk 'NR > 1 && $1 !~ /^\/(usr\/lib|System\/Library)\// { print "Unexpected dependency", $1; exit 1 }'
while IFS= read -r rpath; do
    case "$rpath" in
        /usr/lib/*|/System/Library/*) ;;
        *) install_name_tool -delete_rpath "$rpath" "$binary" ;;
    esac
done < <(otool -l "$binary" | awk '/cmd LC_RPATH$/ { getline; getline; sub(/^ *path /, ""); sub(/ \(offset .*$/, ""); print }')
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
mv -n "$app" "$output"
[[ ! -e "$app" ]] || { print -u2 "Build output already exists: $output"; exit 1; }
print "App created: $output"
