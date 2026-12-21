#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-otio.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
core=$root/outputs/final77/core
if [[ -n ${VN_TEST_CORE:-} ]]; then core=$VN_TEST_CORE; fi
if [[ ! -f "$core/libPlayerCore.dylib" ]]; then
    zsh "$root/Tests/Core80.sh" "$scratch/build"
    core=$scratch/build/core
fi
export DYLD_LIBRARY_PATH=$core
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    -I "$core" -L "$core" -lPlayerCore "$root/Tests/SequenceOTIOChecks.swift" -o check
./check
if [[ -n ${VN_OTIO_READER:-} ]]; then
    PYTHONPATH="$VN_OTIO_READER" python3 - <<'PY'
import opentimelineio as otio
import urllib.parse, unicodedata
t=otio.adapters.read_from_file("test.otio")
assert [x.name for x in t.tracks]==["V1","V2","A1","A2"]
assert t.duration().to_frames()==50
assert t.tracks[1][1].source_range.start_time.to_frames()==3
assert t.tracks[1][1].range_in_parent().start_time.to_frames()==10
assert t.tracks[2][0].duration().to_frames()==48
assert not t.tracks[3].enabled
assert unicodedata.normalize('NFC',urllib.parse.unquote(t.tracks[0][0].media_reference.target_url)).endswith("/Räven #1.mov")
print("PASS external OpenTimelineIO",otio.__version__,"read, timing and original URL")
PY
fi
