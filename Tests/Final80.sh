#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Local synthetic tests. Supply FFmpeg, ffprobe, the 7.1 and 8.0 test module directories and a new output directory.
set -euo pipefail
umask 077
[[ $# == 5 && -x "$1" && -x "$2" && -f "$3/libPlayerCore.dylib" && -f "$4/libPlayerCore.dylib" && ! -e "$5" ]] || exit 2
ff=$1:A
probe=$2:A
ref=$3:A
export VN_ENTRY_CORE=$4:A
out=$5:A
mkdir "$out"
cd "${0:A:h:h}"
shasum -c --quiet -a 256 "${VN_ENTRY_CORE:h}/inputs.sha256"
failed=0
run_suite() {
    local suite=$1 rc=0
    shift
    zsh "Tests/$suite.sh" "$@" >"$out/$suite.log" 2>&1 || rc=$?
    echo "$suite $rc" | tee -a "$out/summary"
    if (( rc )); then failed=1; tail -6 "$out/$suite.log"; fi
}
for name in Dense80 Timeline70; do run_suite "$name" "$ff" "$out/$name"; done
run_suite Projects80 "$ref" "$VN_ENTRY_CORE" "$ff" "$probe" "$out/Projects80"
run_suite Signal80 "$ff" "$VN_ENTRY_CORE"
for name in Review80 Home80; do run_suite "$name" "$ff" "$VN_ENTRY_CORE" "$out/$name"; done
for name in ProjectIsolation SceneExport Picture70 FirstClip SequenceLibrary SequenceDependencies; do run_suite "$name" "$ff"; done
for name in ProjectCreation ProjectSetup SetupLayout Rates71 Templates71 PlayerNavigation PlayerEntry; do run_suite "$name" "$ff" "$out/$name"; done
exit $failed
