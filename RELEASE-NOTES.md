# VideoNest System 3.0.0

Build 19 · Apple silicon · macOS 27 or later · GPL-3.0-or-later

## Release candidate 3

- Start the first skip immediately and combine rapid repeats for the built-in WebM and MKV decoder. A new file, pause or manual seek takes priority over a queued repeat.
- Import saved Preview positions from a single read-only snapshot and check each recording against its original folder.
- Keep the test profile separate from the production upgrade. Verify existing ratings, sessions and settings when upgrading from 2.2.0.

## Release candidate 2

- Open the selected recording first in large camera folders. Keep mute and start-paused behavior consistent when switching videos.
- Pause a tour with Space, preserve a locked view and step accurately during rapid input. Bookmarks and snapshots follow the displayed view.
- Recheck changed originals before saving and keep review data linked across disk reconnects on supported volumes.
- Reduce double edges and exposure changes near the lens seams. Nearby objects may still show stitching artifacts.

## What’s new since 2.2.0

- Open supported Insta360 ONE R originals alongside other videos. VideoNest identifies the pair automatically and shows it once.
- Look around, scrub, step one frame at a time, bookmark views, sample directions and export PNG images in one player.
- Rate and archive complete recordings, with confirmation and undo. Incomplete recordings have a separate warning.
- Retain the previous review database on upgrade. Import eligible preview decisions, positions and bookmarks on request.

See [camera format limits](FORMATS.md) for verified hardware and shooting modes.

## Existing review features

- Browse subfolders from the sidebar. Go up one level with ⌘↑ and use ⌘[ or ⌘] to move through recently visited folders. Your current video keeps playing while you browse.
- The sidebar follows additions, removals and renames in Finder. Search and folder counts update with the list.
- Choose **Start Review** to review all videos, continue with unrated videos or revisit **Review Again**. Include subfolders when you want to cover a larger archive.
- Use the sidebar or press **K** for Keep, **R** for Review Again, **X** for Remove Later, **S** to skip or **U** to clear a rating. Use **⌘Z** to undo. Adjust the shortcuts in **Settings → Review**.
- Turn on **Play samples** to see excerpts and pause for a decision. Revisit skipped videos and rating groups from the summary.
- To return to a review later, enable **Resume folders paused at the last position** in **Settings → Review**. Ratings and saved sessions stay on your Mac.

**Remove Later is a rating.** Archive and Move to Trash are separate actions that move original files.

## Before updating

Keep **Allow Compatibility Playback** enabled for the extended formats. VideoNest uses the media frameworks on your Mac and a limited FFmpeg helper. You do not need a separate player or codec pack.

WMV and ASF support depends on the tracks inside. The release excludes Windows Media Video 1–3, WMA, DivX 3 and a separate VP9 decoder. HEVC requires direct macOS playback. HEVC in MKV, DTS, Dolby TrueHD and Atmos passthrough remain unsupported. See [format support](FORMATS.md).

The app is locally signed and has not been notarized by Apple. Read the [installation guide](INSTALLATION.md) before first launch. The version is part of the filename. After testing 3.0.0, you can remove the older app from Applications.

## Source and verification

Compare the download with SHA256SUMS. The accompanying source ZIP contains the player, FFmpeg 8.0.4 source archive, local patches, helper, licenses, tests and instructions for rebuilding and relinking. See [third-party notices](THIRD_PARTY_NOTICES.md).

Copyright © 2026 Humble Meteor Studio. The player is free software under GPL version 3 or later and comes without warranty.
