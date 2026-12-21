#!/bin/zsh -f
# Run only named, relevant scenarios in a new directory. No installed app required.
set -euo pipefail
umask 077
[[ $# -ge 5 && ! -e $1 && -x $2 && -f $3/libPlayerCore.dylib && -f $4/libPlayerCore.dylib ]] || exit 2
out=$1:A
ff=$2:A
core=$3:A
old=$4:A
tests=${0:A:h}
shift 4
mkdir "$out"
cd "$out"
cp "$tests"/*.{sh,py,swift} .
if [[ " $* " == *' cross '* ]]; then
    mkdir cross
    cp check.swift legacy.swift run.sh extra.sh chart.sh chart.swift cross/
    (cd cross; zsh extra.sh "$ff" "$old" "$core"; python3 ../sync.py "$ff"; zsh chart.sh "$ff" "$core")
fi
if [[ " $* " == *' marks '* ]]; then zsh run.sh marks "$core"; fi
if [[ " $* " == *' motion '* ]]; then
    zsh inputs.sh "$ff"
    zsh run.sh legacy "$old"
    shasum -a 256 old.vnedit *.mov > originals
    for task in track color shake flow ui; do zsh run.sh check "$core" "$task"; done
    python3 verify2.py "$ff" square.mov
    python3 optical2.py "$ff"
    mkdir stop-test
    cp stop.swift run.sh stop-test/
    (cd stop-test; zsh run.sh stop "$core" "$out/corrected.vnedit")
    shasum -a 256 -c originals
fi
if [[ " $* " == *' series '* ]]; then
    zsh "$tests/../StudioAV77.sh" "$out/interview" "$ff" "$core" all
    cp interview/{Interview.json,master.wav} .
    zsh run.sh series "$core" "$out/interview/Interview.vnedit"
    sed "/verify('Live',original/d" "$tests/../StudioAV77.py" > read.py
    python3 read.py verify "$ff"
fi
