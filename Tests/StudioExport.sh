#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -d "$1" ]] || { print -u2 "Usage: $0 camera-recordings-folder"; exit 2; }
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-studio.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
# Reuse the camera suite's decoded PCM comparison, without its entry point.
sed 's/^@main struct AudioCheck/struct AudioCheck/' "$root/Tests/Camera/AudioCheck.swift" > "$scratch/AudioTest.swift"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
  "$root"/Sources/Nest360/*.swift "$root"/Sources/VideoNest/Camera/*.swift \
  "$scratch/AudioTest.swift" "$root/Tests/StudioExportChecks.swift" -o "$scratch/check"
"$scratch/check" "${1:A}" "$root/Sources/Nest360/Sphere.metal" "$scratch"
