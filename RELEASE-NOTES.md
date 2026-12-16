# VideoNest System 3.1.0

Build 22 · Apple silicon · macOS 27 or later · GPL-3.0-or-later

## What’s new since 3.0.0

- Play supported HEVC (H.265) video in MKV using Apple’s hardware decoder. VideoNest reads the original file directly, without creating an MP4 copy. Keep **Settings → Allow Compatibility Playback** enabled.
- Seek on the timeline, skip with the arrow keys while playing or step one frame at a time while paused. Use external subtitles and the existing review controls.
- Opening a file that cannot play now keeps the window at its current size and position. You can move on to the next file without resizing the window.

## Format limits

The new MKV path supports a single HEVC Main or Main 10 video track (4:2:0) with mono or stereo AAC-LC or no sound. VideoNest prefers the default compatible soundtrack. If all soundtracks are unsupported and the picture check succeeds, choose **Review Without Audio** for silent playback.

This path requires hardware decoding. It does not offer alternate audio selection, embedded subtitles, HDR output or Dolby Vision. Check the [format guide](FORMATS.md) for additional timing and file limits. Compatible MP4 and MOV files still use standard macOS playback.

In earlier stress tests, rapid repeated skips in VP8 video occasionally reached the requested time without displaying a new picture. If the picture stops updating, pause and select a position on the timeline.

## Updating

Quit the previous version before opening 3.1.0. Versions 3.0.0 and 3.1.0 share the same local ratings, sessions and settings. See [local data and upgrades](PRIVACY.md).

The app is locally signed and has not been notarized by Apple. Follow the [installation guide](INSTALLATION.md). No separate player or codec pack is required.

## Source and verification

Compare your download with SHA256SUMS. The source ZIP contains the player, FFmpeg 8.0.4 source archive, local patches, helper source, licenses, tests and instructions for rebuilding and relinking. The helper does not decode HEVC. See [third-party notices](THIRD_PARTY_NOTICES.md).

Copyright © 2026 Humble Meteor Studio. The player is free software under GPL version 3 or later and comes without warranty.
