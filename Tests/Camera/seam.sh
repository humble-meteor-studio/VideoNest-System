#!/bin/bash
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-seam.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
swiftc -parse-as-library -O -swift-version 6 -module-cache-path "$scratch/cache" \
  "$root"/Sources/Nest360/{Camera,Frames,Render}.swift \
  "$root/Tests/Camera/SeamCheck.swift" -o "$scratch/check"
"$scratch/check" "$root/Sources/Nest360/Sphere.metal" "$@"
