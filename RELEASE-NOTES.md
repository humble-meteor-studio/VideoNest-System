# VideoNest 10.2.0 · Build 86

**Video playback, media management & multitrack editing**

For Apple silicon Macs running macOS 27 or later. This release candidate uses the production profile and an ad hoc local signature. It has no Apple notarization. [Read the upgrade and rollback instructions](INSTALLATION.md) before opening it.

**Coming from 8.1.1 build 61?** Finish exports first, quit every version and back up your projects, media, preferences and complete `VideoNest System 3` folder. Work on project copies. Build 61 cannot read a VNEDIT 10 document or a queue journal updated with a new delivery receipt. Switching the app alone will not restore the earlier state.

## Changes since build 61

- **Home and Watch.** Open a video or folder directly on the Watch picture. Studio shows recent projects or a silent sample timeline. Drag the playhead and toggle Effects to compare frames. Watch can prepare the next local video and pauses when the system sound output changes.
- **Review and Clean Up.** Revisit the previous rating in a filtered pass. Check ambiguous subtitle matches before moving recordings. Duplicate groups with changed files need a new scan. A rating leaves the file in place. Archive, Trash and immediate removal move originals.
- **Player and Quick Edit.** Check the selected audio track, style external subtitles and use a second display for clean video or comparison. Scrub Quick Edit with two fingers and replay a selection before saving. Search Settings with ⌘F and check custom commands in Keyboard Shortcuts.
- **Studio.** Follow Media, Edit, Enhance, Check and Export in Guided or Free mode. Search sources for speech or visible text, build a rough cut from a transcript or storyboard and compare versions. Combine up to four camera angles with restarts, a continuous sound master and timing corrections. Review synchronization near both ends.
- **Picture and sound.** Track and refine masks, link graphics, shape speed curves and match color between shots. Audio Studio adds channel mapping, automation, group processing, sends, a shared return and WAV stems. Review tracking, transitions and sound in the rendered movie.
- **Delivery.** Run Quality Control, compare landscape and portrait versions, queue a delivery set and verify completed files in Finished. Export Rec.2100 HLG as 10-bit HEVC MOV on compatible hardware. Collect timed comments with Client Review using an offline movie, HTML page and returned JSON.
- **Interchange.** Import or export supported OTIO and FCPXML cuts. Render incompatible segments separately or inspect proposed gaps. Export simple CMX picture lists and 48 kHz AAF audio in beta. Verify the destination editor against a reference movie. Linked originals may reveal private material hidden in the edit.

## Before sharing

Keep the original project and source media. Review captions and masks frame by frame where privacy matters. Transcription depends on available local models. An SDR preview cannot validate HDR appearance. Check the movie and its audio on the intended equipment. A successful file check only verifies the recorded output.

Open **Help → VideoNest User Guide** for the [offline walkthrough](Manual/index.html#first-movie), [shortcuts](Manual/index.html#shortcuts), [media protection](Manual/index.html#settings-protection-65) and [exchange limits](Manual/index.html#exchange). See [formats](FORMATS.md), [project compatibility](PROJECTS-8.0.md), [changes](CHANGELOG.md) and [privacy](PRIVACY.md).
