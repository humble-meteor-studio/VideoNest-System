#!/bin/zsh -f
set -eu
umask 077
cd "${0:A:h:h}"
core=${1:A}
out=${2:A}
[[ ! -e "$out" && -f "$core/libPlayerCore.dylib" ]] || exit 2
mkdir -p "$out"/{home,tmp,session}
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Tests/StudioHover81.swift -o "$out/check"
HOME="$out/home" CFFIXED_USER_HOME="$out/home" TMPDIR="$out/tmp/" VIDEONEST_REGRESSION_DIR="$out/session" "$out/check" "$out" "$PWD/Brand/Home"
