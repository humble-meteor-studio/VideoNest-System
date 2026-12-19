#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Usage: Tests/PlayerBaseline.sh FFmpeg NEW_REPORT_DIR REFERENCE_SOURCE [CANDIDATE_SOURCE]
# Optional VN_PLAYER_LOAD=index or export exercises a concurrent recursive
# folder scan or repeated 1080p exports during the 100-command trials.
# proxy and queue compare background renders against idle reference playback.
# See PlayerLoad.py to compare multiple paired trials under each workload.
# Optional VN_BASELINE_MEDIA_ROOT=/Volumes/EmptyImage places only the test media
# on that mounted volume. Use a fresh writable volume with at least 3 GiB free.
# Optional VN_BASELINE_ARCHIVE: a private flat fixture directory containing
# playable MP4 and MOV test copies. Files are cloned, never opened in place.
set -euo pipefail
(( $# == 3 || $# == 4 )) || exit 2
tests=${0:A:h}
ff=${1:A}
out=${2:A}
[[ -x $ff && ! -e $out ]] || exit 2
mkdir -p "$out"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-player-baseline.XXXXXXXX")
media=$scratch
cleanup() {
    if [[ $media != $scratch && -n $media ]]; then rm -rf -- "$media"; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
if [[ -n ${VN_BASELINE_MEDIA_ROOT:-} ]]; then
    [[ -d $VN_BASELINE_MEDIA_ROOT && -w $VN_BASELINE_MEDIA_ROOT ]] || exit 2
    media=$(mktemp -d "${VN_BASELINE_MEDIA_ROOT:A}/vn-player-media.XXXXXXXX")
fi
shasum -a 256 "$tests"/PlayerBaseline.{swift,py,sh} > "$out/instrument.sha256"
typeset -a builds
builds=(reference)
(( $# == 3 )) || builds+=(candidate)
for label in $builds; do
    root=${3:A}
    if [[ $label == candidate ]]; then root=${4:A}; fi
    mkdir "$scratch/$label-source"
    cp -R "$root/Sources" "$scratch/$label-source/"
    root="$scratch/$label-source"
    (cd "$root"; find Sources -name '*.swift' -exec shasum -a 256 {} + | sort) > "$out/$label-source.sha256"
    files=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
    localflags=()
    if [[ -f "$root/Sources/VideoNest/NLEProxyWriter.swift" ]]; then localflags=(-D VN_MULTITRACK); fi
    xcrun swiftc -O -j 6 "${localflags[@]}" -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
        "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" "$tests/PlayerBaseline.swift" -o "$scratch/$label"
    shasum -a 256 "$scratch/$label" > "$out/$label.sha256"
done
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x180:r=25:d=75" \
    -f lavfi -i "sine=f=440:r=48000:d=75" -c:v libx264 -preset veryfast -threads 2 -g 25 -bf 0 -c:a aac "$media/main.mp4"
"$ff" -nostdin -loglevel error -n -i "$media/main.mp4" -t 3 -c copy "$media/short.mov"
"$ff" -nostdin -loglevel error -n -i "$media/main.mp4" -t 3 -c copy "$media/short.mp4"
if [[ ${VN_PLAYER_LOAD:-} == (export|queue|proxy) ]]; then
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=1920x1080:r=25:d=7" \
        -f lavfi -i "sine=f=440:r=48000:d=7" -c:v libx264 -preset veryfast -threads 2 -g 25 -bf 0 -c:a aac "$media/load.mp4"
fi
python3 - "$media" "$out" <<'PY'
from pathlib import Path
import ctypes, hashlib, os, shutil, sys
scratch=Path(sys.argv[1])
archive=os.getenv("VN_BASELINE_ARCHIVE")
inputs={ext: [scratch/("short."+ext)] for ext in ("mp4","mov")}
if archive:
    directory=Path(archive)
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError("Expected a local test fixture directory")
    for ext in inputs:
        inputs[ext]=sorted(p for p in directory.iterdir() if not p.is_symlink() and p.is_file()
                           and p.suffix.lower()=="."+ext and not p.name.startswith("."))
        if not inputs[ext]:
            raise ValueError("Missing "+ext+" test fixtures")
    clone=ctypes.CDLL(None,use_errno=True).clonefile
    clone.argtypes=[ctypes.c_char_p,ctypes.c_char_p,ctypes.c_uint32]
    with (Path(sys.argv[2])/"archive.sha256").open("x") as log:
        for ext,files in inputs.items():
            for index,source in enumerate(files):
                digest=hashlib.sha256()
                with source.open("rb") as f:
                    for block in iter(lambda:f.read(1048576), b""):
                        digest.update(block)
                print(digest.hexdigest(), index, ext, file=log)
for i in range(10000):
    ext=['mp4','mov'][i%2]
    path=scratch/'Library'/('Day%02d'%(i//1000))/('Set%02d'%((i//100)%10))/('Clip%05d.'%i+ext)
    path.parent.mkdir(parents=True, exist_ok=True)
    source=inputs[ext][(i//2)%len(inputs[ext])]
    if archive:
        if clone(os.fsencode(source),os.fsencode(path),0):
            raise OSError(ctypes.get_errno(),"Use fixtures on the same APFS volume")
    else:
        shutil.copyfile(source,path)
PY
# Cold profile and warm profile are independent process starts. Neither
# implies a purge of filesystem or OS caches. Alternate order within pairs.
for trial in 1 2 3 4 5; do
    order=($builds)
    if (( trial % 2 == 0 )); then order=("${(@Oa)builds}"); fi
    for label in $order; do
        load=${VN_PLAYER_LOAD:-}
        if [[ $label == reference && $load == (proxy|queue) ]]; then load=""; fi
        dir="$scratch/$label-$trial"
        mkdir -p "$dir"/{home,tmp,session}
        for cache in cold warm; do
            n=0
            if [[ $cache == warm && $trial == 5 ]]; then n=100; fi
            localenv=()
            [[ -z "$load" ]] || localenv=(VN_PLAYER_LOAD="$load")
            HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" VIDEONEST_REGRESSION_DIR="$dir/session" \
                env -u VN_PLAYER_LOAD "${localenv[@]}" \
                "$scratch/$label" "$media/Library" "$media/main.mp4" "$n" >"$out/$label-$trial-$cache.log" 2>&1 || {
                    tail "$out/$label-$trial-$cache.log"; exit 1
                }
        done
    done
done
python3 "$tests/PlayerBaseline.py" "$out" "${VN_PLAYER_LOAD:-}" | tee "$out/summary.txt"
