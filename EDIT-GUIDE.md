# Editing in VideoNest 10.2.0 · Build 86

Start with [your first Studio movie](Manual/index.html#first-movie).

See [project recovery and version compatibility](PROJECTS-8.0.md) and [Speed & Ramping](SPEED-RAMPING.md) before editing a project from another version.

## Graphite workspace

- Select a visible subset in Review and confirm the source count. You can also collect named time ranges and send them to Studio.
- Use Cut to choose an incoming or outgoing side. Select a clip in Edit and use the mode menu beside the timeline to enter Focus Trim. Use Tab to switch edges, arrow keys for one frame and Trim to commit. Escape cancels a pending trim or clip drag.
- Use F for Match Frame. In a narrow window Match Frame is in More. Hold Control while moving a clip to release nearby snap targets. The time grid still follows the frame rate.
- Check video and audio destinations before Insert or Overwrite. A locked target must be changed explicitly.
- Review unapplied audio before closing or exporting. Keeping the applied mix for export preserves adjustments in the open session.
- Use Command-E to review the current delivery plan before queuing it. Changing the live sequence does not change an existing queue job.
- Open an earlier project and choose Save As to create a new file in the current format. Keep original media and the previous project together. A local recovery draft is not a media backup.


## Studio workspaces

Use the five numbered stages and the tool menu beside them. Switch between Guided and Free to show or hide suggestions. Apply or discard pending changes before switching tools. Use the same sequence throughout.

1. **01 Media** opens the [Media Library](Manual/index.html#sources). Add references, review footage and choose ranges. Use Source Search to index speech and text locally. Check suggested matches against the recordings.
2. **02 Edit** includes Precision Edit, Cut, [Storyboard](Manual/index.html#storyboard), [Edit from Text](Manual/index.html#quotes), version comparison, multicam and motion. Build a rough cut and check both sides of each join. Use the selection and timeline tools below for precise adjustments.
3. **03 Enhance** includes [Effects](Manual/index.html#effects), [Color](Manual/index.html#color), Audio, Titles & Captions, music, sync and beat markers. Review object masks through motion and obstructions before sharing. A linked graphic updates its copies when you apply an update from the master. Check each aspect ratio.
4. **04 Check** previews the cut and runs [Quality Control](Manual/index.html#check) against the intended output. Resolve blockers and repeat checks after changes. Use **Project → Client Review…** to prepare a movie with an offline page. Send both together and import the returned JSON against its review ID. Comments stay in this local profile. Reopen the matching edit if time jumps are disabled.
5. **05 Export** groups Output, comparison, Queue and Finished. Choose Output to open Deliver. For 10-bit SDR use HEVC Main 10 or ProRes. For Rec.2100 HLG use HEVC Main 10 MOV. The SDR preview and scopes cannot validate HDR appearance. Compare a short render on the target display.

### Managing and protecting projects

Open Project Manager from Studio on Home or the Project menu. Search by file name. Favorites and archives are local list choices. Archiving here leaves files in their original location. File presence and summed source sizes are quick checks. **Verify Originals** reads the content and checks recorded fingerprints. This can take time on a large disk.

Save a project first. **Project → Save Named Version…** records the current edits separately from ordinary saves and autosave drafts. **Restore as Copy…** creates a new project from a named version or the previous save. **Duplicate…** starts from the saved file. Both commands keep references to the original media. Use a portable copy if the media must travel too. Local versions are associated with the project ID. Use distinct version names.

**Compatibility.** Keep earlier projects and media unchanged. Use Save As for an independent document and follow the [format table and rollback procedure](PROJECTS-8.0.md). Studio reads VNEDIT 2 through 10. Returning to an older version can also require the earlier export queue and preferences.

### Compounds, nested sequences and multicam

- Select a group of clips and choose **02 Edit → Multicam & Compound Clips → Compound Clips → Create Compound**. Include both sides of any transition. To insert a separate master, choose Add at Playhead or Append at End. The destination uses grouped copies on tracks. Use **Open Master** to edit the source. **Refresh Group…** explicitly replaces the grouped edits. Detach Group leaves normal editable clips. Refresh needs compatible timing, tracks and mix. Keep sequence-level titles, markers, adjustment layers and master processing in the destination.
- In **New Multicam**, choose two to four angles. A continuous camera A sets duration. Use **+ Restart** for additional takes on B, C or D. Select a sound master. Read compatible QuickTime timecode or set approximate starts, then try **Suggest Audio Sync** within 15 seconds of those estimates. Check a clap at the beginning and end before applying drift corrections.
- In **Live Multicam**, press 1–4 to cut or Shift with the number to cue, then Return to take the shot. Use **Apply Cuts** and review the final mix. The live monitor uses the raw master. Finish switching before applying effects or retiming shots. See the [camera walkthrough](Manual/index.html#assembly).

## Start in Studio

Press ⌘N on Home, in the player or in a multitrack edit. Choose a project name and location. Drop local videos on the sheet, choose media or leave the project empty. Switch tabs without losing the name, destination or selected videos.

- **Automatic** matches the first supported video, even if you import it later into an empty timeline. Advanced Settings controls track counts, sound, proxies and recovery.
- **From Preset** searches the entire catalog. Use the star to add a favorite. Recent shows up to ten choices from projects you created. A frame size changes the canvas. A production template sets up the tracks and workflow too. Check the preview and the rate before creating the project.
- **Custom** accepts even dimensions and can swap width and height. Choose 1–8 video tracks and 1–8 audio tracks, mono, stereo, 5.1, 7.1 or 3–8 discrete audio channels at 44.1, 48 or 96 kHz, and a background color or blur. For MP4 use mono or stereo at 44.1 or 48 kHz. Save as Preset keeps settings without media.

If a selected format differs from the first supported video, choose **Keep Project Settings**, **Match Video** or **Cancel**. Matching changes the frame size and rate. A later clip never reformats an existing edit. **Auto-save and back up** writes recovery drafts while editing. Creating or saving the project also updates a separate local snapshot. **Project Manager → Restore Backup as Copy…** restores it under a new name. Backups contain edit decisions and references. Protect your original media separately. Keep independent copies if you also edit with 7.0, which can discard newer settings when saving.

### Production templates

Choose **Customize…** to adjust a copy in **Custom**. Use **Save as Preset…** to keep it under a unique name. Up to 40 personal presets are available in **My Presets**. Use the actions menu on a preset to export its settings as JSON. **Import…** adds a private copy and resolves name collisions. Media, paths and project names are excluded.

The first video can suggest a matching frame shape. Accepting **Suggested** switches to a frame-size preset and adopts the detected rate. To keep the template’s named tracks and match the original resolution and rate, select the template and choose **Match Video** when creating the project.

| Template | Canvas and fps | Video / audio tracks | Start in | Suggested delivery |
|---|---|---|---|---|
| YouTube | 3840 × 2160 · 30 | 3 / 4 | Edit | H.264 MP4 |
| Shorts & Reels | 1080 × 1920 · 30 | 3 / 3 | Cut | H.264 MP4 |
| Social Media | 1080 × 1350 · 30 | 2 / 3 | Cut | H.264 MP4 |
| Documentary | 3840 × 2160 · 25 | 4 / 6 | Media | ProRes 422 |
| Short Film | 4096 × 2160 · 24 | 4 / 6 | Edit | ProRes 422 HQ |
| Interview | 3840 × 2160 · 25 | 3 / 5 | Edit | H.264 MP4 |
| Video Podcast | 1920 × 1080 · 30 | 4 / 6 | Audio | H.264 MP4 |
| Multicam | 3840 × 2160 · 25 | 4 / 6 | Edit | ProRes 422 |
| Gaming | 2560 × 1440 · 60 | 3 / 4 | Edit | H.264 MP4 |
| Sports & Action | 3840 × 2160 · 60 | 3 / 4 | Cut | HEVC Main 10 |
| Family & Travel | 3840 × 2160 · 25 | 2 / 4 | Cut | H.264 MP4 |
| Screen Recording | 2560 × 1440 · 30 | 3 / 3 | Edit | H.264 MP4 |

All templates start with 48 kHz stereo, Rec.709 SDR and recovery enabled. Documentary, Short Film, Multicam and Sports & Action use 10-bit timelines. The others use 8-bit. Preview proxies start enabled for projects at 4K or above and for Gaming. Imported clips land on the first picture and sound tracks. Multicam prepares camera tracks. Set up synchronization and angle switching in Studio. You can change the suggested delivery before export.

**Create Project** opens a new tab. **Link to Originals** creates a single `.vnedit` file. Keep its source files available. **Copy Media** creates a new folder containing the project and a verified `Media` subfolder for the initial selection. Choose another name if the destination exists. An empty project creates only the document.

Under **Options**, use the last settings or set defaults for future projects. **Skip This Dialog Next Time** opens one empty, unsaved project with the previous settings. It never repeats an import. Kept-video selections always show setup. Manage this shortcut and reset defaults under **Settings → Studio**.

**Templates → Browse Project Presets…** opens the same library as **New Project → From Preset**. **Templates → Use Layout from Project…** reads a multitrack project to start a separate layout without the source clips. With a recent project displayed, use its options menu for **Use Layout from Project…** or **Recover Edit…**.

For a single cut, choose **Quick Edit** on Home. To continue with multiple tracks use **Project → Continue in Studio…**. To assemble a selection instead, rate videos in Review, then use **Create Project from Kept Videos…**. Choose visible kept videos or all eligible kept videos. Check the count. If Studio cannot read a file, check its path and reason. Reconnect originals and check again, or explicitly continue with the compatible subset in the original order. Excluded clips and ranges retain their Review decisions. If a source has changed, verify it in Review before trying again. Closing the edit returns to its starting workspace. Save changes first to keep them.

## Compare a cutaway

1. Choose **Add to Edit…** in Player. Name a scene, set its range and save it. Repeat in other folders. In **Edit → Scene Collection…**, use **Move Earlier** or **Move Later** to tell the story in a new order. The duration is an estimate until import. **Open in Edit** creates a multitrack project.
2. In **Precision Edit**, select a single picture clip and place the playhead inside it. **Match Frame** opens its verified original in Source. **Return to Sequence** or Escape returns to the saved frame. At a cut, the first frame after the cut belongs to the incoming clip.
3. To audition a cutaway, add the alternative movie to the project. Choose **Try Another Shot…**, then **Choose Shot**. Set In at the new start and allow enough frames through Out. Compare the proposed duration with the destination. Cancel to leave the timeline alone.
4. **Replace Picture** takes only the required pictures from In. The clip keeps its identity, position and length. Audio stays in place. Undo restores the previous picture in one step. Use a single unlocked, independent, normal-speed movie clip without effects, transitions, groups or sync links. If a source has changed or a frame boundary cannot be verified, resolve that first.
5. Press Option–Left or Option–Right to review cuts on the selected video track. Use the cut counter menu to choose a track or trim a paused incoming or outgoing edge. Gaps have two edges. **Hide Sidebars** makes room for the film. **Show Sidebars** restores the layout.
6. In **Export Options…**, check the range, file count, duration and audio. Resolve any reported blockers. Pending checks include the destination and current original files. Keep the sources connected until the queue finishes.

## Choose a starting point

- **One trim.** Open a movie and press E. Set In and Out, preview the selection and press ⌘E. You can export directly. Choose **Return to Player** to continue reviewing. See the [original editor](README.md#edit-video) for exact times and joined selections.
- **Several scenes.** Use **Add to Edit…** from Player, Visual Review or Storyboard. Enter a name, choose boundaries or bookmarks, and save. Repeat across folders. In **Edit → Scene Collection…**, reorder the list and choose **Open in Edit**. **Resume Source** returns to the last collected position.
- **A longer edit.** Choose **Project → Continue in Studio…** on an eligible original timeline. Save under a new name. The original snapshots stay intact. For a crop, rotation, flip, alternate audio track or audio-only setting that cannot transfer safely, continue in the original editor or make a separate clean edit.

A project holds decisions and references. Keep the sources. The Player can read some formats that Edit cannot import. See [format support](FORMATS.md).

## Assemble a sequence

1. In **Precision Edit**, open **Media**. Use **Add Media** or **Media Library…**. Folder import records references. Search, group or rate them without moving the files. Start analysis explicitly. Check proposed cuts and visual matches yourself before using them. Verify a repaired copy by watching the recovered passage.
2. Choose video and audio destinations independently. Use Off to omit a component, or match audio to the video layer. Recheck the selection after removing a track. Choose **Load in Source** and turn on **Dual Viewer** to set source In and Out independently of the timeline. Place the timeline playhead. **Insert** opens room and shifts later content. **Overwrite** replaces material at that time. A drop onto a track inserts by default. Hold Option to overwrite.
3. Put the main picture on V1 and an overlay on V2. Select **Composition** to adjust the overlay. Open the **Inspector** for exact values. Choose the scope before editing. A mixed field means the clips differ. Press Return to apply a numeric value. Reset an individual property to leave other settings intact.
4. Use the sequence menu to duplicate a sequence before trying a different cut. **Tracks…** manages track names and locks. Check visibility, solo and mute before exporting. A lock blocks changes to related clips as well. Quick Edit, Precision Edit and Focus Trim within a multitrack project share its history.

| Edit | What to check |
| --- | --- |
| Ripple | Later material moves when duration changes. Check related tracks. |
| Roll | The boundary moves between two neighbors. Their combined length stays fixed. |
| Slip | Change the source interval inside the same timeline position and duration. |
| Slide | Move a clip while trimming the neighbors around it. |
| Group or link | Check the entire affected selection before applying. Unlink before deliberately separating sound. Use sync restoration to realign the pair if space allows. |

Use gaps for silence or the sequence background. Leave enough source footage beyond a cut for transitions. A rejected transition can require shortening its duration or trimming both adjoining clips. Inspect a frame on each side and at the midpoint. Recheck keyframes after a trim, split or timing change.

## Picture, motion and text

**Fit** keeps the complete image. **Fill** covers the available area. Crop percentages refer to the rotated picture. Position uses sequence pixels from the panel center. Positive Y moves down. Use keyframes to vary supported values over time.

**Project → Color & Curves…** compares the isolated clip at the same time before and after correction. In **Split**, drag the divider across the image or use the adjustable accessibility control. Choose **Side by Side** to see two complete frames. Use the RGB histogram, automatic exposure and contrast, white balance or per-channel curves. The moving preview samples frames. Check the final layers in the timeline. **Restore Original Color** removes the grade. Choose **Apply Changes** to commit.

**Load .cube…** accepts normalized 3D RGB tables with 2–33 points per axis. The local project embeds the table. Enable **Include in portable copies** only when you have permission. If the table was omitted, use **Locate Matching LUT…** to reconnect matching content, or remove it. The preview uses 8-bit Rec.709 SDR. Compare HDR footage against the original.

See [Speed & Ramping](SPEED-RAMPING.md) for curve controls, linked tracks, split edits and version rules.

A constant speed adjustment can change duration and linked sound. Leave room for longer clips. The speed ramp redistributes playback within the duration. Check timeline captions and markers against the changed pictures. Reverse and frozen sound is silent. Ramps can change pitch. **Preserve Pitch** requires a sufficiently long constant forward section between 0.5× and 2×.

Use **Project → Titles and Subtitles…** to add titles or import timed SRT or WebVTT. Use **Edit in Picture** to change the words and drag the text to place it. Under **Text keyframes**, key position, scale and opacity independently. Move the playhead before setting the next value. Times are relative to the start of the text layer. Check overlapping cues, blank text, timing and placement. **Preview sidecar subtitles** is a viewing aid. **Burn into Movie** renders chosen cues into the picture. Export a separate file for selectable text. Sidecars preserve text and millisecond timing. Project styling stays in the project. Choose **Apply to Sequence** and save.

## Sound and narration

Open **03 Enhance → Audio** to check levels and routing. Separate two microphones with [Dual Mono](Manual/index.html#channels), center the speakers and check each input alone. Clear Solo before listening to the whole sequence. Use [automation](Manual/index.html#enhance) to ride levels and [groups and sends](Manual/index.html#routing) for shared processing. Compare the dry and processed mix, check sample peaks and apply the intended changes before export. Test external Audio Units on the destination Mac.

**Project → Audio Mixer** controls track levels. Check which tracks are audible. Use the Inspector for clip settings. Listen across fades and sound edits before export.

- **Sync or Replace Audio…** accepts an external recording. Pick a reference clip and use **Suggest Sync** or enter an offset. Positive values delay the recording. The suggestion compares up to 18 seconds within a ±5 second search. Silence or repetition can make the result ambiguous. Choose **Review**, compare **Original** and **Preview Mix**, and inspect gaps and trims before **Apply**.
- **Background Music** can start at the playhead. Check whether **Trim music at sequence end** is enabled. Longer sound can extend the sequence.
- **Record Voice-over…** uses the system input. Grant microphone permission if you want to record. Choose **Record**, wait for the countdown, then use **Stop & Add Take**. The saved 48 kHz mono WAV is source media. Use **Show in Finder** to locate it.

## Moving from Quick Edit to Studio

In compact Quick Edit, choose **Studio…**. Open **More Tools** for the Project menu, times, ranges and export options. An eligible transfer keeps crop, quarter turns, horizontal mirroring and the chosen audio track editable. Audio-only output and prepared sources can require a separate export. Choose **Review Export of Entire Edit…** to inspect the proposed working copy before saving. Add the saved file in Studio. A flattened movie cannot restore separate picture decisions.

## Save, recover and move

**Recover Edit…** on Home and in File lists Studio drafts, automatic Studio backups and Quick Edit drafts. Select an entry to check the sources. Choose **Recover as Copy…** and supply an unused filename. The recovery file stays in place. Studio displays pending audition changes separately from the saved mix. Apply them before saving if you want to keep them.

Missing media is marked during preview. Use **Relink…** to locate the matching original. You can export a verified range outside the missing section. Include transition overlaps when checking a range. A missing source inside the interval may block delivery even on a hidden or muted track.

⌘S saves the active project. In a multitrack project, a subsequent save checks the open revision and retains its predecessor. Use **Restore Previous Revision** when available. Choose **Recover Multitrack Draft** after an interruption. Check the title, sequence and media before saving recovered work under a new name. Undo history is local to the editing session.

Check missing sources in **Media**, relink to identical content and choose **Check Originals**. A matching filename alone is insufficient. **Collect Project Media…** creates a separate project with relative references. Open that copy and verify it before moving any original. Check [privacy and retention](PRIVACY.md#multitrack-storage) before sharing.

## Working directly on tracks

Drag the divider to enlarge the timeline. Use **Fit All Tracks** for an overview or the track menu for individual heights. Check the header controls for lock, sync lock, visibility, mute and solo. A sync lock protects alignment during ripple and insert operations. A collision, a locked track or material spanning a required shift can block an edit.

Drag either edge to shorten or extend within the available source. Shift-drag a shared boundary for a roll. Option-drag a linked edge to change the picture or sound boundary independently for a J or L cut. Check the adjacent clips and listen across the boundary. Drag the selected clips horizontally together to retain their spacing.

Enable curves to add a key by clicking or adjust its position and value by dragging. Shift-drag on an audio curve to adjust a range. Exit curve mode before moving the clip. In the mixer, move a fader during playback to hear the level change. Undo reverses the completed gesture.

## Preview proxies and delivery

In **Project → Preview Proxies…**, enable automatic generation to prepare missing proxies as media is checked. Save after verification. Use **Relink Offline Media by Folder…** to search the chosen folder and its subfolders. Matching requires the filename and content hash. Ambiguous matches stay offline.

**OTIO and FCPXML** carry ordinary video and audio cuts, gaps and absolute file references. Review the report before sharing. **Render & Export…** creates separate files for affected clips with no extra handles. Ordinary links can expose unmasked originals. Keep the new folder in place. Compare against a checked reference movie after import. AAF audio in beta supports printed tracks or dry clips at 48 kHz. Check extra audio in the handles before sharing. See [timeline exchange](Manual/index.html#exchange).


1. In **Project → Preview Proxies…**, select video and choose **Generate Proxy**. Work continues when you dismiss the panel. Enable proxy preview and check the source indicator. Save the project after the verified link appears. Generated copies use H.264 and at most 960 pixels on the long side. Audio still comes from the source. Transparent video needs the original.
2. The generated disk cache defaults to 10 GiB. Set 1–1,024 GiB. Generation checks an estimated size and keeps 1 GiB free in reserve. Lowering the limit does not remove existing files. Turn off proxy preview and choose **Clear Unused Proxies…** to release eligible copies across projects. Active or modified files and copies without verifiable originals can remain. Regenerate from the original as needed.
3. Open **Export Options…**. Choose the whole sequence, In to Out, a selected clip interval, marked ranges joined or separate, or separate V1 intervals. Intervals include all visible layers and audible tracks. Use `{name}` and `{n}` in a filename template. Review the proposed names and space estimate.
4. Choose a preset or save a profile. Pause and select **Compare portrait and landscape** to check the same frame at both aspect ratios. **Back to Edit** returns to the timeline without creating a job. Portrait uses 1080 × 1920. Choose Share MP4 for rendered H.264 and AAC, or MOV for rendered H.264, HEVC or ProRes with PCM, audio-only PCM or eligible copy modes. **Original Quality** needs eligible packets. **Copy Video** can mix new sound when the picture qualifies. **Snap to Keyframe** changes the selected boundary only when chosen. Render for exact cuts when copying is unavailable.
5. Choose **Choose Destination & Queue…**. Under **Project → Export Queue…**, use **Pause After File**, **Stop Now** or **Resume**. Resume after reopening to continue remaining work. An interrupted file may restart. Later edits do not change a queued plan. Use **Change Destination…** for a conflict. **Clear Finished** leaves completed copies on disk.
6. Use **Show in Finder** and review the beginning, joins, captions, sound and end. Final export needs verified source media. A proxy cannot substitute for a missing original. Select an appropriate verified repair explicitly if available.

## Keyboard commands

These shortcuts apply to the multitrack timeline. Finish text entry and dismiss dialogs before using timeline shortcuts. The [Player commands](README.md#getting-started) and [original editor](README.md#keyboard-reference) have different bindings.

| Keys | Action |
| --- | --- |
| Space or J / K / L | Toggle playback or play backward silently / pause / play forward |
| ← / → | Step one sequence frame or adjust the active Focus Trim boundary |
| Tab or ⇧Tab | Switch the active Focus Trim boundary |
| ⌥← / ⌥→ | Jump to the previous or next cut in Precision Edit |
| F | Match Frame for one selected picture clip under the playhead |
| I / O | Start a new selection / end just after the current frame |
| M | Add a sequence range and advance In |
| S / Delete | Split / lift the selection and leave a gap |
| ⌘C / ⌘V / ⌘D | Copy clips in the editor / paste at the playhead / duplicate after the selection |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌘S / ⇧⌘S | Save / Save As |
| ⌘E / ⇧⌘E | Review Export in Studio |
| Esc | Leave Composition or Focus Trim, or request to close the editor |
