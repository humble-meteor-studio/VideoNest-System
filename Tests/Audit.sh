#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
inventory=release.txt
candidate=0
if [[ "${1:-}" == --candidate ]]; then candidate=1; shift; fi
if (( !candidate )) && [[ "${1:-}" == --format-preview ]]; then inventory=inventory.txt; shift; fi
[[ $# == 1 ]] || { print -u2 "Usage: $0 [--candidate | --format-preview] system.app"; exit 2; }
app=${1:A}
root=${0:A:h:h}
codesign --verify --deep --strict --verbose=2 "$app"
cd "$app/Contents"
[[ -z "$(find .. ! -type d ! -type f -print)" ]]
actual=$(find .. -type f | LC_ALL=C sort)
topics=(index settings media queue sources health duplicates library review panorama quick inspector cut edit effects color audio deliver player first-trim first-movie)
for topic in "$topics[@]"; do
    page="Resources/UserGuide/$topic.html"
    if [[ $topic == index ]]; then
        cmp "$root/Manual/index.html" "$page"
    else
        LC_ALL=C grep -Fq "id=\"$topic\"" Resources/UserGuide/index.html
        printf '<!doctype html><html lang="en"><meta charset="utf-8"><title>VideoNest User Guide</title><meta http-equiv="refresh" content="0;url=index.html#%s"><a href="index.html#%s">Open guide</a></html>' "$topic" "$topic" | cmp - "$page"
    fi
done
guideFiles=()
for topic in "$topics[@]"; do guideFiles+=("../Contents/Resources/UserGuide/$topic.html"); done
homeFiles=(../Contents/Resources/Home/{watch,studio,lighthouse,cabin,road{1..3},surf{1..7}}.jpg)
for photo in "${homeFiles[@]}"; do cmp "$photo" "$root/Brand/Home/${photo:t}"; done
expected=$(printf '%s\n' ../Contents/{Info.plist,MacOS/VideoNest,Helpers/AVIDecoder,Resources/Licenses/FFmpeg-LGPL-2.1.txt,Resources/AppIcon.icns,Resources/cinema-skargard.jpg,Resources/Sphere.metal,Resources/Licenses/VideoNest-GPL.txt,Resources/Licenses/Notices.md,_CodeSignature/CodeResources} "$guideFiles[@]" "$homeFiles[@]" | LC_ALL=C sort)
[[ "$actual" == "$expected" ]] || { print -u2 "Unexpected inventory $actual"; exit 1; }
[[ "$(plutil -extract CFBundleVersion raw Info.plist)" == 86 ]] || { print -u2 "Expected build 86"; exit 1; }
identity=app.humblemeteor.videonest.system
if (( candidate )); then
    identity=app.humblemeteor.videonest.system.dev102.b86
    python3 - "$root/Info.plist" "$identity" <<'PYPLIST'
import plistlib,sys
expected=plistlib.load(open(sys.argv[1],"rb"))
expected["CFBundleIdentifier"]=sys.argv[2]
expected["VideoNestReleaseChannel"]="Local Test"
del expected["CFBundleDocumentTypes"]
if expected != plistlib.load(open("Info.plist","rb")):
    raise SystemExit("Incorrect candidate metadata")
PYPLIST
elif [[ $inventory == inventory.txt ]]; then
    plutil -replace VideoNestReleaseChannel -string "Format Preview" -o - "$root/Info.plist" | cmp Info.plist -
else
    cmp Info.plist "$root/Info.plist"
    if plutil -extract VideoNestReleaseChannel raw Info.plist &>/dev/null; then exit 1; fi
fi
cmp Resources/cinema-skargard.jpg "$root/Brand/cinema-skargard.jpg"
cmp Resources/AppIcon.icns "$root/Brand/AppIcon.icns"
cmp Resources/Licenses/VideoNest-GPL.txt "$root/LICENSE"
[[ "$(plutil -extract CFBundleIdentifier raw Info.plist)" == "$identity" ]]
[[ "$(plutil -extract CFBundleShortVersionString raw Info.plist)" == 10.2.0 ]]
[[ "$(plutil -extract CFBundleDisplayName raw Info.plist)" == "VideoNest" ]]
[[ "$(plutil -extract CFBundleName raw Info.plist)" == "VideoNest" ]]
cmp Resources/Licenses/Notices.md "$root/THIRD_PARTY_NOTICES.md"
cmp Resources/Sphere.metal "$root/Sources/Nest360/Sphere.metal"
if (( !candidate )); then
    # Guard the complete Finder contract independently of the packaging plist.
    python3 - <<'PYPLIST'
import plistlib
with open("Info.plist", "rb") as file:
    documents = plistlib.load(file)["CFBundleDocumentTypes"]
expected = {
    "Video": "mp4 m4v mov qt avi asf wmv mkv webm mpg mpeg ts mts m2ts mpegts 3gp 3g2 insv vob divx",
    "VideoNest Project": "vnedit",
    "Audio": "m4a mp3 wav aif aiff caf flac aac",
}
for document in documents:
    name = document["CFBundleTypeName"]
    extensions = document["CFBundleTypeExtensions"]
    role, rank = ("Editor", "Owner") if name == "VideoNest Project" else ("Viewer", "Alternate")
    if (name not in expected or document["CFBundleTypeRole"] != role
            or document["LSHandlerRank"] != rank
            or sorted(extensions) != sorted(expected.pop(name).split())):
        raise SystemExit("Unexpected Finder association for " + name)
if expected:
    raise SystemExit("Missing Finder associations")
print("PASS alternate viewer for 20 video and 8 audio extensions, editor for vnedit")
PYPLIST
fi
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
