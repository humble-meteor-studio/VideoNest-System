# VideoNest System media support

For the most predictable playback, choose **MP4 with H.264 video and AAC audio**. VideoNest plays local files on Apple silicon with macOS 27 or later. It uses the decoders available on your Mac. A file extension identifies a container, and the tracks inside determine whether it plays.

## Supported combinations

| File | Video | Audio |
| --- | --- | --- |
| MP4 | H.264 or HEVC | AAC |
| M4V | H.264 | AAC |
| QuickTime MOV | HEVC | AAC |
| QuickTime QT | ProRes | PCM |

The player also opened standalone AAC, ALAC in M4A, MP3, WAV, FLAC, AIFF, CAF, Ogg Vorbis and Opus test files. Profiles, hardware capabilities and damaged or protected files can affect playback.

## HEVC (H.265) playback

VideoNest opens HEVC only when macOS can play the original file directly. Compatible MP4 and MOV files are the best choices. **HEVC in MKV is outside compatibility playback.** Neither Allow Compatibility Playback nor Review Without Audio adds support for it. If needed, use a separate compatible copy. Renaming a file does not convert it.

## Verified playback profiles

These specific combinations passed tests with moving pictures, an enabled audio track, seeks in both directions and single-frame steps forward and back on an Apple M5 running macOS 27.2.1. The tests used local constant-frame-rate clips. For MKV and WebM, keep **Settings → Allow Compatibility Playback** enabled. Timing, packet layout, device and codec profile can change the outcome.

| File | Tested video and sound | Playback path |
| --- | --- | --- |
| MKV | H.264 with AAC-LC, Opus, MP3 or stereo AC-3, VP9 profile 0 with Opus | On-demand or temporary MP4 |
| WebM | VP9 profile 0 with Opus | On-demand or temporary MP4 |
| MPG / MPEG | MPEG-1 or MPEG-2 video with MPEG-1 Layer II audio (MP2) | System player |
| TS / MTS / M2TS | H.264 with AC-3, H.264 with properly identified AAC in the tested streams | System player |

MPEG files up to 64 MiB use precise timing when available. Larger files use standard macOS timing to avoid an up-front scan. MPEG-1/2 backward jumps can start decoding at an earlier sample before seeking to the requested time. Incomplete recordings may have no usable seek index. AAC marked as a private stream in M2TS may play without sound.

## Other combinations and limits

Keep **Allow Compatibility Playback** enabled for the following files. Repackaging preserves the original and may take time and free disk space. Turning the option off limits playback to files macOS can open directly.

| File | Examples that played | Limits |
| --- | --- | --- |
| MKV / WebM | AV1 on compatible Macs, selected MKV files with AC-3 or E-AC-3 5.1 | VP8, Vorbis in WebM and FLAC in MKV are outside the verified profiles. Attachments and chapter navigation are skipped. |
| AVI | Motion JPEG or Baseline H.264 with PCM, MPEG-4 Part 2 with PCM, selected G.711, MP2 or MP3 audio, MPEG-1 with MP2 | MPEG-1 requires independently seekable I pictures and whole MP2 frames. Selected Xvid or DivX streams with only I and P pictures work. Packed or reordered B pictures remain unsupported. |
| ASF and WMV containers | Motion JPEG, Baseline H.264 or simple MPEG-4 video with compatible audio | Selected PCM, MP2, MP3, A-law and μ-law streams work. WMV1, WMV2, WMV3, VC-1 and WMA codecs remain unsupported. |

## Tracks and subtitles

Choose among available audio tracks and compatible embedded text subtitles. For a separate subtitle file, place it next to the video with a matching name, such as `Film.en.srt` for `Film.mp4`. Supported sidecar formats include SRT, WebVTT and plain dialogue from ASS or SSA. Complex styling, animation and image subtitles are outside this support policy.

## Unsupported formats and features

VideoNest System does not offer general support for WMV1–3, VC-1, WMA, VP8, RealMedia, FLV, Theora, MXF, raw DV or raw MPEG-2 video. DTS and Dolby TrueHD audio are unsupported. Some MKV, WebM, ASF and WMV files offer **Review Without Audio** when the video is compatible but the soundtrack cannot play. This choice applies only to the current file and never removes audio from the original. The player does not provide Dolby Atmos rendering or HDMI bitstream passthrough.

## Test scope

Checks on an Apple M5 running macOS 27.2.1 covered playback, an active audio track and forward and backward seeks for each combination in the first table. Other checks covered selected formats, track switching, stepping and navigation. These checks do not certify every Mac, every encoding profile, HDR output or a particular speaker or receiver setup.
