# VideoNest and your data

**VideoNest 10.2.0 · Build 86 · Production profile**

VideoNest plays local media without an account. It includes no advertising, analytics, crash uploader, cloud library or automatic update service. It does not send viewing history to Humble Meteor Studio.

| Data | Purpose and location | What you control |
| --- | --- | --- |
| Video, audio and subtitle files | Opened from folders you select. Browsing can read neighboring filenames, media metadata and matching subtitle files. The sidebar can read frames from other videos in the folder to generate thumbnails. | Playback reads the originals. Rename, Move, Archive and Move to Trash change file locations. In Duplicate Review, Remove moves an original to the Trash immediately. Frame export writes a picture or uses the system clipboard. |
| Video health and duplicate checks | The checks read local files in the chosen scope. Including subfolders expands that scope. Video health results and paths are held in memory for the session. | Cancel the check or clear health results. A check alone never creates a repaired copy. |
| Duplicate Review | By default the review stays in memory. Fast comparison uses memory. Optional Deep Visual Scan uses a private temporary SQLite index including sampled pixels and audio fingerprints. SQLite discards the temporary database on close. Enabling **Options → Resume after restart** saves paths, file metadata, match summaries, protected folders, choices and position in `DuplicateReview-v1.plist` in the local review profile. It does not save media, undo receipts or an executable cleanup plan. | Turn off resume to remove the checkpoint, or use **Clear Review** to forget the current results too. |
| Visual Review and Storyboard | Visible tiles and time samples use local media. The grid keeps its selection and scroll offset in memory for the current queue. The library can retain indexed thumbnails separately. | Leave the view to stop previews. Clear the library index to remove indexed previews. |
| Ordinary movie bookmarks | The review profile contains `bookmarks-v1`. Each JSON file uses a hash of the movie identity as its filename and contains a file stamp, bookmark IDs, names and times. | Use **Storyboard → Bookmarks → Delete Bookmark**. Entries remain until removed. To clear all ordinary movie bookmarks, quit the app and remove only `bookmarks-v1` from the intended profile. |
| Cleanup moves | `Cleanup.sqlite` in the review profile records move plans and outcomes for Review Cleanup and Duplicate Review. It includes batch and file identifiers, source and destination paths when available, file and folder metadata, dates, status and error details. Subtitle moves can have their own entries. | Open **Review → Review Cleanup & History… → Move History** to inspect or restore eligible files. **Clear History…** removes this history from the app. It leaves files in place and removes the information needed for later restoration. |
| Project backups | New projects with **Auto-save and back up** enabled keep one local .vnedit snapshot per destination under the profile’s NLE Projects/Backups folder. It includes edit decisions, source paths and any previous revision in the document. Source media is separate. | Restore as an independent copy from Project Manager. Clearing recent projects leaves backups on disk. Quit VideoNest before removing any local snapshots you no longer need. |
| New Project | Preferences store the last destination, format, project options, up to 40 saved presets, favorites and ten recent preset names. JSON exports omit media references. Check the names of presets and tracks before sharing. The dialog reads the first video locally to show its framing. | Link to Originals stores references in the document. Copy Media writes separate copies under Media. Remove custom presets in From Preset and reset default options in Settings → Studio. |
| Studio media copies | Appending compatible videos can create persistent files in a folder you choose. Studio uses the copies for editing and playback. | Completed copies remain after cancellation or undo. Check project references before removing them. Masks do not hide the source in a portable collection. |
| User guide | Help opens a local HTML file in your default browser. Search and screenshots work offline. | The browser may keep a local history entry. |
| Auto Captions | Speech recognition uses installed macOS models and the local sequence mix. Auto Captions uses no microphone input and does not upload audio or download models. Recording a voice-over separately requires microphone permission. | Review text before applying it. Saved projects, drafts, subtitles and exports can include private dialogue. |
| Editing and Studio | Waveform data, undo history and Studio points stay in memory. Edit can also write [recovery drafts](#recovery-drafts). Compatible MKV, WebM, AVI and ASF/WMV inputs can require a full working copy in a private system temporary folder. | Save a [project](#edit-projects) to keep an ordinary movie edit. Closing the editor normally releases working copies. A crash can leave temporary media. |
| Exported files | VideoNest stages each output in a hidden `.videonest-…` folder at the chosen destination before saving it under an unused name. | Completed copies remain after batch cancellation. Check the destination for temporary files after an interruption. |
| Repaired copies | VideoNest writes and verifies a temporary file locally in the chosen folder. The saved copy retains embedded metadata and can include unused bytes from the original recording. | Choose a new filename and location. The original stays unchanged. Repair does not redact private data. |
| Settings | macOS preferences for VideoNest, including playback, archiving, language choices, saved filters and the selected and excluded library folders. | Change them in Settings. Remove saved filters in the filter panel. |
| Ratings and sessions | A local SQLite database in `~/Library/Application Support/VideoNest System 3` holds file identities and ratings. Optional folder resume can store paths, playback position, sort order, filters, search text, review scope, sample mode, progress counts and the identities of known, visited, skipped and last-rated videos. | In **Settings → Storage & Privacy**, use **Clear History…** to clear sessions and turn off folder resume. **Clear Ratings…** removes the ratings separately. |
| Library and thumbnails | Indexed paths, file information and previews support the archive index in `~/Library/Caches/VideoNest System 3/Library`. The player also keeps short-lived caches in memory. | Use **File → Archive Library → Clear Index…** to clear the local index, folder list and previews. This leaves original media in place. |
| Temporary playback data | Indexed playback serves data through a local virtual movie. Selected AVI, WebM and MKV files use a bundled helper that receives a read-only file descriptor and returns decoded blocks in memory. Fallback repackaging creates a temporary MOV or MP4. A silent review copy omits the audio. | Normal cleanup releases temporary data when no longer needed. Quit normally. A crash or forced shutdown can leave temporary files. |

The app uses macOS playback services. Only open media from sources you trust.

**Settings → Advanced → System information → Copy Details** places the app and macOS versions, playback engine and helper availability on the system clipboard. You decide whether to share them.

The system player can update Now Playing and macOS media controls. Finder, Recent Items, macOS diagnostics, backups, clipboard sharing, network drives and cloud-synced folders follow their own settings. Removing the app does not automatically erase preferences or review data. Clearing a database is not secure erasure of backups or storage media.

Contact Humble Meteor Studio privately about a security concern. Use synthetic examples and remove paths, account details and private media from any report.

## Edit projects

The optional Media Library stores local references, ratings and collections in the profile. Rebuilding the index can discover newly added files in imported folders. Analysis is started on request. **Collect Project Media** copies selected files, including media used in the project, to the destination you choose. Check its contents before sharing. A recovered source can include the original file's SHA-256 fingerprint.

The optional Scene Collection saves scene names, local source paths, file identities, time ranges, selection and the last collected source position in `NLE Projects/Scenes.vnscenes` in the local profile. Removing a scene from the list leaves the original alone. Opening the collection in Edit checks the selected sources and creates a separate project. The collection can reveal private filenames.

Multitrack projects use a versioned document with checksums and can include a previous revision. A local reference index records known project locations and the paths of referenced files to help prevent accidental moves. It cannot cover projects the app has never opened.

In the original single-timeline editor, **Save Project As…** writes a local `.vnedit` file in the folder you choose. This readable JSON snapshot includes absolute source paths, file identifiers, sizes and modification times, clip order and boundaries, marked ranges, the playhead, selection, zoom, expanded view and picture, audio and export settings. It contains no video, audio, thumbnails, temporary working paths or undo history.

Only open projects you trust. Opening a project checks the referenced originals at their saved paths and can recreate working copies. A path can reveal names of people, folders or mounted drives. Keep the project private and check whether your chosen folder syncs to other devices. Each revision stays on disk until you remove it in Finder. Clearing review history leaves project files alone. Deleting a project leaves the source media and exports in place.

### Multitrack storage

OTIO files include absolute local paths and filenames. Check them before sharing. Folder relinking searches the selected tree locally. Automatic proxy generation is optional and saves its setting in this profile.

The local profile can contain sensitive data even when you never choose Save. The following locations are relative to that profile unless marked as cache data.

| Data | Retention and controls |
| --- | --- |
| `NLE Projects` | Drafts, the recent project list and reference records include local paths. The optional library stores references, names, ratings and groupings in `Library.vnindex`. Clearing the Player archive index does not clear these records. |
| Voice-overs | **Record Voice-over…** asks for microphone access. Saved WAV recordings live under `NLE Projects/Voice-overs`, grouped by project. Keep them with your sources. Undoing placement or clearing a proxy leaves the recording on disk. |
| Audio Units | Optional effects installed on the Mac receive audio for processing. The project can save the effect name, identifiers and parameter values. Local approval persists in preferences across projects. Check the provider’s privacy terms before enabling an effect. |
| Titles, captions and color | Project revisions and drafts can contain dialogue, private labels and embedded LUT data. Importing captions stores editable text independently of the subtitle file. Portable collection omits LUT data unless you enable transfer. A missing table can still reveal its name and checksum. |
| Preview Proxies (cache) | Generated MOV files contain visible source pictures. A file attribute records the original path and checksums for safe cleanup. **Project → Preview Proxies… → Clear Unused Proxies…** checks eligibility across projects. An active, modified or unverifiable copy can remain. The cache limit preference stays in the profile. |
| Export Queue | The local journal can hold frozen project data, file and folder identities, destination paths, status and verification details. **Clear Finished** removes completed entries. **Remove Job…** removes remaining work in that job. Both leave delivered files on disk. Custom export profiles are saved in preferences. |
| Delivery receipts | The queue journal can retain output paths, dates, export profiles, time ranges, revision identifiers and verification data. Use **Clear History…** in the unfiltered **Finished** view to clear receipts. This keeps the files and queued jobs. Clearing completed queue entries alone leaves the receipts in place. |

Collected projects use relative media references. The copied media, filenames, recordings, text, markers, permitted LUTs and embedded metadata may still identify people or places. Inspect the complete folder before sharing it. Analysis and timeline waveform caches reside in memory. Their contents can be recomputed.

### Recovery drafts

For multitrack projects, look under **Recover Multitrack Draft**. The app can store separate drafts for open tabs in `NLE Projects/Drafts`. A saved revision can retain the previous state, including text or references you removed from the current edit.

In the original editor, editing decisions can create local snapshots in the app profile’s `Edit Drafts` folder. Drafts have the same privacy implications as saved projects, including source paths. An ordinary project save, undo back to the saved state or explicit discard retires the current session’s draft. A crash or failed cleanup can leave earlier drafts. Use **File → Recover Edit…** to locate them. After saving a recovered project, remove obsolete drafts in Finder if desired. Clearing review history leaves drafts alone.

## Local profiles and retention

Home can show recent project names and the current review. To resume a review after restarting, enable **Settings → General → Resume folders paused**. Home reads up to three project previews and one review image from eligible local files. Studio can request a fourth project preview. The example scenes on the start screens are bundled with the app. The app drops its in-memory Home previews when leaving Home or hiding history. The eye control hides titles and previews on Home across launches. This setting does not erase the project index, ratings or review history. **Clear Recent Projects** removes project references from the recent list and leaves documents in place.

Project Manager keeps favorite and archived document URLs in local preferences. Removing or clearing a recent item does not clear a favorite, archived entry or named version. Unfavorite and unarchive it separately. The manager lists saved projects when explicitly opened. Hiding Home previews suppresses poster images there as well. Named versions store edits and source paths under the local profile in `NLE Projects/Versions`. They reference media in place and persist separately from recovery drafts. Verify Originals reads media locally.

Production 10.2.0 build 86 uses the existing `VideoNest System 3` profile and preferences. Back up the entire profile, preferences, media and projects before switching versions. Build 61 cannot read a queue journal updated with a new delivery receipt. Follow the [rollback instructions](INSTALLATION.md) before returning to an older version. Finish pending exports in the app that queued them. Quit all versions before switching. Keep the existing folder name. The preview proxy cache uses the sibling Preview Proxies folder next to Library.

The optional **Local Test** build uses `VideoNest 10.2 Development 86` under Application Support and Caches, with separate preferences. It does not automatically import the export queue or review database from earlier builds. Opening a file from a test profile still grants access to that file.

On startup the app can check whether earlier reference folders or queue journals exist so it can offer protection for originals. If you turn on **Settings → Media Protection → Protect media used in older projects**, the app can read reference indexes and queue journals from known earlier profiles, including 8.0, 8.1, 9.0 and 10.x test profiles. The check does not migrate those records or move queue jobs. Added project folder paths persist in preferences until removed. VideoNest examines project documents directly inside each selected folder, including Quick Edit, Studio and portable documents. It can read references in the previous Studio revision to protect recoverable files. Missing or unregistered documents outside the checked locations may be missed. Check the profile before clearing anything.

Cleanup history is saved even when folder resume and duplicate resume are off. It remains until cleared. It contains no copy of the media. Clearing folder sessions, ratings, duplicate results or the library index leaves this move history and ordinary bookmarks intact. A replaced or modified file can lose access to earlier bookmarks while their records remain on disk.

Exported files stay in the location you choose. They can contain identifying images, audio and metadata. Inspect the result before sharing it. Editing is not a privacy or redaction guarantee.

## Camera recordings and upgrades

VideoNest reads nearby camera filenames, lens calibration, audio timing and optional motion samples to validate and display a recording. The app associates reviews with both original files. Camera views and bookmarks are stored locally under `views-v1`. Preview data that you explicitly import may also be stored in the review database. Clearing ratings, history or the archive index leaves saved camera views intact. Remove bookmarks from the 360° menu. PNG exports and clipboard copies are created only on request.

Where available, a volume UUID helps identify the same originals after a disk reconnects. VideoNest can migrate earlier device-based keys when it verifies a matching recording. If the device number changed before that first match, earlier decisions may remain unlinked. Importing Preview data includes all ordinary ratings and folder positions, plus verified camera matches in the selection.

While moving a group, a local recovery journal records source and destination paths. Verify any interrupted move before acknowledging the notice. The app never replays an interrupted move automatically.

When upgrading from 2.2.0 for the first time, VideoNest copies the previous review database into the separate `VideoNest System 3` profile. If you return to 2.2.0 it reads its original database. Production versions 3.0.0 through 3.3.0, 8.0.0, 8.1.0, 8.1.1 and 10.2.0 share the same review database. New decisions stay in that profile. Production preferences use the existing app identifier.

## Studio search, review and delivery

- **Source Search** analyzes selected media on this Mac. The profile file `NLE Projects/SourceSearch.vnindex` can contain file locations, speech, imported text, corrections, image labels and text visible in a frame. Use **Source Search → Remove Index…** for the selected item. A new transcript replaces previous corrections. Removing a search entry leaves media and text already copied to projects in place.
- **Client Review** stores version IDs, edit fingerprints, comments and reviewer names under `Client Reviews/<project-sequence>/Feedback.vnindex` in the profile. These records persist separately from portable projects. The review folder you create includes a rendered movie and an offline HTML page. The viewer can save names, comments and times to a separate JSON file. You choose how to send these files. The browser may retain local history or downloaded copies.
- **Project exchange** can expose paths, clip and track names, metadata and rendered media. AAF folders include the complete reference mix and can contain extra audio before and after the cuts. Check every file in the folder before sharing it. Deleting a project or a feedback file leaves previously shared copies with their recipients.
- **External displays** can show footage away from the main window. Check the selected display before showing private media or sharing your screen. Hiding Home history does not hide an open project or its video output.
