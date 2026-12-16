# VideoNest System

**3.1.0 · Build 22** · Apple silicon · macOS 27 or later · [GPL-3.0-or-later](LICENSE)

Review a folder of local videos on your Mac. Move between clips with the arrow keys, step through a paused shot and compare possible duplicates. Quick Review plays short samples from different points in a video. Ratings, folder sessions and the optional index stay on the Mac.

[Published releases for Mac](https://github.com/humble-meteor-studio/VideoNest-System/releases)

The app is locally signed and has not been notarized by Apple. macOS may block the first launch. Read the installation guide before opening the app.

[Installation](INSTALLATION.md) · [Formats](FORMATS.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md)

## Getting started

Open a movie or folder from File. Try a copy first. **Archive and Move to Trash affect the original files.** Archive creates a subfolder beside the selected video if needed. You can change its name and shortcut in Settings.

| Action | Default shortcut |
| --- | --- |
| Previous or next file in the playing queue | ↑ or ↓ |
| Go up one folder or open the selected folder | ⌘↑ or ⌘↓ |
| Back or forward through visited folders | ⌘[ or ⌘] |
| Play or pause | Space |
| Jump while playing | ← or → |
| Step one frame while paused | ← or → |
| Toggle full screen | Double-click the video |
| Zoom | Pinch or ⌘+ and ⌘− |
| Pan when zoomed | Two-finger scroll |
| Archive | A |
| Move to Trash | ⌘⌫ |

For the most predictable playback use H.264 and AAC in MP4. The app uses macOS playback first. A limited FFmpeg helper handles selected Xvid and DivX AVI files with B pictures and VP8 video with one visible picture per frame in WebM or MKV. The player also supports selected MKV files with H.264 and FLAC. Selected MKV files with HEVC Main or Main 10 (4:2:0) and mono or stereo AAC-LC or no audio play directly from their original tracks using Apple hardware decoding. Other compatible tracks can be read through a local virtual movie or repackaged into a temporary file. Check [format support](FORMATS.md) before relying on an archive of older files.

### Browse folders

Move the pointer to the left edge. Click a folder to browse it, the up arrow to go up one level or the folder name to jump to an ancestor. The sidebar lists immediate subfolders above the files. The sidebar updates file and folder names, counts and search results automatically when you add, remove or rename items in Finder. If you remove the playing video, the next matching file opens paused, or the previous one if you were at the end. A folder can be opened even when it contains only other folders.

Browsing leaves the current playback queue intact until you select a file. While browsing another folder, click the current filename below the list to return to the playing queue. Archive and Move to Trash are disabled while browsing a separate list.

In **Settings → Sidebar**, choose whether to show subfolders, include the archive folder, include videos from deeper levels, remember the last position in up to 64 folders for this session, or start a file on entering a folder. Hidden entries, packages and symbolic links are skipped by the browser. The optional library index is separate.

### Review videos

Open the sidebar and choose **Start Review**. Choose **Review All Videos** to revisit the full list, **Continue Unreviewed** to focus on unrated videos or **Review Again** to revisit that rating. Turn on **Include subfolders** to expand the selection. Audio-only files are excluded.

Click a decision in the sidebar or use its shortcut. You can change the keys in **Settings → Review**. The sidebar shows your assigned keys.

| Default | Decision | Effect |
| --- | --- | --- |
| K | Keep | Mark the video for keeping. |
| R | Review Again | Set it aside for another look. |
| X | Remove Later | Flag it for a later decision. The file stays in place. |
| S | Skip | Set it aside for this pass without changing its rating. |
| U | Clear Rating | Return the video to Unreviewed. |
| ⌘Z | Undo | Reverse the latest undoable action. |

**Ratings never move or delete files.** Archive and Move to Trash remain separate file actions. Wait for the first picture before rating. Turn off **Advance after rating** to stay on the same video. **Play samples** plays excerpts and pauses for your decision. Videos below the configured minimum duration play in full. You can also use Quick Review independently outside Review Mode.

Choose a group during review or from the summary to revisit its videos. **Skipped** lets you return to deferred videos. A completed first pass can still have videos marked Review Again or Remove Later.

Ratings stay on this Mac. To save review progress between visits, enable **Settings → Review → Resume folders paused at the last position**. Open the folder to resume an active review paused. After **End Review**, use **Start Review** to reopen a saved session or summary. Opening a specific video always takes priority. You can clear history and ratings separately.

## Review original ONE R recordings

Open a folder, drag files into VideoNest or select either lens file in Finder. VideoNest recognizes supported Insta360 ONE R files automatically. A folder with one MP4, one AVI, two matching INSV originals and their optional preview shows **three videos**. Use ↑ and ↓ to browse them in the same window, including in full screen.

In larger camera folders, opening a single recording prioritizes that recording while the rest of the list is verified. Wait for the scan to finish before checking totals. **Start new files paused** and mute apply across ordinary and camera videos.

Keep both lens files in the same folder with their original camera names. The **360°** menu appears for camera recordings. If copying is incomplete, check **Needs Attention** and try again once both files have arrived. See [supported combinations and limits](FORMATS.md).

| Action | Control |
| --- | --- |
| Look around or change the field of view | Drag or scroll with two fingers. Pinch or press ⌘+ or ⌘−. Use ⌘0 to reset. |
| Select 360° View, Dual View, Panorama or Little Planet | ⌘1 through ⌘4 |
| Inspect an overview | Click a detail once to pause and open it in 360° View. Double-click to toggle full screen. |
| Return to a precise frame and direction | Press ⌘D, then choose a bookmark from **View → 360° View**. |
| Compare directions across recordings | Use **Lock Direction** for this session. It takes precedence over **Remember View**. |
| Sample a recording | Choose **Guided Tour** or **Slow Pan**. Press Space to pause or skip to continue normal playback. Tour movements leave your locked direction unchanged. |
| Save the view | Use ⇧⌘S to save a PNG or ⇧⌘C to copy it. A contact sheet captures four directions at up to five times. |

Bookmarks and PNG snapshots use the frame and view last displayed from the originals. Wait for a sharp frame after scrubbing. Bookmarks also remember motion smoothing. If a lens file changes, VideoNest checks the pair again before saving.

One decision applies to the whole recording. **Remove Later** is a rating. **Archive** moves the verified originals and optional preview after confirmation. Check the names and destination first. Trash requires a verifiable recovery path. If unavailable, use Archive or Remove Later. Undo a move with ⌘Z before quitting. If a move was interrupted, check each listed location. VideoNest will not replay the move. Duplicate searches skip camera groups.

For previous test builds, open a folder of verified recordings and choose **Review → Import Preview Data…**. This imports matched camera recordings in the selection and ordinary video ratings and folder positions across the entire Preview database. Check matched, missing and conflicting entries. Existing decisions take priority. You can repeat the import. See [local storage and rollback](PRIVACY.md).

## Build and test

Use an Apple silicon Mac with macOS 27 or newer, Swift 6 and the macOS 27 SDK or newer. From a fresh checkout or the extracted source directory, run the following.

```sh
./Tests/run.sh
./build.sh
./Tests/Audit.sh "outputs/VideoNest System 3.1.0.app"
```

The default build creates the release configuration. Its [decoder inventory](Decoder/release.txt) is checked during the build and audit. The optional developer profile has a separate inventory. Its results do not describe the release download.

The build compiles a limited FFmpeg helper from the included source archive without downloads. Swift Package Manager compiles the executable, then the script adds the icon, notices and license and applies a local signature. It stops if the destination exists. To use a different destination, pass an unused path ending in .app to build.sh and audit that same path. The Swift source for the icon is included in Brand.

Run `./Tests/run.sh` to check bounded file-cache hints, local file boundaries, subtitle handling, media headers, MPEG timing policy, Matroska audio grouping, display geometry, AVI sample layout and invalid packets. The audit checks the app inventory, platform, signature, library paths, document roles and bundled notices. For the folder navigation and playback continuity checks, run `./Tests/FolderNavigation.sh /path/to/sample.mp4` with a local clip at least four seconds long. For a playback check, use a copy of a known local MP4, seek forward and back, pause, step and switch files. See [installation](INSTALLATION.md) for a clean-machine test.

For a repeatable, muted playback test, pass local constant-frame-rate test clips with sound and more than three seconds of material to `./Tests/PlaybackProfiles.sh`. The test uses the player to seek to 78% and back to 12%, checks decoded pictures and verifies both step directions at one second. For directly playable HEVC MP4 or MOV clips the test also checks that the original file is the playback source. Use a graphical macOS session with access to the system decoders. See [decoder build and test instructions](Decoder/README.md).

In a graphical macOS session, run `./Tests/WindowLayout.sh` to verify that opening an unsupported MKV and then a playable file preserves the window size and position at both default and minimum sizes. The test creates its own media.

For the HEVC-in-MKV integration tests, run `VN_EXTENDED=1 ./Tests/HEVCPlayback.sh /path/to/ffmpeg` on a Mac with hardware HEVC decoding. A separate local FFmpeg with libx265 creates test media and reference checksums only. The test checks the picture against the audio renderer clock, including a delayed soundtrack, seeking, frame stepping, end-of-file restart and file switching. It does not measure speaker latency.

### Review regression tests

Use a local MP4 test clip lasting 4 to 12 seconds. The workflow and sample checks use temporary copies and isolated review storage.

```sh
./Tests/ReviewWorkflow.sh /path/to/sample.mp4
./Tests/ReviewSamples.sh /path/to/sample.mp4
./Tests/ReviewStorage.sh --benchmark
```

The optional benchmark uses 10,000 temporary empty files to measure identity scanning. It also measures in-memory rating and list changes separately from video decoding and rendering.

### Skip regression tests

See [Skip timing](Decoder/README.md#skip-timing) for the muted playback test and the synthetic fixtures for MPEG program streams, transport streams and other playback paths. Use the release helper for the standard sample set.

## License

Copyright © 2026 Humble Meteor Studio. You may redistribute and modify this software under the GNU General Public License, version 3 or any later version. It comes without warranty to the extent allowed by law. See [LICENSE](LICENSE) and [component notices](THIRD_PARTY_NOTICES.md).

### Camera regression checks

The Swift package includes the Nest360 engine. Use the build script to bundle its Metal shader. Use `./build.sh --candidate` and `./Tests/Audit.sh --candidate "outputs/VideoNest System 3.1.0 Local Test.app"` for isolated testing without registering document handlers.

Use `./Tests/ProductionUpgrade.sh /path/to/trusted-2.2.0-source` to test an isolated production-profile upgrade, relaunch and rollback. The harness compiles both versions, creates sample history and ratings in a temporary home and loads test settings from a private preferences fixture. It never needs a live user profile.

Run `bash Tests/Camera/seam.sh` to check moving edges and exposure across the blend. Run `./Tests/CameraQueue.sh` for synthetic grouping cases. With local ONE R test footage, pass the fixture folder to that script to cover grouped selections and live updates. For end-to-end testing, use `./Tests/MixedPlayback.sh helper silent.mp4 silent.avi lens00.insv log-directory`. Supply the actual camera filename including its original role and an existing writable test directory on a local disk. The test copies the three members, switches to full screen and exercises file actions only in the temporary folder. Keep private recordings outside the source tree. Repeat these checks when changing routing, presentation, review or file operations.
