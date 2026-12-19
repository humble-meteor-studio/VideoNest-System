#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Short development gate only. The final candidate requires the full matrix.
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" ]] || exit 2
tests=${0:A:h}
ff=${1:A}
out=${2:A}
mkdir -p "$out"
scratch=$(mktemp -d /private/tmp/vn-stage.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp -R "${tests:h}/Sources" .
mkdir -p core/modules home tmp session
export VN_ENTRY_CORE="$scratch/core"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
typeset -a files flags
files=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
flags=(-swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/core/modules")
find Sources -name '*.swift' -exec shasum -a 256 {} + | sort > "$out/source.sha256"
xcrun swiftc -typecheck -j 6 "${flags[@]}" "${files[@]}"
xcrun swiftc -O -enable-testing -emit-library -emit-module -module-name PlayerCore -j 6 "${flags[@]}" \
    -emit-module-path "$scratch/core/PlayerCore.swiftmodule" "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" \
    -o "$scratch/core/libPlayerCore.dylib"
"$tests/PlayerEntry.sh" "$ff" "$out/entry" "$scratch"
"$tests/PlayerNavigation.sh" "$ff" "$out/navigation" "$scratch"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=480x270:r=25:d=4 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=4 -c:v libx264 -preset ultrafast -g 25 -bf 2 -c:a aac source.mp4
"$ff" -nostdin -loglevel error -n -f lavfi -i color=green:s=160x90 -frames:v 1 -threads 1 overlay.png
"$ff" -nostdin -loglevel error -n -f lavfi -i sine=f=500:d=2 -ar 48000 music.wav
shasum -a 256 source.mp4 overlay.png music.wav > "$out/original.sha256"
{ print '@testable import PlayerCore'; cat "$tests/EditStage.swift"; } > Probe.swift
xcrun swiftc -O -parse-as-library "${flags[@]}" -I core -L core -lPlayerCore Probe.swift -o check
./check | tee "$out/edit.log"
"$ff" -nostdin -loglevel error -xerror -i layers.mov -map 0:v -map 0:a -f null -
python3 - <<'PY'
from pathlib import Path
events = [s.split() for s in Path("cuts.edl").read_text("ascii").splitlines() if s[:1].isdigit()]
assert len(events) == 2
for i, row in enumerate(events):
    assert row[:4] == [f"{i+1:03}", "R0000001", "V", "C"]
    assert row[4:] == [f"00:00:{s:02}:00" for s in (i+1, i+2, i, i+1)]
print("PASS EDL cuts, source and record timecodes")
PY
if [[ ${VN_CHECK_SCENES:-0} == 1 ]]; then
    "$tests/SceneExport.sh" "$ff" | tee "$out/scenes.log"
    "$tests/ProjectIsolation.sh" "$ff" | tee "$out/isolation.log"
    "$tests/DuplicateMatching.sh" "$ff" | tee "$out/duplicates.log"
fi
shasum -a 256 -c "$out/original.sha256"
(cd "${tests:h}"; shasum -a 256 -c "$out/source.sha256") > "$out/recheck.log"
print "PASS development stage"
