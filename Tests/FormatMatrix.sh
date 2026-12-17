#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Check the release or developer build with its matching inventory. No downloads or media in the app.
set -euo pipefail
(( $# == 2 )) || { print -u2 "Pass a full FFmpeg executable and the AVIDecoder executable."; exit 2; }
tests=${0:A:h}
export VN_AVI_HELPER=${2:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-matrix.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
media="$scratch/media"
"$tests/MakeFormatSamples.sh" "${1:A}" "$media"
"$VN_AVI_HELPER" --inventory > "$scratch/inventory"
if cmp -s "$tests/../Decoder/release.txt" "$scratch/inventory"; then
    # Include a genuine alternate-reference stream from the two-pass encoder.
    for pass in 1 2; do
        "${1:A}" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x240:r=25:d=8" \
            -an -c:v libvpx -pass "$pass" -passlogfile "$scratch/stats" -auto-alt-ref 1 \
            -lag-in-frames 20 -b:v 350k -g 75 -f webm "$scratch/pass$pass.webm"
    done
    # The release uses macOS for VP9 and ASF. Keep unsupported combinations
    # in the matrix, including the ones eligible for an explicit silent review.
    VN_EXTENDED=1 VN_SWITCHES=50 "$tests/PlaybackProfiles.sh" \
        --recovered "$media/switches.mp4" --interrupted "$media/interrupted.mp4" --original "$media/320x180.mp4" \
        --system "$media"/{control.mp4,mjpeg-pcm.avi,mjpeg-pcm.asf,avc-aac.mkv,avc-flac.mkv,vp9-opus.webm,surround.mkv} \
        --decoder "$media"/{xvid-mp3,xvid-pcm,xvid-ntsc,dx50-mp3}.avi "$media"/{vp8-opus,vp8-vorbis,vp8-ntsc}.webm \
        --silent "$media/vp8-silent.webm" --alternates "$media/tracks.mkv" \
        --review "$media"/{vp9-vorbis.webm,h264-wmav2.asf,mjpeg-wmav2.asf,dts-only.mkv} \
        --reject "$scratch/pass2.webm" "$media"/{not-media,xvid-wmav2,div3-mp3,div3-pcm,div3-wmav2}.avi \
            "$media"/wmv*.{asf,wmv} \
        --disabled "$media"/{wmv1-wmav1.wmv,xvid-mp3.avi,vp8-opus.webm}
else
    diff -u "$tests/../Decoder/inventory.txt" "$scratch/inventory"
    VN_EXTENDED=1 VN_SWITCHES=50 "$tests/PlaybackProfiles.sh" \
        --recovered "$media/switches.mp4" --interrupted "$media/interrupted.mp4" --original "$media/320x180.mp4" \
        --system "$media"/{control.mp4,mjpeg-pcm.avi,mjpeg-pcm.asf,avc-aac.mkv,avc-flac.mkv,vp9-opus.webm} \
        --decoder "$media"/{xvid-{mp3,pcm,ntsc,wmav2},dx50-mp3,div3-{mp3,pcm,wmav2}}.avi \
            "$media"/wmv{1,2}-{wmav1,wmav2,pcm_s16le,libmp3lame,15,30}.wmv \
            "$media"/{wmv1-ntsc,wmv2-ntsc,wmv1-film,wmv2-film,wmv2-mono,mjpeg-wmav2}.asf \
            "$media"/{vp8-opus,vp8-vorbis,vp8-ntsc,vp9-vorbis}.webm \
        --silent "$media"/{wmv1-silent.wmv,wmv2-silent.wmv,vp8-silent.webm} \
        --system "$media/surround.mkv" --alternates "$media/tracks.mkv" \
        --review "$media/h264-wmav2.asf" "$media/dts-only.mkv" \
        --reject "$media/not-media.avi" \
        --disabled "$media"/{wmv1-wmav1.wmv,xvid-mp3.avi,vp8-opus.webm}
fi
VN_ROUTING=1 "$tests/PlaybackProfiles.sh" "$media"/{mjpeg-pcm.avi,xvid-mp3.avi}
