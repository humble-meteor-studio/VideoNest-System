# VideoNest System media support

For the most predictable playback, choose **MP4 with H.264 video and AAC audio**. VideoNest plays local files on Apple silicon with macOS 27 or later. It uses macOS playback first and includes a limited compatibility decoder. A file extension identifies a container, and the tracks inside determine whether it plays.

## Insta360 ONE R originals

| Input | Result |
| --- | --- |
| ONE R 5.7K AVC, 30000/1001 fps, matching INSV lens files 00 and 10 | One 360° item in the regular list. The player decodes both originals locally and projects the view using Metal. No prior export required. |
| Matching LRV role 11 with an INSV extension | Optional fast scrub preview. Final frames come from the originals. |
| Valid pair with an inconsistent preview | Review the warning. Rating, export and moves remain unavailable until the group is unambiguous. |
| Missing lens, conflicting roles or unrecognized file | Check Needs Attention. Wait for transfers to finish. Keep original names and both lenses in the same directory. |

A standalone JPEG or exported MP4 with the same base name stays separate. An incomplete transfer or an ambiguous extra camera file can block group actions. Keep the originals together. The player checks lens timing and matching audio samples. Some pairs with silent audio or unfamiliar track lengths may fail verification.

Motion smoothing is experimental, off by default and limited to the validated 500 Hz sensor profile on firmware `v1.2.64_build1`. It reduces some short movements. It does not provide horizon lock. Stitching is approximate, especially for subjects close to a seam. This release has no general spherical MP4 detection, automatic chapter chaining, standalone LRV support or 360° movie export. Other camera models, capture modes and frame rates remain unverified.

## Compatibility playback

| Container | Video and sound | Limits |
| --- | --- | --- |
| AVI | Selected Xvid and DivX MPEG-4 Part 2 files with packed or reordered pictures, including B pictures. MP3, 16-bit PCM or no audio. | Indexed, constant frame rate, no delayed audio. DivX 3 and WMA are outside the release profile. |
| WebM and MKV | VP8 with Opus, Vorbis or no audio. VP9 profile 0 with Opus uses the system decoder. | The VP8 decoder accepts visible pictures only. A hidden reference frame can stop playback. VP9 with Vorbis may offer silent review. |
| MKV | H.264 with supported FLAC audio. | See the FLAC limits below. |
| MKV | HEVC Main or Main 10, 4:2:0, with AAC-LC mono/stereo or no audio. | Requires Apple hardware decoding and Allow Compatibility Playback. |
| ASF and WMV | Selected Motion JPEG, MPEG-4 Part 2 and H.264 files with compatible audio. | The WMV extension alone does not establish support. Windows Media Video 1, 2 and 3 and WMA audio are not decoded by the release. |

The built-in decoder accepts one video track and at most one mono or stereo audio track. It reads short blocks on demand. A full track list, unusual start offsets, variable frame rates, missing indexes or gaps can prevent playback. Enable **Allow Compatibility Playback** for these paths. A failed fallback cannot restart indefinitely.

The decoder keeps the current file open, reads audio and video independently and prepares likely skips using your chosen interval. A distant keyframe or incomplete index can still slow down a jump.

MKV with FLAC uses macOS to decode the original audio packets. Tested layouts include mono, stereo, 24-bit stereo and standard six-channel 5.1. The reader accepts fixed-block audio up to 48 kHz, with a shorter final packet where present. It can skip an unsupported DTS or TrueHD track if another track can play. If no audio track can play, **Review Without Audio** may be available for compatible video.

## Supported combinations

| File | Video | Audio |
| --- | --- | --- |
| MP4 | H.264 or HEVC | AAC |
| M4V | H.264 | AAC |
| QuickTime MOV | HEVC | AAC |
| QuickTime QT | ProRes | PCM |

The player also opened standalone AAC, ALAC in M4A, MP3, WAV, FLAC, AIFF, CAF, Ogg Vorbis and Opus test files. Profiles, hardware capabilities and damaged or protected files can affect playback.

