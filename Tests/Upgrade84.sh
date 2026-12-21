#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Run Upgrade84Prior.sh <8.1.1 source> <prior> and Core80.sh <current> first.
set -euo pipefail
umask 077
[[ $# == 4 && -x "$3" && ! -e "$4" ]] || exit 2
tests=${0:A:h}
old=${1:A}
current=${2:A}
ff=${3:A}
export VN_UPGRADE_PARENT=${4:A}
mkdir -p "$VN_UPGRADE_PARENT"
cd "$VN_UPGRADE_PARENT"
mkdir modules
for build in 61 84; do
    flags=()
    if [[ $build == 61 ]]; then
        flags=(-D READER61)
        core="$old/core61/core"
        plist="$old/input/Info.plist"
    else
        core="$current/core"
        plist="$tests/../Info.plist"
    fi
    [[ -s "$core/libPlayerCore.dylib" && $(plutil -extract CFBundleVersion raw "$plist") == "$build" ]] || exit 2
    print "Testing $(plutil -extract CFBundleShortVersionString raw "$plist") build $build"
    shasum -a 256 "$core/libPlayerCore.dylib" "$plist" >> inputs.sha256
    # Link the two existing profile tests to each actual reader. Keep production
    # routing and the volatile preferences fixture. Add a Studio/queue check.
    sed -e 's|URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath().path|ProcessInfo.processInfo.environment["VN_UPGRADE_PARENT"]|' \
        -e 's|try await checkProfile(at: scratch, action: action)|try await checkProfile(at: scratch, action: action); try await checkStudio(at: scratch, action: action)|' \
        -e 's/build 36 rejected/legacy reader rejected/' "$tests"/ProductionUpgrade{,Data}.swift > Profile.swift
    print '@testable import PlayerCore' >> Profile.swift
    grep -q 'try await checkStudio' Profile.swift
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$PWD/modules" \
        -I "$core" -L "$core" -lPlayerCore -D VN_SHARED_PROFILE "${flags[@]}" \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$plist" \
        Profile.swift "$tests/Upgrade84.swift" -o "reader$build"
done
shasum -a 256 "$tests"/Upgrade84.{sh,swift} Profile.swift >> inputs.sha256
caseDir=$(mktemp -d "$PWD/vn-production-upgrade.XXXXXXXX")
cd "$caseDir"
mkdir home tmp backup forward
export HOME=$PWD/home CFFIXED_USER_HOME=$PWD/home TMPDIR=$PWD/tmp/ NSUnbufferedIO=YES
unset VIDEONEST_REGRESSION_DIR
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=8 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=8 -c:a aac -c:v libx264 -preset ultrafast -threads 2 -g 25 clip.mp4
../reader61 seed
db="home/Library/Application Support/VideoNest System 3"
[[ -s "$db/Review.sqlite" && -s "$db/Export Queue/ExportQueue.vnqueue" ]]
cp -pR "$db" backup/
cp -p settings.plist *.vnedit backup/
shasum -a 256 clip.mp4 settings.plist *.vnedit "$db"/{views-v1,bookmarks-v1}/*.json review/* ordinary/* > originals.sha256
find "$db" -type f -exec shasum -a 256 {} + | sort > profile.sha256
result=0
../reader84 interrupt || result=$?
[[ $result == 74 ]]
../reader61 rollback
shasum -a 256 -c originals.sha256
shasum -a 256 -c profile.sha256
print "PASS interrupted read, 61 reopened and original data intact"
../reader84 observe
../reader61 rollback
cmp "$db/Export Queue/ExportQueue.vnqueue" "backup/VideoNest System 3/Export Queue/ExportQueue.vnqueue"
../reader84 upgrade
../reader84 relaunch
shasum -a 256 Queued.mp4 Studio84.vnedit "$db/Export Queue/ExportQueue.vnqueue" > upgraded.sha256
../reader61 relaunch
shasum -a 256 -c upgraded.sha256
shasum -a 256 -c originals.sha256
# All writers are closed. Preserve the newer profile and delivery separately.
mv "$db" forward/
mv Queued.mp4 settings.plist forward/
cp -pR "backup/VideoNest System 3" "$db"
cp -p backup/settings.plist .
shasum -a 256 -c profile.sha256
../reader61 rollback
../reader84 rollback
shasum -a 256 -c originals.sha256
shasum -a 256 -c profile.sha256
diff -r "backup/VideoNest System 3" "$db"
print "PASS full offline profile and settings restore, both readers, original documents and media unchanged"
