#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SequenceKeys.sh /path/to/ffmpeg NEW_REPORT_DIR
# Foreground test. No global input. Temporary HOME, no media exports.
set -euo pipefail
[[ $# == 2 && -x "$1" && ! -e "$2" ]] || exit 2
ff=${1:A}
out=${2:A}
tests=${0:A:h}
mkdir "$out"
scratch=$(mktemp -d /private/tmp/vn-keys.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session
cp -R "$tests/../Sources" .
find Sources -type f -print0 | xargs -0 shasum -a 256 | sort > "$out/source.sha256"
shasum -a 256 "$tests"/SequenceKeys.{swift,sh} > "$out/probe.sha256"
# Retain the real delegate, NSWindow, SwiftUI roots, key monitor and menus.
# The harness supplies its own entry point and isolates the test preferences.
sed -i '' '/^@main$/d' Sources/VideoNest/VideoNestApp.swift
flags=(-Onone -swift-version 6 -parse-as-library -target arm64-apple-macosx27.0)
xcrun swiftc "${flags[@]}" -j 4 -module-name SequenceKeyHost -enable-testing -emit-library -emit-module \
    -emit-module-path SequenceKeyHost.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
    Sources/Nest360/*.swift -o libSequenceKeyHost.dylib
bundle="$scratch/SequenceKeys.app"
bin="$bundle/Contents/MacOS"
mkdir -p "$bin"
cp "$tests/../Info.plist" "$bundle/Contents/Info.plist"
plutil -remove CFBundleDocumentTypes "$bundle/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.humblemeteor.videonest.tests.sequencekeys "$bundle/Contents/Info.plist"
cp libSequenceKeyHost.dylib "$bin/"
xcrun swiftc "${flags[@]}" -I . -L . -lSequenceKeyHost "$tests/SequenceKeys.swift" -o "$bin/VideoNest"
install_name_tool -change libSequenceKeyHost.dylib @executable_path/libSequenceKeyHost.dylib "$bin/VideoNest"
codesign --force --sign - "$bundle"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=5 \
    -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 source.mp4
shasum -a 256 source.mp4 > "$out/media.sha256"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
export VIDEONEST_REGRESSION_DIR="$scratch/session"
prior=$("$bin/VideoNest" --front)
open -nW --stdout "$out/run.log" --stderr "$out/errors.log" \
    --env HOME="$HOME" --env CFFIXED_USER_HOME="$CFFIXED_USER_HOME" --env TMPDIR="$TMPDIR" \
    --env VIDEONEST_REGRESSION_DIR="$VIDEONEST_REGRESSION_DIR" --env VN_PRIOR_PID="$prior" "$bundle"
cat "$out/run.log"
shasum -a 256 -c "$out/media.sha256"
grep -q '^PASS all' "$out/run.log"
