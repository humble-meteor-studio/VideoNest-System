#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

# Preserve the original 2.2 -> current upgrade path below.
if [[ ${1:-} == --profiles ]]; then
    shift
    exec /bin/zsh -f "${0:A:h}/ProductionUpgradeProfiles.sh" "$@"
fi

[[ $# == 1 && -f "$1/Info.plist" ]] || { print -u2 "Usage: $0 [trusted VideoNest System 2.2.0 source directory]"; exit 2; }
old=${1:A}
root=${0:A:h:h}
[[ "$(plutil -extract CFBundleShortVersionString raw "$old/Info.plist")" == 2.2.0 ]] || exit 2
scratch=$(mktemp -d /private/tmp/vn-production-upgrade.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch"/{home,tmp,modules}

# Embed the production identity without building or registering applications.
for version in old new; do
    project="$old"
    if [[ $version == new ]]; then project="$root"; fi
    sources=("$project"/Sources/VideoNest/*.swift)
    if [[ $version == new ]]; then
        sources+=("$project"/Sources/VideoNest/Camera/*.swift "$project"/Sources/Nest360/*.swift)
    fi
    xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$project/Info.plist" \
        "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/ProductionUpgrade.swift" -o "$scratch/$version"
done

export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
unset VIDEONEST_REGRESSION_DIR
cd "$scratch"
./old seed
previous="home/Library/Application Support/VideoNest System/Review.sqlite"
current="home/Library/Application Support/VideoNest System 3/Review.sqlite"
[[ -s $previous && ! -e $current ]]
cp "$previous" baseline
./new upgrade
[[ -s $current ]]
./new relaunch
./old rollback
cmp baseline "$previous"
print "PASS original 2.2.0 database is byte-identical after upgrade, relaunch and rollback"
