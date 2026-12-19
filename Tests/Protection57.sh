#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Usage: Protection57.sh /path/to/PlayerCore /path/to/synthetic.mov [build56-core]
set -euo pipefail
umask 077
[[ $# == 2 || $# == 3 ]] || exit 2
here=${0:A:h}
core=${1:A}
fixture=${2:A}
legacy=${3:-}
scratch=$(mktemp -d /private/tmp/vn-protection57.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
dev="VideoNest System 8.0 Development"
prod="VideoNest System 3"
mkdir home tmp projects target "$dev" "$prod"
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR="$scratch/$prod"
function compileProbe {
    local module=$1 binary=$2
    shift 2
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$scratch/modules" -I "$module" -L "$module" -lPlayerCore \
        "$@" "$here/Protection57.swift" -o "$binary"
}
for file in old active queued independent quick proxy; do cp "$fixture" "$file.mov"; done
compileProbe "$core" check
if [[ -n "$legacy" ]]; then
    compileProbe "$legacy" previous -D VN_BASELINE56
    VIDEONEST_REGRESSION_DIR="$scratch/$dev" ./previous seed
else
    VIDEONEST_REGRESSION_DIR="$scratch/$dev" ./check seed
fi
shasum -a 256 *.mov projects/*.vnedit Portable/Project.vnedit Portable/Media/* > before
find "$dev" -type f -exec shasum -a 256 {} + >> before
if [[ -n "$legacy" ]]; then ./previous verify; fi
./check verify
shasum -c before
mkdir -p "$prod/Export Queue"
printf 'broken' > "$prod/Export Queue/ExportQueue.vnqueue" 2>/dev/null || exit 2
./check corrupt
