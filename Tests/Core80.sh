#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && ! -e "$1" ]] || exit 2
out=${1:A}
mkdir -p "$out"
cp -R "${0:A:h:h}/Sources" "$out/"
cd "$out"
find Sources -type f -print0 | xargs -0 shasum -a 256 | sort > inputs.sha256
mkdir core
sed '/^@main$/d' Sources/VideoNest/VideoNestApp.swift > core/VideoNestApp.swift
sources=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)

xcrun swiftc -Onone -j 5 -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/core/modules" -module-name PlayerCore -enable-testing -emit-library -emit-module -emit-module-path core/PlayerCore.swiftmodule "${(@)sources:#*/VideoNestApp.swift}" core/VideoNestApp.swift -o "$out/core/libPlayerCore.dylib"
