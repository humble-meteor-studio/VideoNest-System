#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && -e "$2" && -e "$3/libPlayerCore.dylib" && -e "$4" ]] || exit 2
out=$1:A
ff=$2:A
core=$3:A
master=$4:A
tests=${0:A:h}
mkdir -p "$out"/{home,tmp,profile}
cd "$out"
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
if [[ ! -e long.wav ]]; then
    cp "$master" master.wav
    say -v Samantha -r 145 -o a.aiff "Robin, when are you going to Stockholm?"
    say -v Daniel -r 145 -o b.aiff "I will take the train tomorrow morning."
    say -v Samantha -r 145 -o c.aiff "Can I meet you at the station?"
    say -v Daniel -r 145 -o d.aiff "Yes, I will be there at ten."
    python3 - "$ff" <<'PY'
import sys,wave,subprocess
with wave.open("long.wav","wb") as w:
    w.setparams((1,2,48000,0,"NONE","not compressed"))
    for name in "abcd":
        w.writeframes(bytes(48000))
        print("Ground truth",name,w.tell()/48000)
        data=subprocess.check_output([sys.argv[1],"-v","error","-nostdin","-i",name+".aiff","-ar","48000","-ac","1","-f","s16le","-"])
        w.writeframes(data)
    w.writeframes(bytes(96000))
PY
    shasum -a 256 master.wav long.wav > original.sha256
fi
cmp "$master" master.wav
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/StudioSpeech78.swift" -o probe
if [[ -n ${VN_CASES:-} ]]; then ./probe "$VN_CASES"; else ./probe master long; fi
shasum -a 256 -c original.sha256
