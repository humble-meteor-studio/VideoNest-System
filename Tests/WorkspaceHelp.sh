#!/bin/zsh -f
# Run with a Core80.sh module directory and a local test .app.
set -euo pipefail
umask 077
[[ ($# == 2 || $# == 3) && -f "$1/libPlayerCore.dylib" && -f "$2/Contents/Resources/UserGuide/index.html" ]] || exit 2
core=$1:A
guide=$2:A/Contents/Resources/UserGuide
tests=$0:A:h
clip=""
if [[ $# == 3 ]]; then clip=$3:A; fi
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-help86.XXXXXXXX")
cd "$scratch"
mkdir home tmp profile
if [[ -n "$clip" ]]; then
    mkdir Review
    cp "$clip" Review/A.mp4
    cp "$clip" Review/B.mp4
fi
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" \
   -I "$core" -L "$core" -lPlayerCore "$tests/WorkspaceHelpChecks.swift" -o WorkspaceHelpChecks
./WorkspaceHelpChecks "$guide"
