#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/GraphiteLayout.sh [NEW_REPORT_DIR]
# In-process events in a transparent, non-activating NSPanel. No user media.
set -euo pipefail
umask 077
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-graphite.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
(( $# <= 1 )) || exit 2
report=${1:-"$scratch/report"}
mkdir "$report" "$scratch/home" "$scratch/tmp"
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
else
    zsh Tests/Core80.sh "$scratch/checkmodule"
    core="$scratch/checkmodule/core"
fi
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    -I "$core" -L "$core" -lPlayerCore Tests/GraphiteLayout.swift -o "$scratch/check"
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" \
    "$scratch/check" "$report" 2>&1 | tee "$report/run.log"
grep -q '^PASS GraphiteLayout$' "$report/run.log"