## Recovery for interrupted H.264 recordings

With **Allow Compatibility Playback** enabled, VideoNest can recover some local MP4, M4V and MOV recordings in memory. **File Information** shows **Recovered H.264 playback** when this happens. The original file stays unchanged.

- VideoNest can use H.264 configuration data inside keyframes to correct a conflicting profile in the file header or follow a change in resolution.
- When a damaged frame can be identified safely, the previous picture stays on screen until the next independently decodable keyframe. Later frames keep their original timestamps.
- For supported AAC recordings with missing audio packets, VideoNest leaves silence in the gaps so later sound stays aligned with the video. Short pauses or visible glitches can remain.

Recovery needs readable MP4 sample tables, a single H.264 track and usable keyframes with configuration data. It cannot reconstruct missing footage. Fragmented or encrypted files and complex edit lists may prevent recovery. Checks of dependent frames are limited to simple, ordered video tracks with at most 100,000 samples and a media section of at most 512 MiB. Larger recordings can still receive keyframe checks.

**File → Video Health Check…** checks playback tracks by decoding them locally. Some playback routes, including 360° recordings, are outside its scope. Unsupported tracks and inconclusive reads are reported separately from damage. A successful decode cannot detect all picture defects or identify footage missing from an otherwise valid file. The orange marks locate known skipped frames and audio gaps. A repaired header alone may have no marked interval.

**File → Save Repaired Copy…** writes a new MP4 for MP4 or M4V input, or a MOV for MOV input. VideoNest saves the corrected sample index and timing without re-encoding. It retains embedded tracks and metadata. External subtitles are separate files. The copy may contain unused original data, including damaged samples.

Before the new file appears, VideoNest checks track identities and duration, decodes the expected video frames in presentation order and checks each audio track using macOS. If verification fails or the destination already exists, choose another location or keep using in-memory playback. Decoding cannot guarantee that every picture is free of visible damage.

## HEVC (H.265) playback

Compatible MP4 and MOV files continue to use macOS playback.

Enable **Settings → Allow Compatibility Playback** to play supported MKV files through VideoToolbox. VideoNest indexes the original file and sends the compressed pictures directly to the system hardware decoder. It creates no MP4 copy. Use the timeline to seek, the arrow keys to skip while playing and the same keys to step through individual pictures while paused.

This path supports one video track with four-byte NAL lengths, a 1 ms Matroska timestamp scale and IDR or CRA access points. The reader limits files to 64 GiB, six hours, one million pictures and one million audio packets, with at most 1.5 million blocks in total. It selects a compatible AAC-LC track, preferring the default. If only unsupported soundtracks are present, **Review Without Audio** is offered after a successful picture check. External subtitles are available. Embedded subtitles, alternate audio selection, HDR output and Dolby Vision are outside this playback path.

## Verified playback profiles

These specific combinations passed tests with moving pictures, an enabled audio track, seeks in both directions and single-frame steps forward and back on an Apple M5 running macOS 27.2.1. The tests used local constant-frame-rate clips. For MKV and WebM, keep **Settings → Allow Compatibility Playback** enabled. Timing, packet layout, device and codec profile can change the outcome.

| File | Tested video and sound | Playback path |
| --- | --- | --- |
| MKV | H.264 with AAC-LC, Opus, MP3 or stereo AC-3, VP9 profile 0 with Opus | On-demand or temporary MP4 |
| WebM | VP9 profile 0 with Opus | On-demand or temporary MP4 |
| MPG / MPEG | MPEG-1 or MPEG-2 video with MPEG-1 Layer II audio (MP2) | System player |
| TS / MTS / M2TS | H.264 with AC-3, H.264 with properly identified AAC in the tested streams | System player |

