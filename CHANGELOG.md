# VideoNest changes

## 10.2.0 · Build 86

- About VideoNest now describes playback, media management and multitrack editing.
- The [offline guide](Manual/index.html) includes 49 articles, 274 sections and 90 illustrations. Start with one recording or two shots. The optional Park practice pack supplies sample footage and subtitles.
- **Help → Help for This Workspace** opens guidance for the active workspace, tool or dialog.
- Fixed a blocked Help menu during **Review → Import Preview Data…**. You can read the [import instructions](Manual/index.html#review-bring-in-older-videonest-preview-decisions) while the sheet stays open. Only **Import** applies changes.
- Help stays available while you confirm a 360° recording move or check an interrupted move. Changing the playback queue invalidates the pending move.

## 10.2.0 · Build 85

- The Studio sample opens on the cabin and ends at a lighthouse under the northern lights. The title appears only in the opening. The timeline shows four different scenes with Effects on or off.

## 10.2.0 · Build 84

- Use the production identity and profile. Declare VOB and DIVX as additional Finder alternatives. Playback depends on the tracks.
- Restore the five Studio stages, audio, display, delivery and Settings chapters in offline Help. Refresh all five Home illustrations. Include [upgrade and rollback instructions](INSTALLATION.md).

### Changes carried forward from development builds 79–83

- Open videos and folders from the Watch picture. Show project history or a silent, interactive demonstration with switchable effects in Studio. Respect reduced motion.
- Prepare the next eligible local movie, cancel stale switches and pause on changes to the system audio output.
- Add camera restarts, timecode, drift correction and a separate sound master. Refine object masks. Carry these edits in VNEDIT 10.
- Exchange offline client feedback with review IDs. Export AAF audio in beta and render incompatible OTIO and FCPXML segments with a transfer report.

### Studio 10.0 and 10.1

- Search sources, edit from timed text, link graphics, refine speed curves and track picture adjustments. Add advanced effects, transitions and 10-bit Rec.2100 HLG delivery. New metadata can require VNEDIT 8 or 9.
- Include more known development profiles in optional read-only media checks.

### Studio 9 and Player

- Add five editing stages, intelligent suggestions, storyboards, version comparison, Quality Control, output sets and delivery receipts.
- Add Audio Studio channel mapping, group and return processing, automation and stems. Extend project storage to VNEDIT 7.
- Add display roles and searchable Settings. Improve Watch track selection, Quick Edit scrubbing and replay, duplicate rescans, rating corrections and checks for ambiguous subtitles during cleanup.

## 8.1.1 · Build 61

VideoNest System is now **VideoNest**. The app is named `VideoNest.app`. Version 8.1.1 keeps the same project formats, settings, review history and export queue as the production 8.1.0 release. No conversion or profile migration is needed.

## 8.1.0 · Build 60

- Repair big-endian audio reads, including AIFF in on-device caption generation.
- Let newly copied 360° recordings settle before the first probe while preserving checks on subsequent changes.
- Avoid duplicate playback state reads during timeline scrubbing.
- Include a searchable offline user guide and context-sensitive Help menu. See [installation](INSTALLATION.md) for the local signature and first launch.

## 8.1.0 · Build 59 · Local Test

- Guide a first multitrack edit and save compatible Studio media copies to a chosen folder.
- Preview six additional transitions and animate stills with Ken Burns controls.
- Add a chroma key, up to eight animated masks and six editable cinematic grades.
- Style titles and credits, generate local caption drafts and duck music under speech.
- Protect earlier projects with Save As when new edits need VNEDIT 6. Keep the 8.1 development profile separate.

## 8.0.0 · Build 58

- Prepare the renderer and decode each 360° lens as soon as it is ready. Defer audio player creation until playback starts when browsing paused recordings. Start reading the next selected file while closing the previous recording.
- Avoid mounting the hidden player on empty Home. Submit the first scrub preview immediately and avoid redundant playback clock queries during seeks.
- Remember the last successful HEVC playback route for an unchanged MKV during this session. Recheck the file and rebuild its index on each open.
- Release temporary directory metadata during large folder scans. Identify camera candidates without rescanning the file list.
- Explain which track needs more source material when Ripple Out extends past the source. Keep locked-track warnings and preserve undo history on rejection.

## 8.0.0 · Build 57

- Use the production profile and Finder document associations. See the earlier entries below for the changes since 3.3.0.
- Include 8.0 test profiles when checking earlier project indexes. Preserve sources needed to recover an earlier Studio revision in a selected folder. Distinguish Quick Edit and portable documents from unreadable projects.
- Verify upgrades from public 3.3.0 sources without any development Git history.

## 8.0.0 · Build 56 · Local testing

- [Speed & Ramping](SPEED-RAMPING.md) adds a three-point graph, speed presets and an adjustable turn. Linked split edits reject changes that could break sync.
- Save multi-stage ramps in a new VNEDIT 5 file. Complete or remove those export jobs before returning to build 55. The 8.0 queue is shared.
- Check every selected video before creating a project. Explicitly choose a compatible subset. Transfer supported Quick Edit picture and audio choices. Recover drafts and backups as copies from one browser.
- Continue past offline sections and deliver verified intervals. See pending audio decisions. Hidden bitrate fields no longer block unrelated output formats.
- Check paused jobs before file operations, optionally check earlier profiles and selected folders, and recheck external subtitles. X stages a duplicate for cleanup. Remove still moves it to Trash immediately.
- Choose Deep Visual Scan to expand the search beyond the fast index. Watch pauses when the active file is replaced at the same path.

## 8.0.0 · Build 55 · Amber Gold · Local development

- Follow active selections and the next primary action across Home, playback, Review, cleanup, Quick Edit and every Studio workspace. Inactive tools stay neutral.
- Identify the playhead by its coral line and triangle. Track targets use a gold outline and arrow. Status, risk and signal colors retain their separate meanings.
- Keep the readable frame-rate choices from build 54. This appearance update preserves project formats, media processing and export behavior.
- Use the [shared design guidelines](DESIGN.md) for future changes. This is a local test build.

## 8.0.0 · Build 53 · Graphite 2.2 · Local development

- Choose a filtered Review selection or named source ranges and carry them into Studio.
- Preserve production settings when changing the frame rate. Recover an earlier project as a separate copy.
- Arrange the Edit panels, check track targets and trim with frame feedback. Compare effects and program scopes, monitor stereo levels and decide how to handle pending audio adjustments.
- Inspect one delivery plan from the toolbar, Project menu, keyboard and Deliver workspace.
- New files use VNEDIT 4. Keep older files for earlier builds. The local candidate has a separate profile and no Finder associations.

## 7.1.0 · Build 52 · Project Presets & Production Templates · Local test candidate

- Search 18 frame sizes and 12 production templates in New Project. Star favorites or reuse recent choices. Preview the first clip and compare aspect ratio and frame rate before committing.
- Start with named tracks, a workspace, audio settings, proxy policy and a suggested delivery format. Customize an independent copy and exchange presets as JSON.
- Match, edit and export 48, 100 and 119.88 fps timelines. The last rate uses exactly 120000/1001 fps.
- Keep a rolling local backup alongside recovery drafts for new projects with auto-save enabled. Restore it as a new project from Project Manager.

## 7.0.0 · Build 51 · Local test candidate

- Switch between Media, Cut, Edit, Effects, Color, Audio and Deliver without rebuilding the timeline. Use Project Manager for media checks, favorites, archives, saved versions and independent copies.
- Group clips into a compound, nest a sequence or cut between two to four camera angles with reference sound. Refresh nested edits explicitly.
- Stack eight kinds of picture effects, create timed adjustment layers, stabilize translational shake and grade with three color wheels and three scopes.
- Audition a master chain and check estimated loudness before applying changes. Deliver HEVC, HEVC Main 10, ProRes 422 or ProRes 422 HQ in MOV using system encoders.
- Time-indexed clips reduce repeated scans on long sequences. Saved multitrack edits use revision format 3. Use a copy when continuing a format 2 project in Studio.

## 6.2.0 · Build 50 · Local preview

- Set up a new multitrack project in a single Graphite sheet. Switch between Automatic, From Preset and Custom while retaining the name, location and media.
- Start empty, drop videos or use kept clips from Review. Match the first supported video or keep a different frame size and rate. Preview the framing before creating the project.
- Link to originals or create an editable project folder with verified media copies. An existing destination blocks creation.
- Choose track counts, audio, background, preview proxies and recovery drafts. Reuse a custom preset, a default or the last settings. Optionally skip setup once for a blank, unsaved project.

## 6.1.0 · Build 49 · Local preview

- Start in Watch, Clean Up, Review, Quick Edit or Studio. Open files, folders and projects from the same four fixed controls.
- Pause a queue and return to it from Home. Check a single file or folder for damage, or choose the scope of a duplicate scan before starting.
- Resume a review or build a project from kept videos in list order. Confirm the selection before importing.
- Open a blank multitrack timeline, use another project's track layout or continue an eligible Quick Edit in Studio.
- Hide recent titles and previews on Home. Remove individual project references or clear the recent list without deleting documents.

## 6.0.0 · Build 48 · Local preview

- Arrange named scenes from different folders in a strip of numbered stills. Preview a range before opening it in Edit.
- Work in a resizable workspace with track controls, a shared Inspector and Mixer area, and a view that hides both sidebars.
- Use Match Frame to inspect the original picture. Compare another source and replace one eligible cutaway without moving sound or the next edit.
- Step between picture cuts, trim either edge and check the number of files, running time, audio and known blockers before export.

## 5.1.0 · Build 47 · Local test candidate

- Route picture and sound independently. Resize the timeline and adjust individual tracks.
- Control visibility, mute, solo and locks in track headers. Adjust mix levels during playback.
- Drag trim boundaries, move multiple clips and create linked split edits with sync protection.
- Edit keyframes and audio levels directly on clips.
- Generate verified preview proxies automatically when enabled and reconnect missing originals by folder.
- Render MP4 with AAC and export multitrack cuts as OpenTimelineIO files.

## 5.0.0 · Build 46 · Local test candidate

Changes since 4.1.0 include the following development milestones. These labels describe implementation stages. See [Testing](TESTING.md) for evidence and outstanding checks.

| Stage | Changes |
| --- | --- |
| 4.2 | Multitrack sequences, source and clip identities, linked audio, exact timing, undo, checksummed revisions, separate drafts, source verification and move warnings. |
| 4.3 | Named scenes across folders, optional media library and analysis, repair references, portable collection, project tabs and layout templates. |
| 4.4 | Dual Viewer, destination tracks, insert and overwrite, ripple, roll, slip, slide, grouping, sync restoration and simple video EDL output. |
| 4.5 | Inspector with mixed values and selective changes, on-canvas composition, crop, transform, split layouts and frozen pictures. |
| 4.6 | Mixer, fades, levels, external sync, replacement sound, music placement and optional microphone recording. |
| 4.7 | Keyframes, transitions, styled titles, timed captions and SRT or WebVTT exchange. |
| 4.8 | Color controls, RGB curves, local LUTs, histogram, motion preview and variable speed. |
| 4.9 | Generated preview proxies, cache controls, render profiles, restricted packet copying and a persistent background export queue. |
| 5.0 | Integrated local candidate and documentation. End-to-end acceptance and distribution decisions are separate. |

## 4.1.0 · Enhanced Edit

The original editor added exact time entry, marked ranges, an editable clip strip, visual cropping, Focus Trim, project snapshots and recovery drafts. Its [compatibility inputs and output settings](FORMATS.md#edit-video-and-audio-export) continue to differ from multitrack editing.
