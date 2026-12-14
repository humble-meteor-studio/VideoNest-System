#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
src=${0:A:h}
dst=${1:A}
cd "$dst/ffmpeg-8.0.4"
export MACOSX_DEPLOYMENT_TARGET=27.0
flags=()
if [[ "$(<"$dst/profile")" == release ]]; then flags+=(-DVN_RELEASE=1); fi
xcrun clang "${flags[@]}" -arch arm64 -O2 -Werror -Wall -Wextra -Wl,-dead_strip -fvisibility=hidden -I. \
    "$src/AVIDecoder.c" libavformat/libavformat.a libavcodec/libavcodec.a libswresample/libswresample.a libavutil/libavutil.a \
    -framework CoreFoundation -framework CoreVideo -framework CoreMedia -lm -o "$dst/AVIDecoder"
strip -x "$dst/AVIDecoder"
codesign --force -s - "$dst/AVIDecoder"
"$dst/AVIDecoder" --inventory > "$dst/inventory.txt"
case "$(<"$dst/profile")" in
    release) inventory=release.txt ;;
    baseline) inventory=baseline.txt ;;
    preview) inventory=inventory.txt ;;
    *) exit 2 ;;
esac
diff -u "$src/$inventory" "$dst/inventory.txt"
