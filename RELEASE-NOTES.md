# VideoNest System 2.1.0

Build 11 · Apple silicon · macOS 27 or later · GPL-3.0-or-later

## What’s new since 2.0.0

- Play more indexed Xvid and DivX AVI files, including MPEG-4 Part 2 with packed or reordered pictures and MP3 or 16-bit PCM audio.
- Play selected VP8 WebM and MKV files with Opus, Vorbis or no audio. The decoder accepts visible pictures only. VP9 with Opus uses macOS.
- Play H.264 MKV files with fixed-block FLAC audio. Select a compatible audio track when the first track is unavailable. Use **Review Without Audio** for supported pictures with incompatible sound.
- Jump back faster in MPEG-1 and MPEG-2 files, including MPG, MPEG and VOB. The player can recover once if the playback clock advances without a new picture.
- Repeated arrow presses update a single destination. Large local files can benefit from reading ahead after a jump. Pause to step through individual frames.
- Check **File Inspector** for the active playback path. The player can retry a recognized playback failure with a compatible alternative.

## Before updating

Keep **Allow Compatibility Playback** enabled for the extended formats. VideoNest uses the media frameworks on your Mac and a limited FFmpeg helper. You do not need a separate player or codec pack.

WMV and ASF support depends on the tracks inside. The release excludes Windows Media Video 1–3, WMA, DivX 3 and a separate VP9 decoder. HEVC requires direct macOS playback. HEVC in MKV, DTS, Dolby TrueHD and Atmos passthrough remain unsupported. See [format support](FORMATS.md).

The app is locally signed and has not been notarized by Apple. Read the [installation guide](INSTALLATION.md) before first launch. The version is part of the filename. After testing 2.1.0, you can remove the older app from Applications.

## Source and verification

Compare the download with SHA256SUMS. The accompanying source ZIP contains the player, FFmpeg 8.0.4 source archive, local patches, helper, licenses, tests and instructions for rebuilding and relinking. See [third-party notices](THIRD_PARTY_NOTICES.md).

Copyright © 2026 Humble Meteor Studio. The player is free software under GPL version 3 or later and comes without warranty.
