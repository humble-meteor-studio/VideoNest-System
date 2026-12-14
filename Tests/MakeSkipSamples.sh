#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Optional synthetic developer fixtures for SkipLatency.sh. Allow about 1 GiB.
# Run with a local FFmpeg executable supporting x264, x265, VP8, Vorbis, Opus
# and MP3 encoding. No external tools or samples are bundled with the app.
set -euo pipefail
(( $# == 2 )) || { print -u2 "Pass a full FFmpeg executable and a new output directory."; exit 2; }
ff=${1:A}
out=${2:A}
[[ -x "$ff" && ! -e "$out" ]] || { print -u2 "Check the executable and use a new directory."; exit 2; }
mkdir "$out"
cd "$out"

clip() {
    local file=$1
    shift
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=${sz:-1280x720}:r=${fps:-25}" \
        -f lavfi -i "sine=sample_rate=48000:frequency=557" -t 72 -ac 2 -threads 4 \
        -b:v 2100k -b:a 192k "$@" "$file"
}

repack() {
    local file=$1
    shift
    "$ff" -nostdin -loglevel error -n -i avc.mp4 -map 0 -c copy "$@" "$file"
}

# Exercise the non-scanning path above the 64 MiB precise timing threshold.
large_clip() {
    local input=$1 file=$2
    shift 2
    "$ff" -nostdin -loglevel error -n -stream_loop 3 -i "$input" -map 0 -c copy "$@" "$file"
    (( $(stat -f %z "$file") > 64 * 1024 * 1024 )) || { print -u2 "$file too small"; exit 1; }
}

# MPEG program streams with and without reordered pictures, including NTSC.
sz=720x576 clip mpeg1.mpg -g 12 -c:v mpeg1video -bf 2 -c:a mp2 -f mpeg
sz=720x576 clip mpeg2.mpeg -g 12 -c:v mpeg2video -bf 2 -c:a mp2 -f vob
sz=720x576 clip big.vob -g 12 -c:v mpeg2video -b:v 8500k -bf 2 -c:a ac3 -f vob
large_clip mpeg2.mpeg large.mpeg -f vob
sz=720x480 fps=30000/1001 clip mpeg2ntsc.mpg -g 18 -c:v mpeg2video -bf 2 -c:a mp2 -f vob
sz=720x576 clip mpeg2ip.mpg -g 15 -c:v mpeg2video -bf 0 -c:a mp2 -f vob

# System playback and remux controls. Try both 3 s and 10 s GOPs.
clip avc.mp4 -c:v libx264 -preset veryfast -g 75 -c:a aac
repack avc.ts -f mpegts
repack avc.mts -c:a ac3 -b:a 192k -f mpegts
repack avc.m2ts -c:a ac3 -b:a 192k -mpegts_m2ts_mode 1 -f mpegts
repack avc.m4v -f mp4
repack avc.mov
repack avc.mkv
large_clip avc.mp4 large.ts -f mpegts
large_clip avc.mp4 large.mp4
clip long.mp4 -c:v libx264 -preset veryfast -g 250 -c:a aac
"$ff" -nostdin -loglevel error -n -i long.mp4 -map 0 -c copy -f mpegts long.ts
large_clip long.mp4 large-long.ts -f mpegts
clip hevc.mov -c:v libx265 -preset ultrafast -x265-params 'pools=3:frame-threads=2:log-level=error' \
    -tag:v hvc1 -g 75 -c:a aac

# Add the private WMV test only for an explicitly selected preview.
if [[ ${VN_PREVIEW:-0} == 1 ]]; then clip wmv2.wmv -g 75 -c:v wmv2 -c:a wmav2; fi
clip vp8.mkv -g 75 -c:v libvpx -deadline realtime -cpu-used 7 -c:a libvorbis
clip vp8.webm -g 75 -c:v libvpx -deadline realtime -cpu-used 7 -c:a libopus
clip xvid.avi -g 75 -c:v mpeg4 -bf 2 -vtag XVID -c:a libmp3lame