MPEG files up to 64 MiB use precise timing when available. Larger files use standard macOS timing to avoid an up-front scan. For MPEG-1/2 video, a backward skip normally goes straight to the requested time. Near the start of the stream, or if an earlier skip stalled, VideoNest first decodes from an earlier sample. If a seek advances the clock without delivering a picture, the player can retry once. A new skip, a frame step or a file change cancels pending recovery. Incomplete recordings may have no usable seek index. AAC marked as a private stream in M2TS may play without sound.

## Skipping during playback

VideoNest adds each key press to the pending destination, using the interval in Settings. If several presses arrive together, the latest destination takes priority. Paused arrow keys still step through individual frames.

After a skip in a directly played local video larger than 64 MiB, VideoNest may ask macOS to cache a small region near the next likely destination. This uses the last direction and the interval in Settings. It can use an existing sample index or estimate the byte position in an MPEG stream. The estimate affects only the file cache. The player still seeks to the requested time. Storage speed, keyframe spacing and file structure affect the result.

## Other combinations and limits

Keep **Allow Compatibility Playback** enabled for the following files. Repackaging preserves the original and may take time and free disk space. Turning the option off limits playback to files macOS can open directly.

| File | Examples that played | Limits |
| --- | --- | --- |
| MKV / WebM | AV1 on compatible Macs, selected MKV files with AC-3 or E-AC-3 5.1 | VP8 and Vorbis require a combination listed above. Attachments and chapter navigation are skipped. |
| AVI | Motion JPEG or Baseline H.264 with PCM, MPEG-4 Part 2 with PCM, selected G.711, MP2 or MP3 audio, MPEG-1 with MP2 | MPEG-1 requires independently seekable I pictures and whole MP2 frames. Selected Xvid and DivX files with I and P pictures use macOS. A separate decoder handles selected packed or reordered B pictures with MP3, 16-bit PCM or no audio. |
| ASF and WMV containers | Motion JPEG, selected H.264 or simple MPEG-4 video with compatible audio | Selected PCM (including 24-bit little-endian mono and stereo), MP2, MP3, A-law and μ-law streams work. H.264 with WMA may offer silent review only. |

H.264 in ASF accepts Baseline and selected progressive 8-bit Main or High profile files with picture order count type 2 and no B pictures. Other H.264 layouts may be rejected.

### Xvid and DivX in AVI

The built-in decoder targets indexed, constant-frame-rate MPEG-4 Part 2 video with one optional mono or stereo MP3 or 16-bit PCM track and no start offset. It decodes short sections on demand. The original file stays unchanged. Limits include 64 GiB, six hours, two million frames and even widths up to 4096 pixels at up to 2160 lines. Some AVI files without a final index can still seek. A damaged index, variable timing, extra tracks, other audio formats or unsupported DivX variants may prevent playback. Playback support does not guarantee Finder or sidebar thumbnails.

## Tracks and subtitles

Choose among available audio tracks and compatible embedded text subtitles. For a separate subtitle file, place it next to the video with a matching name, such as `Film.en.srt` for `Film.mp4`. Supported sidecar formats include SRT, WebVTT and plain dialogue from ASS or SSA. Complex styling, animation and image subtitles are outside this support policy.

## Unsupported formats and features

VideoNest System does not offer general support for WMV3, VC-1, WMA Pro, WMA Lossless, RealMedia, FLV, Theora, MXF, raw DV or raw MPEG-2 video. DTS and Dolby TrueHD audio are unsupported. Some MKV, WebM, ASF and WMV files offer **Review Without Audio** when the video is compatible but the soundtrack cannot play. This choice applies only to the current file and never removes audio from the original. The player does not provide Dolby Atmos rendering or HDMI bitstream passthrough.

## Test scope

Checks on an Apple M5 running macOS 27.2.1 covered playback, an active audio track and forward and backward seeks for the original system playback profiles. Additional checks include deliberately silent clips, explicit silent review and expected refusals. Other checks covered selected formats, track switching, stepping and navigation. These checks do not certify every Mac, every encoding profile, HDR output or a particular speaker or receiver setup.
