# VideoNest System 3.3.0

Build 31 · Apple silicon · macOS 27 or later · GPL-3.0-or-later

## What’s new since 3.1.0

- The new Liquid Frames start screen lights up when you drag in files or folders. It respects Reduce Motion.
- Choose **Open Folder…** on the start screen or press **⌥⌘O** to open a folder directly.
- Right-click or Control-click the video for playback, picture, audio, subtitles and file commands. Review, Duplicate Review and 360° playback offer their own actions. In a comparison, commands target the clicked picture.
- Archive, Trash, Rename and Move wait for the next video to appear before accepting another action. Files that fail to load can still be managed.
- Rename a video or move it to another folder on the same volume. Undo with **⌘Z**. Separate subtitle files stay in place.
- Move the pointer to the bottom edge to reveal the bar. It slides away one second after the pointer leaves it.
- Open **Review → Find Duplicates…** for Duplicate Review. Include subfolders, work through exact groups, return from the player and optionally save your place across restarts.
- Compare exact copies and visual matches side by side, switch sound and check differences in timing, tracks, resolution and health. Similarity is a suggestion, including when a short excerpt matches perfectly.
- **Remove** or **X** moves one video directly to Trash. The last copy stays in place. Continue in the same group if more than one file remains, or advance to the next unreviewed group. Press **⌘Z** to restore the video and the comparison.
- Use **Mark** for later cleanup or Quick Picks for untouched exact groups. Protect important folders, confirm batch moves in Review Cleanup and undo a batch within the same session.
- Run **File → Video Health Check…** for one video, the visible list or a folder. Review status icons and known gaps, then save verified copies in a batch.
- Keep watching supported interrupted H.264 recordings across changes in picture size, damaged frames or gaps in AAC audio.
- Choose **File → Save Repaired Copy…** to review the recovery estimate and save a verified copy without re-encoding. The original stays unchanged.
- Use the same movable playback controls across formats. Drag the timeline or scrub with two fingers to preview a different point in the video.
- Continue using keyboard shortcuts after moving a file to the Trash in full screen.

## Format limits

Recovery requires readable sample tables and usable keyframes. A damaged section may still show a held picture, glitches or silence. Read the [recovery guide](FORMATS.md#recovery-for-interrupted-h264-recordings) before relying on a copy.

The MKV playback path supports a single HEVC Main or Main 10 video track (4:2:0) with mono or stereo AAC-LC or no sound. VideoNest prefers the default compatible soundtrack. If all soundtracks are unsupported and the picture check succeeds, choose **Review Without Audio** for silent playback.

This path requires hardware decoding. It does not offer alternate audio selection, embedded subtitles, HDR output or Dolby Vision. Check the [format guide](FORMATS.md) for additional timing and file limits. Compatible MP4 and MOV files still use standard macOS playback.

In earlier stress tests, rapid repeated skips in VP8 video occasionally reached the requested time without displaying a new picture. If the picture stops updating, pause and select a position on the timeline.

A MOV file with an unsupported audio track can fail to open even if it also includes a playable track.

## Known review limits

- A size filter can miss playable MKV files. Clear filters to see the full list.
- If another app replaces a file under the same name, a resolution filter can still reflect the previous video. Check the current file before moving it.
- A saved Review Again session can report zero remaining while videos are still listed. Check the list before considering the pass complete.

## Updating

Quit the previous version before opening 3.3.0. Versions 3.0.0, 3.1.0, 3.2.0 and 3.3.0 share the same local ratings, sessions and settings. See [local data and upgrades](PRIVACY.md).

The app is locally signed and has not been notarized by Apple. Follow the [installation guide](INSTALLATION.md). No separate player or codec pack is required.

## Source and verification

The FFmpeg patches in the source archive are dated 13 December 2026 (swscale) and 14 December 2026 (VP8). The dates in the bundled notices refer to changes to the build.

Compare your download with SHA256SUMS. The source ZIP contains the player, FFmpeg 8.0.4 source archive, local patches, helper source, licenses, tests and instructions for rebuilding and relinking. The helper does not decode HEVC. See [third-party notices](THIRD_PARTY_NOTICES.md).

Copyright © 2026 Humble Meteor Studio. The player is free software under GPL version 3 or later and comes without warranty.
