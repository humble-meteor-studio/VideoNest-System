#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -f "$1" && "${1:t}" == VID_*_00_*.insv ]] || exit 2
lens=${1:A}
cd "${0:A:h:h:h}"
scratch=$(mktemp -d /private/tmp/vn-opening.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
  -module-cache-path "$scratch/modules" Sources/Nest360/*.swift Tests/Camera/Opening.swift -o "$scratch/check"
mkdir "$scratch"/{home,tmp}
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" \
  "$scratch/check" "$PWD/Sources/Nest360/Sphere.metal" "$lens"
