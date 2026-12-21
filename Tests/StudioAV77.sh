#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
umask 077
[[ $# == 4 && ! -e "$1" && -x "$2" ]] || exit 2
out=${1:A}
ff=${2:A}
core=${3:A}
tests=${0:A:h}
mkdir -p "$out"/{home,tmp,profile}
cd "$out"
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
if [[ $4 == seed || $4 == all ]]; then
    # Use installed voices, writing disposable AIFF files only.
    say -v Samantha -r 180 -o v0.aiff "Ready?"
    nwords=0
    for phrase in "Yes." "I am." "Um." "Let's." "Go."; do
        (( ++nwords ))
        say -v Fred -r 182 -o "v$nwords.aiff" "$phrase"
    done
    python3 "$tests/StudioAV77.py" seed "$ff"
    shasum -a 256 A.mov B.mov C.mov master.wav > original.sha256
else
    cp "$4"/{A.mov,B.mov,C.mov,master.wav,original.sha256} .
fi
[[ $4 != seed ]] || exit 0
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/StudioAV77.swift" -o probe
./probe
python3 "$tests/StudioAV77.py" verify "$ff"
shasum -c original.sha256
