#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Optional developer fixtures only. Uses an existing, full-featured FFmpeg binary.
# No media or external encoder is included in the playback app.
set -euo pipefail
(( $# == 2 )) || { print -u2 "Pass a full FFmpeg executable and a new output directory."; exit 2; }
ff=${1:A}
out=${2:A}
[[ -x "$ff" && ! -e "$out" ]] || { print -u2 "Check the executable and use a new directory."; exit 2; }
mkdir "$out"
fps=25
freq=48000
make_clip() {
    local file="$1"
    shift
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x240:r=${fps:-25}" \
        -f lavfi -i "sine=sample_rate=${freq:-48000}:frequency=557" -t 8 -ac 2 -g 24 -threads 2 "$@" "$out/$file"
}
for video in wmv1 wmv2; do
    for audio in wmav1 wmav2 pcm_s16le libmp3lame; do
        make_clip "$video-$audio.wmv" -c:v "$video" -b:v 500k -c:a "$audio" -b:a 128k
    done
    fps=30000/1001 freq=44100 make_clip "$video-ntsc.asf" -c:v "$video" -b:v 500k -c:a wmav2 -b:a 128k
    fps=24000/1001 freq=44100 make_clip "$video-film.asf" -c:v "$video" -b:v 500k -c:a wmav1 -b:a 128k
    fps=15 freq=32000 make_clip "$video-15.wmv" -c:v "$video" -b:v 500k -c:a wmav2 -ac 1 -b:a 64k
    fps=30 freq=44100 make_clip "$video-30.wmv" -c:v "$video" -b:v 500k -c:a wmav2 -ac 1 -b:a 64k
    make_clip "$video-silent.wmv" -c:v "$video" -b:v 500k -an
done
make_clip wmv2-mono.asf -c:v wmv2 -b:v 500k -c:a wmav2 -ar 44100 -ac 1 -b:a 64k
make_clip mjpeg-pcm.asf -c:v mjpeg -q:v 3 -c:a pcm_s16le
make_clip mjpeg-wmav2.asf -c:v mjpeg -q:v 3 -c:a wmav2 -b:a 128k
make_clip h264-wmav2.asf -c:v libx264 -profile:v baseline -b:v 500k -c:a wmav2 -b:a 128k
make_clip mjpeg-pcm.avi -c:v mjpeg -q:v 3 -c:a pcm_s16le
for tag in XVID DX50; do
    make_clip "${tag:l}-mp3.avi" -c:v mpeg4 -bf 2 -vtag "$tag" -q:v 3 -c:a libmp3lame -b:a 128k
done
make_clip xvid-pcm.avi -c:v mpeg4 -bf 2 -vtag XVID -q:v 3 -c:a pcm_s16le
make_clip div3-mp3.avi -c:v msmpeg4 -vtag DIV3 -q:v 3 -c:a libmp3lame -b:a 128k
make_clip div3-pcm.avi -c:v msmpeg4 -vtag DIV3 -q:v 3 -c:a pcm_s16le
make_clip div3-wmav2.avi -c:v msmpeg4 -vtag DIV3 -b:v 500k -c:a wmav2 -b:a 128k
make_clip xvid-wmav2.avi -c:v mpeg4 -bf 2 -vtag XVID -b:v 500k -c:a wmav2 -b:a 128k
fps=30000/1001 make_clip xvid-ntsc.avi -c:v mpeg4 -bf 2 -vtag XVID -b:v 500k -c:a libmp3lame -b:a 128k
fps=30000/1001 freq=44100 make_clip vp8-ntsc.webm -c:v libvpx -b:v 500k -c:a libvorbis -b:a 128k
for video in vp8 vp9; do
    encoder=libvpx
    if [[ $video == vp9 ]]; then encoder=libvpx-vp9; fi
    for audio in opus vorbis; do
        make_clip "$video-$audio.webm" -c:v "$encoder" -deadline realtime -cpu-used 5 -b:v 500k -c:a "lib$audio" -b:a 128k
    done
done
make_clip vp8-silent.webm -c:v libvpx -deadline realtime -b:v 500k -an
for audio in aac flac; do
    make_clip "avc-$audio.mkv" -c:v libx264 -preset ultrafast -crf 21 -c:a "$audio"
done
make_clip control.mp4 -c:v libx264 -preset ultrafast -crf 21 -c:a aac
make_clip surround.mkv -c:v libx264 -preset ultrafast -c:a flac -ac 6
printf '1\n00:00:00,000 --> 00:00:02,000\nOpening\n\n2\n00:00:04,000 --> 00:00:07,500\nClosing\n' > "$out/captions.srt"
# Leave an unsupported audio track first and two usable alternatives after it.
"$ff" -nostdin -loglevel error -n -i "$out/avc-flac.mkv" -i "$out/captions.srt" \
    -map 0:v -map 0:a -map 0:a -map 0:a -map 1:s -c copy -strict experimental \
    -c:a:0 dca -c:a:2 aac -metadata:s:a:1 language=swe -metadata:s:a:2 language=eng "$out/tracks.mkv"
"$ff" -nostdin -loglevel error -n -i "$out/tracks.mkv" -map 0:v -map 0:a:0 -c copy "$out/dts-only.mkv"
# Non-playable input exercises failure handling without any private media.
printf 'No playable media\n' > "$out/not-media.avi"
