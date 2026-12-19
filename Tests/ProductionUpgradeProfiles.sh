#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/ProductionUpgrade.sh --profiles /path/to/trusted-3.3.0-source
# Exercise only local snapshots. No registration, bundle launch or real preferences.
set -euo pipefail
umask 077
[[ $# == 1 || ( $# == 3 && -x "$3" ) ]] || {
    print -u2 "Usage: $0 trusted-3.3.0-source [trusted-4.1.0-source /path/to/ffmpeg]"
    exit 2
}
v33=${1:A}
previous=(v33)
if (( $# == 3 )); then
    v41=${2:A}
    ff=${3:A}
    previous+=(v41)
fi
tests=${0:A:h}
root=${tests:h}
build=$(mktemp -d /private/tmp/vn-upgrade-build.XXXXXXXX)
profiles=()
function finishUpgradeProfiles() {
    local dir
    for dir in "${profiles[@]}" "$build"; do rm -rf -- "$dir"; done
}
trap finishUpgradeProfiles EXIT
cd "$build"
mkdir "${previous[@]}" current modules
cp -R "$v33/Sources" "$v33/Info.plist" v33/
# Public tag videonest-system-v3.3.0, commit 33455a94fed36eb5771d507c442d658321ae4c02.
# Check the actual copied inputs before compiling, independent of any local Git repository.
[[ -z "$(find v33 ! -type f ! -type d -print)" ]] || exit 2
digest=$(cd v33; find Sources Info.plist -type f ! -name '.DS_Store' -exec shasum -a 256 {} + | LC_ALL=C sort | shasum -a 256)
[[ $digest == '126bb563afd80101f66c3337eb80293a334266064559f669bb0b69259287ff66  -' ]] || {
    print -u2 "Unexpected 3.3.0 source files or Info.plist"
    exit 2
}
if (( $# == 3 )); then
    [[ $(plutil -extract CFBundleShortVersionString raw "$v41/Info.plist") == 4.1.0 ]] || exit 2
    cp -R "$v41/Sources" "$v41/Info.plist" v41/
fi
cp -R "$root/Sources" "$root/Info.plist" current/
cp "$tests"/ProductionUpgrade{,Data}.swift .
for version in "${previous[@]}" current; do
    flags=(-D VN_SHARED_PROFILE -D NLE_REVISION_TEST)
    case "$version" in
        v33) flags+=(-D VN_PROFILE_33) ;;
        v41) flags+=(-D VN_PROFILE_41) ;;
    esac
    print "Preparing $version $(plutil -extract CFBundleShortVersionString raw "$version/Info.plist") build $(plutil -extract CFBundleVersion raw "$version/Info.plist")"
    (cd "$version"; find Sources -name '*.swift' -exec shasum -a 256 {} + | sort | shasum -a 256)
    sources=("$version"/Sources/VideoNest/*.swift "$version"/Sources/VideoNest/Camera/*.swift "$version"/Sources/Nest360/*.swift)
    xcrun swiftc -j 5 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$build/modules" \
        "${flags[@]}" -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$version/Info.plist" \
        "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" ProductionUpgrade{,Data}.swift -o "$version/check"
done
for prior in "${previous[@]}"; do
    work=$(mktemp -d /private/tmp/vn-production-upgrade.XXXXXXXX)
    profiles+=("$work")
    (
        cd "$work"
        mkdir home tmp
        export HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp/"
        unset VIDEONEST_REGRESSION_DIR
        print "Isolated upgrade $prior"
        if [[ $prior == v41 ]]; then
            "$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=8 \
            -f lavfi -i anullsrc=r=48000:cl=stereo:d=8 -c:a aac -c:v libx264 -preset ultrafast -g 25 clip.mp4
        fi
        "$build/$prior/check" seed
        db="home/Library/Application Support/VideoNest System 3"
        [[ -s "$db/Review.sqlite" ]]
        files=(settings.plist "$db"/views-v1/*.json)
        if [[ $prior == v41 ]]; then files+=(clip.mp4 "$db"/bookmarks-v1/*.json *.vnedit); fi
        shasum -a 256 "${files[@]}" > original.sha256
        # Simulate a process interruption after reading the shared profile,
        # before any 8.0 user edits. Verify rollback with the original reader.
        result=0
        "$build/current/check" interrupt || result=$?
        [[ $result == 74 ]]
        "$build/$prior/check" rollback
        shasum -a 256 -c original.sha256
        print "PASS $prior interrupted after read, before forward writes"
        if [[ $prior == v41 ]]; then
            result=0
            VN_ABORT_BEFORE_PUBLICATION=1 "$build/current/check" observe || result=$?
            [[ $result == 73 && ! -e Migrated.vnedit ]]
            "$build/$prior/check" rollback
            shasum -a 256 -c original.sha256
            print "PASS interrupted migration left build 36 documents readable"
        fi
        "$build/current/check" observe
        "$build/$prior/check" rollback
        shasum -a 256 -c original.sha256
        "$build/current/check" upgrade
        "$build/current/check" relaunch
        "$build/$prior/check" relaunch
        shasum -a 256 -c original.sha256
        print "PASS $prior read, rollback, forward writes and old reader after relaunch"
    )
done
