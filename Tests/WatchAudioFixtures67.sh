#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" ]] || exit 2
ff=$1:A
mkdir "$2"
cd "$2"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=size=320x180:rate=25:duration=8 \
 -f lavfi -i sine=frequency=440:sample_rate=48000:duration=8 \
 -f lavfi -i sine=frequency=880:sample_rate=48000:duration=8 \
 -map 0:v -map 1:a -map 2:a -metadata:s:a:0 language=eng -metadata:s:a:1 language=swe \
 -c:v libx264 -preset ultrafast -c:a aac -ac 2 -disposition:a:0 default -disposition:a:1 default Both.mp4
"$ff" -nostdin -loglevel error -n -i Both.mp4 -map 0 -c copy -disposition:a:1 0 Normal.mp4
"$ff" -nostdin -loglevel error -n -i Both.mp4 -map 0 -c copy -metadata:s:a:1 language=eng Same.mp4
"$ff" -nostdin -loglevel error -n -i Both.mp4 -map 0:v -map 0:a:0 -c copy One.mp4
"$ff" -nostdin -loglevel error -n -i Both.mp4 -map 0:v -c copy Silent.mp4
