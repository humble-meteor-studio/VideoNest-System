#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# -ge 1 && $# -le 2 && "$(uname -m)" == arm64 ]] || { print -u2 'Usage: build.sh new-build-directory [release|preview|baseline]'; exit 2; }
profile=${2:-release}
case "$profile" in
    release)
        formats=avi,matroska
        codecs=mpeg4,mp3float,pcm_s16le,vp8,vorbis,opus
        parsers=mpeg4video,mpegaudio,vp8,vorbis,opus ;;
    baseline)
        formats=avi
        codecs=mpeg4,mp3float,pcm_s16le
        parsers=mpeg4video,mpegaudio ;;
    preview)
        formats=avi,asf,matroska
        codecs=mjpeg,mpeg4,msmpeg4v3,wmv1,wmv2,vp8,vp9,mp3float,wmav1,wmav2,pcm_s16le,vorbis,opus
        parsers=mpeg4video,mpegaudio,vp8,vp9,vorbis,opus ;;
    *) print -u2 "Unknown decoder profile"; exit 2 ;;
esac
src=${0:A:h}
dst=${1:A}
mkdir -m 700 "$dst"
print -r -- "$profile" > "$dst/profile"
cd "$src"
print '4ac09a40b68b0d5328c195b264ed92021d821bfc26dfba80c3be25c47aec2e3a  ffmpeg-8.0.4.tar.xz
148ac7a33d5e7c3fff9ff7d833d6ee9509d50011825125280f3120c34e8d92b5  CVE-2026-150003.patch
24c69a952390d48cd1dee7eb9dc49b9553b065710aa27a6b343298447ea7aac5  visible-vp8.patch' | shasum -a 256 --check
cd "$dst"
tar -xJf "$src/ffmpeg-8.0.4.tar.xz"
cd ffmpeg-8.0.4
cmp COPYING.LGPLv2.1 "$src/FFmpeg-LGPL-2.1.txt"
patch -p1 < "$src/CVE-2026-150003.patch"
if [[ $profile == release ]]; then
    patch -p1 < "$src/visible-vp8.patch"
fi
export MACOSX_DEPLOYMENT_TARGET=27.0
export CFLAGS="-ffile-prefix-map=$PWD/= -fvisibility=hidden"
./configure --extra-version=videonest-local --disable-autodetect --disable-network \
    --disable-programs --disable-doc --disable-debug --disable-avdevice --disable-avfilter \
    --disable-swscale --disable-everything \
    --enable-demuxer="$formats" --enable-decoder="$codecs" \
    --enable-parser="$parsers" > "$dst/configure.log"
# MPEG-4 shares routines with H.263. Do not expose H.263 as a decoder.
sed -i '' '/&ff_h263_decoder,/d' libavcodec/codec_list.c
# Mark our local change in the generated file as well as in the notices.
printf '%s\n' '/* Modified by Humble Meteor Studio on 2026-12-14. H.263 registration removed. */' >> libavcodec/codec_list.c
make -j 6 > "$dst/make.log"
"$src/link.sh" "$dst"
