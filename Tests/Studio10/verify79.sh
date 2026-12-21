#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && ! -e "$1" && -f "$2/libPlayerCore.dylib" ]] || exit 2
out=$1:A
export DYLD_LIBRARY_PATH=$2:A
tests=$0:A:h:h
case "$3" in
 audio)
    [[ -d "$4/aaf2" ]] || exit 2
    reader=$4:A
    zsh "$tests/Exchange78.sh" "$out" "$DYLD_LIBRARY_PATH"
    cd "$out"
    cp "$tests/Audio79.swift" .
    zsh "$tests/Studio10/run.sh" Audio79 "$DYLD_LIBRARY_PATH"
    PYTHONPATH=$reader python3 -B "$tests/Audio79.py" ;;
 review)
    ff=$4:A
    [[ -x "$ff" ]] || exit 2
    mkdir -p "$out"/{home,tmp,profile}
    cd "$out"
    export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile
    cp "$tests"/{SignalReview79,ClientPage79,ImportClient79}.swift .
"$ff" -loglevel error -f lavfi -i "nullsrc=s=320x180:r=25:d=1,format=yuv420p10le,geq=lum='if(lt(X,80),230,if(lt(X,160),570,if(lt(X,240),765,903)))+N':cb='if(gt(Y,60),470,512)':cr='if(gt(Y,60),552,512)'" -color_primaries bt2020 -colorspace bt2020nc -color_trc arib-std-b67 -c:v libx265 -preset ultrafast -x265-params crf=8:log-level=error:pools=1:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc -tag:v hvc1 hlg.mov
    zsh "$tests/Studio10/run.sh" SignalReview79 "$DYLD_LIBRARY_PATH"
    xcrun swiftc -parse-as-library -swift-version 6 -module-cache-path "$PWD/modules" ClientPage79.swift -o webcheck
    ./webcheck "$PWD"/Review-*/Review.html
    zsh "$tests/Studio10/run.sh" ImportClient79 "$DYLD_LIBRARY_PATH" ;;
 *) exit 2 ;;
esac
