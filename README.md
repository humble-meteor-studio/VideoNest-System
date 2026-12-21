# VideoNest 10.2.0 · Build 86

**Video playback, media management & multitrack editing**

Play videos and 360° footage, find duplicates and rate your takes. Trim a single clip in Quick Edit or bring your favorite takes into Studio to edit video, mix audio and add titles and captions on a multitrack timeline. Export a finished movie or share a cut for review.

Apple silicon · macOS 27 or later · [GPL-3.0-or-later](LICENSE) · [Release notes](RELEASE-NOTES.md) · [User guide](Manual/index.html)

**Before upgrading from build 61**, finish exports and back up your complete production profile, preferences, projects and media. New delivery receipts and projects can require a newer reader. Follow the [upgrade and rollback instructions](INSTALLATION.md#upgrading-from-an-earlier-version). VideoNest uses the production profile and is signed locally (ad hoc) without Apple Developer ID or Apple notarization.

See the [shared design guidelines](DESIGN.md) and [Amber Gold checks](TESTING.md#amber-gold).

Choose **Help → Help for This Workspace** to find instructions for the current tool or dialog. **Help → VideoNest User Guide** opens the [offline guide](Manual/index.html) with 49 articles, 274 sections and 90 illustrations. Start with [a five-second trim](Manual/index.html#first-trim) or [a two-shot movie](Manual/index.html#first-movie). See [project compatibility](PROJECTS-8.0.md) for existing projects and test profiles or [build from source](#build-and-test).

[Edit guide and shortcuts](EDIT-GUIDE.md) · [Release notes](RELEASE-NOTES.md) · [Changes](CHANGELOG.md) · [Test scope](TESTING.md) · [Components](SBOM.md) · [Formats](FORMATS.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md)

## Project Presets & Production Templates

Choose **New Project… → From Preset** to search 18 frame sizes and 12 production templates. The [setup guide](EDIT-GUIDE.md#production-templates) lists the starting tracks, workspace and export choice for every template. Automatic still matches the first supported clip.

## From Watch to a finished movie

- **Watch** opens files or a folder from the picture. The player can prepare the next eligible local movie. Wait for the new picture before choosing a file action. After the Mac switches audio outputs, check the device and press Space to resume.
- **Clean Up** compares files and finds damaged recordings. **Review** keeps ratings separate from file moves. Check the names and subtitle destinations before moving originals. Rescan changed duplicate groups.
- **Quick Edit** trims one video. Scrub with two fingers and replay the selection before [saving a five-second copy](Manual/index.html#first-trim).
- **Studio** shows recent projects, or a silent sample timeline if history is empty or hidden and space permits. Drag the playhead and toggle Effects. Choose **New Project…** for your own film.
- Follow the [five Studio stages](Manual/index.html#studio) from Media through Edit, Enhance, Check and Export. Use [source search](Manual/index.html#sources), [multicam](Manual/index.html#assembly), [picture effects](Manual/index.html#effects) and [Audio Studio](Manual/index.html#audio). Run [Quality Control](Manual/index.html#check), [collect comments offline](Manual/index.html#deliver-send-a-local-review-copy-and-collect-timed-comments) and [verify finished movies](Manual/index.html#finished).
- Use **View → Displays** for [a separate picture or panel](Manual/index.html#displays). Press ⌘, for Settings and ⌘F there to search across categories. See the [keyboard reference](Manual/index.html#shortcuts).

## Project Manager and media protection

Open **Studio → Project Manager** or choose **Project → Project Manager…** from the editor. Use **Save As…** to create a new project file and preserve the earlier version. See [document versions and recovery](PROJECTS-8.0.md). A project file usually references the original recordings. Back up the media separately.

In **Settings → Media Protection**, enable **Protect media used in older projects** to read earlier local registrations and queue journals, including known development profiles through 10.2 build 86, before moving files. Use **Add Project Folders…** to check Studio, Quick Edit and portable projects directly inside selected folders. This includes sources needed for the previous Studio revision. Add subfolders separately. If a folder is disconnected or the index is incomplete, reconnect the originals and check again. Unregistered documents elsewhere are outside this check.

## Graphite Home

Use ↑ and ↓ to choose a task and Return to start it. The four controls at the bottom stay in place. **New Project…** (⌘N) opens [project setup](EDIT-GUIDE.md#start-in-studio). Start empty or add media, choose a timeline format and create a project in Studio. **Open Project…** (⇧⌘O) opens an existing edit. Drop a single `.vnedit` separately from media. In Finder, use **Open With → VideoNest** for supported movies, audio and .vnedit projects.

| Task | Start here | What happens next |
| --- | --- | --- |
| Watch | Drop videos or a folder | Play the selection with the usual player controls. |
| Clean Up | Choose Find Duplicates or drop a folder | Verify the scope and Include Subfolders before scanning. Video Health checks for damage. Archive Library opens the catalog. |
| Review | Choose or drop a folder | Rate clips. Use **Create Project from Kept Videos…** to bring the full Keep selection into Studio. |
| Quick Edit | Choose or drop one supported video | Trim it and export a copy, or use **Project → Continue in Studio…** when eligible. |
| Studio | Start a new project or resume an edit | Use the options menu for recovery, templates and Scene Collection. |

Choose **File → Home** (⇧⌘H) from the player. **Back to Player** or Esc returns to the paused queue. Use **Resume folders paused** in Settings to resume a review after restarting. The eye hides Home history, including names. Remove a recent entry using its context menu. This leaves the project file in place.

## From scenes to a cut

- Arrange named scenes from different folders in a strip of numbered stills. Preview a range before opening it in Edit.
- Work in a resizable workspace with track controls, a shared Inspector and Mixer area, and a view that hides both sidebars.
- Use Match Frame to inspect the original picture. Compare another source and replace one eligible cutaway without moving sound or the next edit.
- Step between picture cuts, trim either edge and check the number of files, running time, audio and known blockers before export.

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

Move the pointer to the bottom edge of the window or full screen to reveal the bottom bar. Set the hide delay under **Settings → Appearance**. To keep it open, select **Settings → Appearance → Keep the bottom bar visible**.

For the most predictable playback use H.264 and AAC in MP4. The app uses macOS playback first. A limited FFmpeg helper handles selected Xvid and DivX AVI files with B pictures and VP8 video with one visible picture per frame in WebM or MKV. The player also supports selected MKV files with H.264 and FLAC. Selected MKV files with HEVC Main or Main 10 (4:2:0) and mono or stereo AAC-LC or no audio play directly from their original tracks using Apple hardware decoding. Other compatible tracks can be read through a local virtual movie or repackaged into a temporary file. Check [format support](FORMATS.md) before relying on an archive of older files.

### Right-click a video

Right-click or Control-click the picture in a window or in full screen. Playback continues while the menu is open. Use the configured skip interval during playback or step through individual frames while paused. Available actions depend on the clip. Choose tracks, save a frame, check video health or reveal the file in Finder. On ONE R recordings, the menu offers 360° views and bookmarks.

- **Rename…** keeps the extension. **Move to Folder…** moves the video on the same volume. Separate subtitles stay in place with their original names. Press **⌘Z** to undo a move or rename. These two commands are unavailable for grouped camera originals.
- In Review, rate or skip the current video from the top of the menu. **Remove Later** is a rating. **Move to Trash** moves the file immediately.
- In Duplicate Review, right-click the picture you want to act on, even if the other picture is selected. Choose which side to view or hear. **Mark for Cleanup** stages a decision. **Move A to Trash** or **Move B to Trash** acts on that side immediately, subject to the same safeguards as **Remove**.

### Check for damage

Open **File → Video Health Check…** or click the pulse icon in the sidebar. Choose **Check File…** when no video is selected, **Check Current**, **Check List** or **Check Folder…**. Turn on **Include Subfolders** before choosing a folder to check its descendants too. The folder check uses the sidebar archive setting. Choose **Run in Background** to keep watching. Reopen the sheet for progress or to cancel.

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

In **Settings → Files & Folders**, choose whether to show subfolders, include the archive folder, include videos from deeper levels, or start a file on entering a folder. **Settings → General → Remember folder position** keeps your place for this session. Hidden entries, packages and symbolic links are skipped by the browser. The optional library index is separate.

### Visual Review

Open a folder or a list of files, then choose **Review → Visual Review…** (⇧⌘G). You can also right-click the video. Use **Browse** to open another folder, include subfolders, change sort order or run a health check. For indexed folders, choose **Browse → Archive Library…**, update the index and open the results. Check the library exclusions and archive setting before scanning.

Search filenames or open **Smart Filters**. The slider changes tile size. Each tile shows the rating and known health status. **Unchecked** means there is no conclusive check. A missing preview alone says nothing about damage. Open the player or use **Video Health Check…** to investigate.

| In the grid | Action |
| --- | --- |
| Click a tile or use the arrow keys | Select a video |
| Hover and move horizontally | Preview silently or inspect a position |
| Space or Shift-← / Shift-→ | Start or pause the preview, or scrub the selected tile |
| Return or double-click | Open the video in the player |
| K / R / X | Keep / Review Again / Remove Later |
| S / U | Skip without changing the rating / Clear Rating |
| Esc | Return from the player to the grid, or leave the grid |

The grid shows your assigned Review keys. **X rates a file in Review and toggles a cleanup mark in Duplicate Review. Neither shortcut moves a file.** Wait for the selected tile to load before rating. On return, the grid keeps your selection, scroll position, search and filters for the same queue. If a file disappeared, check the new selection before acting.

#### Find a scene and save a bookmark

Select a regular video and click **Storyboard**. Choose 12, 24 or 48 samples. Short intervals can show fewer. Scenes between samples may be missed. Click a sample or a time to open it in the player. Esc closes Storyboard without seeking.

Move the slider and choose **Set Start** or **Set End** to sample a smaller interval. Right-click a sample for **More Samples Here** or **Use Time for Bookmark**. Enter a name, click **Save Bookmark** and use **Bookmarks** to jump back or delete an entry. VideoNest checks the file before using saved times. Camera recordings have their own direction-aware bookmarks.

#### Move flagged videos and restore files

1. Choose **Clean Up…** in the grid or **Review → Review Cleanup & History…**. Check totals for the current list and review **Remove Later** candidates by folder. Video size totals exclude subtitles.
2. Select just the files you intend to move. Use **Review** to inspect a file. **An ordinary video can be your only copy.** Protected, linked, changed and grouped camera originals can be excluded. If the list changes, refresh before confirming.
3. Choose **Archive Selected…** or **Move to Trash…**, check each source, destination and subtitle, then confirm. Archive moves files into a subfolder and frees no space. **Move matching SRT subtitles** can move unambiguous SRT files with an archived video. Trash leaves separate subtitles in place. **Stop** cancels remaining work. Check the outcome for each file.
4. Open **Move History** in the same profile, even after restarting. Choose **Restore…** for a file or **Restore Group…** for eligible files in a batch. Verify the paths and confirm. VideoNest checks identities and leaves occupied names alone. Reconnect missing disks and refresh. Check Finder if a move was interrupted or the Trash location cannot be verified. Emptying Trash can make recovery impossible.
5. **Clear History…** removes the local move records. The files stay where they are. [Storage and retention](PRIVACY.md) explains what the history contains.

Move History includes recorded Duplicate Review operations. Ordinary player file actions and grouped camera moves have separate undo rules.

### Find duplicates

Open **Review → Find Duplicates…**. For a folder, choose **Include Subfolders** before clicking **Scan**. Expanding a single folder searches the full tree using your archive setting, even when the visible list is filtered. A list that already includes subfolders keeps its filters. An explicit selection of files stays within that selection. Compare the paths before deciding what to keep.

**Duplicate Review** keeps the results open while you work through the groups. Use **Open in Player** to inspect a file, then return to the same group. Under **Options**, choose whether to advance after a decision and whether to resume the review after restarting. **Clear Review** forgets this review without moving any videos or changing Review ratings.

1. **Check the match.** Exact copies are compared byte for byte. Turn on **Suggest similar videos** to also look for re-encodes, rotated or mirrored footage, excerpts and different intros. A percentage describes the samples that matched. Even a 100% visual match can have different scenes, audio or subtitles.
2. **Compare.** Exact copies and visual suggestions open side by side. Choose **A**, the split-view button or **B** to switch between one preview and both. Switch sound sources and inspect timing, tracks, resolution and health. The comparison covers their common timeline. Use the full player to inspect the ends or a file unavailable in the native preview. In a group of more than two videos, selecting another candidate replaces B.
3. **Remove one video now.** Click **Remove** on its row. This moves the file straight to the macOS Trash, including for visual matches. Check the row and any unique footage first. The last copy stays in place. When one file remains, VideoNest opens the next unreviewed group. With several files left, continue comparing that group. A failed operation leaves you on the same group. Press **⌘Z** to restore the file and return to the comparison during this session.
4. **Stage a batch.** Choose **Keep** for at least one file and **Mark** for the copies to move later. Choose **Confirm Group**. **Keep This Copy** stages other eligible exact copies for cleanup. **Keep All** and **Skip** leave the files alone. These decisions are separate from regular Review ratings.
5. **Review Cleanup** lists each proposed move with a copy to keep. Check the paths, particularly for visual matches. Confirm **Archive…** or **Move to Trash…** separately. Canceling stops the remaining work. Check the results for skipped or failed moves. **Undo Cleanup** restores the last batch while its undo record is available in this session. A conflict at the original path prevents overwriting. Follow any instructions to restore from Finder.

**Quick Picks** only applies to untouched exact groups. Keep copies in a chosen folder, on each drive or volume, or by modification date (ties kept). Drive detection falls back to volumes when uncertain. **Select Redundant Copies** keeps the first copy if there is no protected or preferred copy. Check the plan before moving. Quick Picks preserves copies with recognized external subtitles. **Protect Folder…** includes subfolders. Keep ratings and hard links block removal. A Keep decision in another group takes priority.

The app rechecks files, keepers and exact matches before moving. Separate subtitles stay where they are. Archive moves videos into the configured subfolder and frees no space. Trash may require Finder to restore files. Space estimates are upper bounds because storage can be shared.

| In Duplicate Review | Shortcut |
| --- | --- |
| Select file or switch A/B | Tab or Shift-Tab |
| Previous or next group | ↑ or ↓ |
| Keep, toggle cleanup mark, skip group | K, X, S |
| Confirm group, undo decision or removal | Return, ⌘Z |
| Play or pause previews | Space |
| Step when paused, skip during playback | ← or → |
| Skip while paused | Shift-← or Shift-→ |
| Exit enlarged comparison, go back or cancel work | Esc |

Visual suggestions use local samples, including up to 32 seconds of audio where available. Brief overlaps, very large collections and formats outside native macOS preview support can leave matches undetected. Fast search considers up to 4,096 prior references. **Deep Visual Scan** uses a private temporary SQLite index of all sampled groups and checks the best 24 candidates per orientation. It can take longer and use disk space. Cancel to stop. Neither mode guarantees an exhaustive match. Audio alone cannot identify a duplicate. Visual suggestions always require manual selection.

### Review videos

Open the sidebar and choose **Start Review**. Choose **Review All Videos** to revisit the full list, **Continue Unreviewed** to focus on unrated videos or **Review Again** to revisit that rating. Turn on **Include subfolders** to expand the selection. Audio-only files are excluded.

Click a decision in the sidebar or use its shortcut. You can change the keys in **Settings → Keyboard Shortcuts**. The sidebar shows your assigned keys.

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

Ratings stay on this Mac. To save review progress between visits, enable **Settings → General → Resume folders paused**. Open the folder to resume an active review paused. After **End Review**, use **Start Review** to reopen a saved session or summary. Opening a specific video always takes priority. You can clear history and ratings separately.

## Edit Video

For a single trim, open the movie, press **E**, set **In** and **Out**, preview the selection and press **⌘E**. Save to an unused name and choose **Return to Player**. You can export without naming a project.

For layers, linked sound or multiple sequences, use **Project → Continue in Studio…** on an eligible edit or **Open in Edit** in Scene Collection. See the [multitrack guide](EDIT-GUIDE.md) for recording, captions, color, proxies and the background queue. The original editor below keeps its own project and export rules.

Open a local movie and choose **Edit → Edit Video…**, right-click the picture or press **E**. A configured Review or Archive key takes priority. Playback pauses at the current position. Compatible MP4, MOV and M4V files open directly. For selected MKV, AVI, ASF, WMV or WebM inputs, enable **Settings → Playback → Play additional video formats** and allow space for a temporary copy. Check [tested combinations and limits](FORMATS.md#edit-video-and-audio-export).

### Select and arrange footage

- Drag the yellow handles or set **In** and **Out** at the playhead. **Set Times…** accepts seconds, `MM:SS` or `HH:MM:SS.mmm`. Enter `204` and `384` for exactly three minutes. The selection starts at In and ends just before Out. Use **Preview Selection** to check it.
- Expand **Precision Timeline** for zoom and, when available, an audio waveform. **Focus Trim** shows the boundary pictures side by side. The orange outline shows which boundary is active. Press Tab to switch sides and use ← or → to move that boundary by one source frame.
- **Trim** keeps the selection. **Cut** removes it from the timeline. **Split** divides a clip at the playhead. The original files stay intact.
- Use **Add Clips…** to extend the sequence. In the clip strip below the thumbnails, drag the center of a clip to reorder it or drag an edge to trim or extend it within its source. Right-click a clip to trim to the playhead, restore a source boundary or remove the clip.
- In **Clips, picture and sound**, crop, rotate, mirror, select a soundtrack, mute or choose **Save audio only**. Choose **Apply to Preview**. These settings apply to the whole sequence.
- In **Crop before rotation**, drag the box to move it or use its corners to resize it. Choose Free, 16:9, 9:16, 1:1 or 4:3. With mixed orientations check each **Preview source**. The crop uses the same relative coordinates for every clip.

### Keep several ranges

Set In and Out, then choose **Add Range** or press **M**. Open **Ranges** to select, update, reorder or remove up to 100 distinct intervals. To start a new interval beyond the previous Out, move the playhead and press I. Dragging a handle adjusts only that side of the current selection. Overlapping footage plays again in list order. Splitting or appending clips preserves marks. If a cut or another edit would shift the marked footage, VideoNest asks before clearing the marks. Undo restores the previous timeline and marks.

| Goal | Choose |
| --- | --- |
| Edit the marked footage as a new sequence | **Use as Timeline** replaces the timeline with the listed ranges and clears the marks. You can undo it. |
| Save one continuous copy in list order | **Save Joined…** |
| Save each range as a numbered file | **Save Separately…** for two or more ranges. Choose a folder with no conflicting names. Completed copies remain if you cancel. |
| Export only the current In and Out interval | **Export… → Save Selection…** or **Save Audio…** |

Open **Export…** to preview or save the active selection, joined ranges or separate files. Preview uses the planned framing, orientation and audio before encoding. The first exported clip can set a different canvas from the editing timeline. Check the confirmation for re-encoding, color depth, channel changes and omitted tracks.

Some variable-frame-rate clips can lose part of the last picture during encoding. If VideoNest reports that the picture ends early, it leaves the destination empty. Move Out by one frame, preview the new ending and try again. Previously completed copies in a batch remain available.

### Recover work after an interruption

Use **File → Recover Edit…** to choose a local draft by date. A draft saves editing decisions and source references. If the media is missing, choose **Save Offline Copy…** to protect those decisions in another folder. Reconnect the unchanged originals at their saved paths, then click **Retry**. Save the recovered edit as a project before closing it. Export needs accessible, matching originals.

Retry uses the edit you opened. If the project was replaced or deleted, save the open edit under a new name before closing it. A changed disk identifier can prevent reconnection even when the path looks the same. Keep the offline copy and the original media together until you can verify the source.

### Save a project or export a copy

In the original editor, **Save Project As…** (⇧⌘S) writes a new `.vnedit` snapshot. Choose a different name for each revision. VideoNest refuses to replace an existing file. Reopen it from the player with **File → Open Edit Project…** (⇧⌘O). Keep the original media unchanged at the recorded paths. The project stores edit settings, marks and local file references. It contains no media or undo history. Projects support up to 1,000 clips and 4 MiB per file. Keep **Settings → Playback → Play additional video formats** enabled if the project needs temporary inputs. See [project privacy](PRIVACY.md#edit-projects).

**Export Options…** in the original editor lets you choose MP4 or MOV, a resolution limit and encoding quality. Review the method, estimated size when available, audio and possible losses. Press **⌘E** to review the export plan for the current selection. Choose an unused filename. **Return to Player** keeps your queue. **Play Copy** opens a new queue. Use **Keep Editing** for another output.

### Multitrack projects

In compact Quick Edit, open **More Tools** (•••) for Project, times, ranges and export options. **Studio…** or **Project → Continue in Studio…** creates a separate project from the current timeline. Keep the original Quick Edit project if you need to open it again in the earlier editor. Use Quick Edit, Precision Edit or Focus Trim within the copy to share the same undo history. Select video and audio destinations independently before adding media. Turn either destination off to omit that component. A multitrack project supports up to 10,000 clips and 10,000 marks with a limit of 64 MiB per revision. Save the copy under a new name. Subsequent saves check the open revision and retain the prior one. Relink a missing source using the Media panel. The replacement must match the original content.

In Edit, ⌘S saves the project and ⌘E reviews the export. Player keeps ⇧⌘S for PNG.

In Precision Edit, turn on **Dual Viewer** and choose a source. Set In and Out on its own time ruler. Check the video and audio destinations before choosing **Insert** or **Overwrite**. The sequence playhead stays independent of source preview. Dragging a file onto a track inserts it. Hold Option to overwrite. Inspect the affected clips before accepting a change.

Use the sequence menu to switch, duplicate or resize sequences and to manage tracks. Each track keeps its own identity when you rename it. **Attach Preview Proxy…** checks a working copy against the original timing. Preview can use a verified proxy while export reads the original. Rec.709 sequences map HDR to SDR. Use Rec.2100 HLG with HEVC Main 10 MOV for [HLG delivery](Manual/index.html#color).

**OTIO and FCPXML** transfer supported cuts, gaps and absolute media references. Review which segments need rendering and check the receiving editor against a reference movie. Ordinary links can reveal unmasked source material. For sound, choose WAV stems or **Export AAF Audio (Beta)** at 48 kHz. See [exchange limits](Manual/index.html#exchange).

**Export Video Cuts as EDL…** is limited to simple, frame-aligned single-track cuts at 24, 25 or 30 fps. It records source-relative time from zero, record time and numbered reels. Reconnect originals by filename. It omits sound, markers and effects. Use a movie or VideoNest project to retain the appearance of a composition.

Open additional multitrack projects from **Project**. Each tab keeps its own history and playhead, plus a separate recovery draft if enabled. **Save Layout as Template…** stores sequence sizes and track names. Use **Use Layout from Project…** to create a blank project from that layout. **Collect Project Media…** creates a folder with verified media and a portable project. Open the collected project and save changes under a new name.

**Media Library…** is optional. Importing folders records references. Choose analysis explicitly to review proposed scenes or compare duplicates. Visual matches may only share a short interval. Dismissing a suggestion leaves your files alone. On supported damaged H.264 recordings, save a verified repaired copy and add the entire copy or a recovered interval. The media panel shows the original file's fingerprint.

**Add to Edit…** collects a scene from the current movie, Visual Review or Storyboard. Choose the start and end using times or bookmarks, name the scene and save it. Repeat in other folders. **Edit → Scene Collection…** reopens the local strip. Preview a scene, adjust its range or move it earlier or later. **Resume Source** returns to the last collected source position. Keep the originals in place.

**Open in Edit** creates a separate multitrack project in Precision Edit. Return to the archive to continue reviewing. Use **Export** for one movie or **Export as Separate Clips…** for one movie per clip on the first video track. Each file includes the active layers and sound in its interval. Choose a folder with unused output names. Cancelling leaves completed files in place.

### Keyboard reference

These shortcuts apply to the original editor unless a row specifies multitrack. See [multitrack commands](EDIT-GUIDE.md#keyboard-commands) for differences.

| In Edit Video | Action |
| --- | --- |
| I / O | Set start / end |
| Space / ← / → | Play or pause / step back / step forward |
| M | Add the current selection to Ranges |
| ⌥← / ⌥→ | Select previous / next clip in the strip |
| ⇧⌥← / ⇧⌥→ | Move the selected clip earlier / later |
| S / Delete | Split / cut the selection |
| ⌘Z / ⇧⌘Z | Undo / redo an edit |
| ⌘S / ⇧⌘S | Save Project / Save Project As… |
| ⌘E / ⇧⌘E | Review Export in Studio. In Quick Edit use the Export menu for options. |
| J / K / L | Play backward silently / pause / play forward in the multitrack copy |
| Esc | Leave Focus Trim, cancel work or exit the editor |

After saving, watch the beginning, end and each join. Listen for sync and check the intended soundtrack.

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

To [bring in older VideoNest Preview decisions](Manual/index.html#review-bring-in-older-videonest-preview-decisions), open the camera folder first if you need saved 360° views. Choose **Review → Import Preview Data…**. Check the proposed changes before clicking **Import**. Camera data must match the current selection. Ordinary video ratings and folder positions can come from the entire Preview database. Existing decisions take priority. Choose **Cancel** to leave your data unchanged, or **OK** if there is nothing to add. See [local storage and rollback](PRIVACY.md).

### Save a flat movie in 360° Studio

Open a verified ONE R pair and wait for a sharp frame from the originals. Choose a view or recall a camera bookmark, then choose **Edit → 360 Studio…** or press **E**. The current direction becomes the initial view.

Set **In** and **Out** to include the first and last chosen frames. Use **Add Point** to hold a view at a frame. Changing pan, tilt or field of view adds or updates a point. Preview how the camera moves between points. Use **Import Saved Views** in the points menu to copy compatible single-view bookmarks with the same motion setting into your path. Use the points menu to revisit points and **Remove Point** to delete one. Studio points belong to this edit. Camera bookmarks and ratings stay with the originals.

Choose **Save Copy…** to render a 1280 × 720 QuickTime movie with H.264 video and AAC audio. Check the selected view and sound before relying on it. The saved movie contains only the framed view.

## Build and test

See [testing](TESTING.md) for focused checks, test dependencies and remaining manual coverage. The following commands describe a local build. They do not establish that a release has passed review.

Use an Apple silicon Mac with macOS 27 or newer, Swift 6 and the macOS 27 SDK or newer. From a fresh checkout or the extracted source directory, run the following.

```sh
./Tests/run.sh
./build.sh
./Tests/Audit.sh "outputs/VideoNest.app"
```

This builds the production profile, which uses the existing review data. To isolate a local test build, run `./build.sh --candidate` and `./Tests/Audit.sh --candidate "outputs/VideoNest Local Test.app"` instead. This uses a separate test profile and omits document handlers. Its [decoder inventory](Decoder/release.txt) is checked during the build and audit. The optional developer profile has a separate inventory. Its results do not describe the release download.

The build compiles a limited FFmpeg helper from the included source archive without downloads. Swift Package Manager compiles the executable, then the script adds the icon, notices and license and applies a local signature. It stops if the destination exists. To use a different destination, pass an unused path ending in .app to build.sh and audit that same path. The Swift source for the icon is included in Brand.

Run `./Tests/run.sh` to check bounded file-cache hints, local file boundaries, subtitle handling, media headers, MPEG timing policy, Matroska audio grouping, display geometry, AVI sample layout and invalid packets. The audit checks the app inventory, platform, signature, library paths, document roles and bundled notices. For the folder navigation and playback continuity checks, run `./Tests/FolderNavigation.sh /path/to/sample.mp4` with a local clip at least four seconds long. For a playback check, use a copy of a known local MP4, seek forward and back, pause, step and switch files. Use disposable media and an isolated profile for file actions.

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

### Candidate regression tests

Use a graphical macOS session and disposable fixtures. The developer FFmpeg executable generates or inspects test media. The installed player does not require that executable. Keep private footage outside this checkout.

```sh
./Tests/ReviewScope.sh /path/to/ffmpeg
./Tests/VisualReview.sh /path/to/sample.mp4 /path/to/sample.mov
./Tests/ReviewCleanup.sh
./Tests/ClipExport.sh /path/to/ffmpeg
./Tests/EditWorkflow.sh /path/to/ffmpeg
./Tests/EnhancedEdit.sh /path/to/ffmpeg
./Tests/Precision.sh /path/to/ffmpeg
./Tests/PrecisionInput.sh /path/to/ffmpeg
./Tests/EditDraft.sh /path/to/ffmpeg
./Tests/EditResources.sh /path/to/ffmpeg
./Tests/TimelineInteraction.sh /path/to/ffmpeg
./Tests/EditMedia.sh /path/to/ffmpeg
./Tests/StudioExport.sh /path/to/copied-ONE-R-folder
```

Precision checks frame IDs, presentation timestamps, and audio pulses after export. Pass `--disk` to EditDraft after the executable argument for a disposable APFS image and a disconnect/reconnect test. EditResources measures peak process RSS and samples the local workspace for eight cuts at 1080p and 2160p. It excludes media services running outside the test process and input file sizes.

Run Player comparisons on the same Mac with separate reference and candidate checkouts. Use fresh output directories outside either checkout. Avoid other builds and benchmarks during timed runs.

```sh
./Tests/PlayerBaseline.sh "$FFMPEG" "$REPORT/start" "$REFERENCE" "$CANDIDATE"
VN_BASELINE_REPEATS=2 ./Tests/PlayerBaselineFormats.sh "$FFMPEG" "$REPORT/formats" "$REFERENCE" "$CANDIDATE"
./Tests/PlayerBaselineSoak.sh "$FFMPEG" "$REPORT/long-reference" "$REFERENCE"
./Tests/PlayerBaselineSoak.sh "$FFMPEG" "$REPORT/long-candidate" "$CANDIDATE"
python3 Tests/PlayerBaselineSoak.py "$REPORT/long-reference" "$REPORT/long-candidate"
```

Cold and warm runs refer to user profiles. The filesystem cache remains intact. The launch timer starts in the test harness and stops after layout. Seek timings end when the video output yields a picture at the requested time. A gap in sampled output needs investigation before it can be attributed to the display. Verify focus, gestures and full-screen behavior separately in a logged-in session.

Use synthetic MP4 and MOV clips of at least four seconds for Visual Review. Append other formats to inspect sample availability. The cleanup checks use disposable files. The editing workflow generates a 45-minute source with identifiable boundary frames and audio changes. Verify playback and sound separately in VideoNest and QuickTime Player.

For a scripted comparison, run `./Tests/VisualBenchmark.sh /path/to/small-synthetic.mp4 /path/to/build-31-source`. It copies the MP4 up to 10,000 times per trial. Use a small fixture and allow enough disk space. The harness measures first-thumbnail readiness, scroll and layout time, peak memory and twelve predetermined rating decisions. It cannot measure a person's accuracy in choosing footage.

### Skip regression tests

See [Skip timing](Decoder/README.md#skip-timing) for the muted playback test and the synthetic fixtures for MPEG program streams, transport streams and other playback paths. Use the release helper for the standard sample set.

### Camera regression checks

The Swift package includes the Nest360 engine. Use the build script to bundle its Metal shader. Use the candidate build and audit commands above for isolated tests.

Use `./Tests/ProductionUpgrade.sh --profiles /path/to/trusted-3.3.0-source` or `./Tests/ProductionUpgrade.sh /path/to/trusted-2.2.0-source` to test an isolated production-profile upgrade, relaunch and rollback. The harness compiles both versions, creates sample history and ratings in a temporary home and loads test settings from a private preferences fixture. It never needs a live user profile.

Run `bash Tests/Camera/seam.sh` to check moving edges and exposure across the blend. Run `./Tests/CameraQueue.sh` for synthetic grouping cases. With local ONE R test footage, pass the fixture folder to that script to cover grouped selections and live updates. For end-to-end testing, use `./Tests/MixedPlayback.sh helper silent.mp4 silent.avi lens00.insv log-directory`. Supply the actual camera filename including its original role and an existing writable test directory on a local disk. The test copies the three members, switches to full screen and exercises file actions only in the temporary folder. Keep private recordings outside the source tree. Repeat these checks when changing routing, presentation, review or file operations.

## License

Copyright © 2026 Humble Meteor Studio. You may redistribute and modify this software under the GNU General Public License, version 3 or any later version. It comes without warranty to the extent allowed by law. See [LICENSE](LICENSE) and [component notices](THIRD_PARTY_NOTICES.md).
