# VideoNest System

**3.3.0 · Build 31** · Apple silicon · macOS 27 or later · [GPL-3.0-or-later](LICENSE)

Review a folder of local videos on your Mac. Move between clips with the arrow keys, step through a paused shot and compare possible duplicates. Quick Review plays short samples from different points in a video. Ratings, folder sessions and the optional index stay on the Mac.

[Published releases for Mac](https://github.com/humble-meteor-studio/VideoNest-System/releases)

The app is locally signed and has not been notarized by Apple. macOS may block the first launch. Read the installation guide before opening the app.

[Installation](INSTALLATION.md) · [Formats](FORMATS.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md)

## Getting started

Choose **Open Files…** or **Open Folder…** on the start screen, or drop files or a folder on the player. **File → Open…** (⌘O) accepts files and folders. **File → Open Folder…** (⌥⌘O) opens a folder picker. Try a copy first. **Archive, Move to Trash and Remove in Duplicate Review affect original files.** Archive creates a subfolder beside the selected video if needed. You can change its name and shortcut in Settings.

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

The floating controls work the same way for regular video, HEVC in MKV and 360° recordings. Use the buttons either side of Play to jump by the interval in Settings, or pause to step one frame at a time. Drag the timeline to see frames as you move. Swipe horizontally with two fingers over the video or the controls to scrub. Lift your fingers to resume if the video was playing. When zoomed in or watching 360° video, swipe over the controls to scrub and over the video to pan.

Drag the handle at the top or any empty space on the panel to move it. Its position follows you between files until you quit. Double-click the handle to reset it. Volume appears for files with sound. Playback speed, AirPlay and Picture in Picture appear when supported. The panel hides after three seconds of inactivity.

Move the pointer to the bottom edge of the window or full screen to reveal the bottom bar. Like the sidebar, it slides away one second after the pointer leaves it. To keep it open, select **Settings → General → Keep the bottom bar visible**.

For the most predictable playback use H.264 and AAC in MP4. The app uses macOS playback first. A limited FFmpeg helper handles selected Xvid and DivX AVI files with B pictures and VP8 video with one visible picture per frame in WebM or MKV. The player also supports selected MKV files with H.264 and FLAC. Selected MKV files with HEVC Main or Main 10 (4:2:0) and mono or stereo AAC-LC or no audio play directly from their original tracks using Apple hardware decoding. Other compatible tracks can be read through a local virtual movie or repackaged into a temporary file. Check [format support](FORMATS.md) before relying on an archive of older files.

### Right-click a video

Right-click or Control-click the picture in a window or in full screen. Playback continues while the menu is open. Use the configured skip interval during playback or step through individual frames while paused. Available actions depend on the clip. Choose tracks, save a frame, check video health or reveal the file in Finder. On ONE R recordings, the menu offers 360° views and bookmarks.

- **Rename…** keeps the extension. **Move to Folder…** moves the video on the same volume. Separate subtitles stay in place with their original names. Press **⌘Z** to undo a move or rename. These two commands are unavailable for grouped camera originals.
- In Review, rate or skip the current video from the top of the menu. **Remove Later** is a rating. **Move to Trash** moves the file immediately.
- In Duplicate Review, right-click the picture you want to act on, even if the other picture is selected. Choose which side to view or hear. **Mark for Cleanup** stages a decision. **Move A to Trash** or **Move B to Trash** acts on that side immediately, subject to the same safeguards as **Remove**.

### Check for damage

Open **File → Video Health Check…** or click the pulse icon in the sidebar. Choose **Check Current**, **Check List** or **Check Folder…**. Turn on **Include Subfolders** before choosing a folder to check its descendants too. The folder check uses the sidebar archive setting. Choose **Run in Background** to keep watching. Reopen the sheet for progress or to cancel.

The sidebar shows a status on each regular video. A bandage or a **Partial recovery** notice during playback means VideoNest has found a way to play the recording. Run **Check Current** for a full decode check.

| Status | Meaning |
| --- | --- |
| Healthy | The checked tracks decoded without reported errors. Visual glitches may still be present. |
| Recoverable | VideoNest can correct the detected issue without known picture or sound loss. |
| Partially recoverable | A copy is possible, but frames may be held or audio may have gaps. |
| Damaged | The check detected damage and could not verify a repair. |
| Unsupported | The check cannot examine this combination of tracks. Playback may still work. |
| Unchecked | No conclusive result is available for this file. |

Choose **Needs attention** to review problems. Select a row to see the details. Orange marks on the timeline show known gaps. For the active video, choose **Jump** to start just before a gap. **Open Selected** opens the selected videos for review. Results stay in memory until you clear them, start a new list or folder check, or quit. Checking one video updates its own result.

### Save a repaired copy

If VideoNest recovers an interrupted H.264 recording, choose **File → Save Repaired Copy…** or click the bandage in the bottom bar. Check the duration, frame counts and audio timing, then choose a new name and location. The suggested name adds **(Repaired)**. Allow space for a full copy. You can cancel during copying or verification.

VideoNest checks the result with macOS before saving it. The original stays unchanged. Check the copy in QuickTime Player around any damaged sections. Missing pictures and sound cannot be recreated. See [recovery limits](FORMATS.md#recovery-for-interrupted-h264-recordings).

For several copies, open **Video Health Check**, choose **Can repair** and click **Select Repairable** or Command-click individual rows. Choose **Repair Selected**, pick a destination folder and confirm. Existing files are preserved by numbering new copies. If a repair fails, the remaining files are still processed. Canceling keeps completed copies.

### Browse folders

Move the pointer to the left edge. Click a folder to browse it, the up arrow to go up one level or the folder name to jump to an ancestor. The sidebar lists immediate subfolders above the files. The sidebar updates file and folder names, counts and search results automatically when you add, remove or rename items in Finder. If you remove the playing video, the next matching file opens paused, or the previous one if you were at the end. A folder can be opened even when it contains only other folders.

Browsing leaves the current playback queue intact until you select a file. While browsing another folder, click the current filename below the list to return to the playing queue. Archive and Move to Trash are disabled while browsing a separate list.

In **Settings → Sidebar**, choose whether to show subfolders, include the archive folder, include videos from deeper levels, remember the last position in up to 64 folders for this session, or start a file on entering a folder. Hidden entries, packages and symbolic links are skipped by the browser. The optional library index is separate.

### Find duplicates

Open **Review → Find Duplicates…**. For a folder, choose **Include Subfolders** before clicking **Scan**. Expanding a single folder searches the full tree using your archive setting, even when the visible list is filtered. A list that already includes subfolders keeps its filters. An explicit selection of files stays within that selection. Compare the paths before deciding what to keep.

**Duplicate Review** keeps the results open while you work through the groups. Use **Open in Player** to inspect a file, then return to the same group. Under **Options**, choose whether to advance after a decision and whether to resume the review after restarting. **Clear Review** forgets this review without moving any videos or changing Review ratings.

1. **Check the match.** Exact copies are compared byte for byte. Turn on **Suggest similar videos** to also look for re-encodes, rotated or mirrored footage, excerpts and different intros. A percentage describes the samples that matched. Even a 100% visual match can have different scenes, audio or subtitles.
2. **Compare.** Exact copies and visual suggestions open side by side. Choose **A**, the split-view button or **B** to switch between one preview and both. Switch sound sources and inspect timing, tracks, resolution and health. The comparison covers their common timeline. Use the full player to inspect the ends or a file unavailable in the native preview. In a group of more than two videos, selecting another candidate replaces B.
3. **Remove one video now.** Click **Remove** on its row or press **X** for the selected file. This moves the file straight to the macOS Trash, including for visual matches. Check the row and any unique footage first. The last copy stays in place. When one file remains, VideoNest opens the next unreviewed group. With several files left, continue comparing that group. A failed operation leaves you on the same group. Press **⌘Z** to restore the file and return to the comparison during this session.
4. **Stage a batch.** Choose **Keep** for at least one file and **Mark** for the copies to move later. Choose **Confirm Group**. **Keep This Copy** stages other eligible exact copies for cleanup. **Keep All** and **Skip** leave the files alone. These decisions are separate from regular Review ratings.
5. **Review Cleanup** lists each proposed move with a copy to keep. Check the paths, particularly for visual matches. Confirm **Archive…** or **Move to Trash…** separately. Canceling stops the remaining work. Check the results for skipped or failed moves. **Undo Cleanup** restores the last batch while its undo record is available in this session. A conflict at the original path prevents overwriting. Follow any instructions to restore from Finder.

**Quick Picks** only applies to untouched exact groups. Keep copies in a chosen folder, on each drive or volume, or by modification date (ties kept). Drive detection falls back to volumes when uncertain. **Select Redundant Copies** keeps the first copy if there is no protected or preferred copy. Check the plan before moving. Quick Picks preserves copies with recognized external subtitles. **Protect Folder…** includes subfolders. Keep ratings and hard links block removal. A Keep decision in another group takes priority.

The app rechecks files, keepers and exact matches before moving. Separate subtitles stay where they are. Archive moves videos into the configured subfolder and frees no space. Trash may require Finder to restore files. Space estimates are upper bounds because storage can be shared.

| In Duplicate Review | Shortcut |
| --- | --- |
| Select file or switch A/B | Tab or Shift-Tab |
| Previous or next group | ↑ or ↓ |
| Keep, move immediately to Trash, skip group | K, X, S |
| Confirm group, undo decision or removal | Return, ⌘Z |
| Play or pause previews | Space |
| Step when paused, skip during playback | ← or → |
| Skip while paused | Shift-← or Shift-→ |
| Exit enlarged comparison, go back or cancel work | Esc |

Visual suggestions use local samples, including up to 32 seconds of audio where available. Brief overlaps, very large collections and formats outside native macOS preview support can leave matches undetected. The visual index considers up to 4,096 prior references. Audio alone cannot identify a duplicate. Visual suggestions always require manual selection.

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
./Tests/Audit.sh "outputs/VideoNest System 3.3.0.app"
```

The default build creates the release configuration. Its [decoder inventory](Decoder/release.txt) is checked during the build and audit. The optional developer profile has a separate inventory. Its results do not describe the release download.

The build compiles a limited FFmpeg helper from the included source archive without downloads. Swift Package Manager compiles the executable, then the script adds the icon, notices and license and applies a local signature. It stops if the destination exists. To use a different destination, pass an unused path ending in .app to build.sh and audit that same path. The Swift source for the icon is included in Brand.

Run `./Tests/run.sh` to check bounded file-cache hints, local file boundaries, subtitle handling, media headers, MPEG timing policy, Matroska audio grouping, display geometry, AVI sample layout and invalid packets. The audit checks the app inventory, platform, signature, library paths, document roles and bundled notices. For the folder navigation and playback continuity checks, run `./Tests/FolderNavigation.sh /path/to/sample.mp4` with a local clip at least four seconds long. For a playback check, use a copy of a known local MP4, seek forward and back, pause, step and switch files. See [installation](INSTALLATION.md) for a clean-machine test.

For a repeatable, muted playback test, pass local constant-frame-rate test clips with sound and more than three seconds of material to `./Tests/PlaybackProfiles.sh`. The test uses the player to seek to 78% and back to 12%, checks decoded pictures and verifies both step directions at one second. For directly playable HEVC MP4 or MOV clips the test also checks that the original file is the playback source. Use a graphical macOS session with access to the system decoders. See [decoder build and test instructions](Decoder/README.md).

In a graphical macOS session, run `./Tests/WindowLayout.sh` to verify that opening an unsupported MKV and then a playable file preserves the window size and position at both default and minimum sizes. The test creates its own media.

Run `./Tests/TrashFocus.sh /path/to/ffmpeg --fullscreen` to check keyboard focus after Move to Trash and Undo. The foreground test uses three generated clips, moves a test clip to the Trash and restores it. Omit `--fullscreen` to test windowed playback.

Run `./Tests/VideoMenu.sh /path/to/ffmpeg` in a graphical session to test the player menu in an isolated profile. The test briefly takes focus. Set `VN_MENU_FULLSCREEN=1` for a full-screen round trip or `VN_OPEN_PANEL=1` to open and cancel both system pickers using the regular macOS home directory. Add a path to a ONE R lens 00 file to include the 360° menu. Run `./Tests/FileActions.sh /path/to/ffmpeg` to check rename, move and undo with disposable files.

Run `./Tests/PlayerTransport.sh /path/to/ffmpeg` to check the shared controls with synthetic MP4 and MKV clips. Use FFmpeg with libx264 and libx265. Set `VN_CONTROLS_UI=1` to run a separate transparent-window test that drags the actual controls and checks decoded frames before release. To include a camera recording, append the path to its original ONE R lens 00 file. Keep both matching originals together and use a recording of at least four seconds.

For the HEVC-in-MKV integration tests, run `VN_EXTENDED=1 ./Tests/HEVCPlayback.sh /path/to/ffmpeg` on a Mac with hardware HEVC decoding. A separate local FFmpeg with libx265 creates test media and reference checksums only. The test checks the picture against the audio renderer clock, including a delayed soundtrack, seeking, frame stepping, end-of-file restart and file switching. It does not measure speaker latency.

### Repair regression tests

Run `./Tests/VideoHealth.sh /path/to/ffmpeg` for the six health states and `./Tests/HealthWorkflow.sh /path/to/ffmpeg` for the sheet, timeline, filters, source changes and batch repair.

Run `./Tests/RepairExport.sh --fixtures /path/to/ffmpeg` with a development FFmpeg executable. To check local recordings, run `./Tests/RepairExport.sh --export /path/to/new-folder file1.mp4 file2.mp4`. Use `--verify` with the same arguments to check existing copies. Keep personal recordings and results outside the source tree.

### Duplicate Review regression tests

Run `./Tests/DuplicateFolders.sh`, `./Tests/DuplicateReview.sh` and `./Tests/DuplicateCleanup.sh` for scope, decisions, resume and restoration. Pass a test FFmpeg executable as the first argument to `./Tests/DuplicateMatching.sh`, `./Tests/DuplicateComparison.sh` and `./Tests/DuplicateUI.sh` for synthetic matching, synchronized playback and keyboard navigation. To also test direct removal, pass `--trash` after the FFmpeg path to `./Tests/DuplicateUI.sh`. This moves generated test videos into the macOS Trash and restores them. Run `./Tests/WindowLayout.sh` for edge panels.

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

The Swift package includes the Nest360 engine. Use the build script to bundle its Metal shader. Use `./build.sh --candidate` and `./Tests/Audit.sh --candidate "outputs/VideoNest System 3.3.0 Local Test.app"` for isolated testing without registering document handlers.

Use `./Tests/ProductionUpgrade.sh /path/to/trusted-2.2.0-source` to test an isolated production-profile upgrade, relaunch and rollback. The harness compiles both versions, creates sample history and ratings in a temporary home and loads test settings from a private preferences fixture. It never needs a live user profile.

Run `bash Tests/Camera/seam.sh` to check moving edges and exposure across the blend. Run `./Tests/CameraQueue.sh` for synthetic grouping cases. With local ONE R test footage, pass the fixture folder to that script to cover grouped selections and live updates. For end-to-end testing, use `./Tests/MixedPlayback.sh helper silent.mp4 silent.avi lens00.insv log-directory`. Supply the actual camera filename including its original role and an existing writable test directory on a local disk. The test copies the three members, switches to full screen and exercises file actions only in the temporary folder. Keep private recordings outside the source tree. Repeat these checks when changing routing, presentation, review or file operations.
