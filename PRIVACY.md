# VideoNest System and your data

VideoNest plays local media without an account. It includes no advertising, analytics, crash uploader, cloud library or automatic update service. It does not send viewing history to Humble Meteor Studio.

| Data | Purpose and location | What you control |
| --- | --- | --- |
| Video, audio and subtitle files | Opened from folders you select. Browsing can read neighboring filenames, media metadata and matching subtitle files. The sidebar can read frames from other videos in the folder to generate thumbnails. | Playback reads the originals. Rename, Move, Archive and Move to Trash change file locations. In Duplicate Review, Remove moves an original to the Trash immediately. Frame export writes a picture or uses the system clipboard. |
| Video health and duplicate checks | The checks read local files in the chosen scope. Including subfolders expands that scope. Video health results and paths are held in memory for the session. | Cancel the check or clear health results. A check alone never creates a repaired copy. |
| Duplicate Review | By default the review stays in memory. Visual and audio fingerprints are cached in memory only. Enabling **Options → Resume after restart** saves paths, file metadata, match summaries, protected folders, choices and position in `DuplicateReview-v1.plist` in the local review profile. It does not save media, undo receipts or an executable cleanup plan. | Turn off resume to remove the checkpoint, or use **Clear Review** to forget the current results too. |
| Repaired copies | VideoNest writes and verifies a temporary file locally in the chosen folder. The saved copy retains embedded metadata and can include unused bytes from the original recording. | Choose a new filename and location. The original stays unchanged. Repair does not redact private data. |
| Settings | macOS preferences for VideoNest, including playback, archiving, language choices, saved filters and the selected and excluded library folders. | Change them in Settings. Remove saved filters in the filter panel. |
| Ratings and sessions | A local SQLite database in `~/Library/Application Support/VideoNest System 3` holds file identities and ratings. Optional folder resume can store paths, playback position, sort order, filters, search text, review scope, sample mode, progress counts and the identities of known, visited, skipped and last-rated videos. | In **Settings → Review**, use **Clear History…** to clear sessions and turn off folder resume. **Clear Ratings…** removes the ratings separately. |
| Library and thumbnails | Indexed paths, file information and previews support the archive index in `~/Library/Caches/VideoNest System 3/Library`. The player also keeps short-lived caches in memory. | Use **File → Archive Library → Clear Index…** to clear the local index, folder list and previews. This leaves original media in place. |
| Temporary playback data | Indexed playback serves data through a local virtual movie. Selected AVI, WebM and MKV files use a bundled helper that receives a read-only file descriptor and returns decoded blocks in memory. Fallback repackaging creates a temporary MOV or MP4. A silent review copy omits the audio. | Normal cleanup releases temporary data when no longer needed. Quit normally. A crash or forced shutdown can leave temporary files. |

The app uses macOS playback services. Only open media from sources you trust.

The system player can update Now Playing and macOS media controls. Finder, Recent Items, macOS diagnostics, backups, clipboard sharing, network drives and cloud-synced folders follow their own settings. Removing the app does not automatically erase preferences or review data. Clearing a database is not secure erasure of backups or storage media.

Contact Humble Meteor Studio privately about a security concern. Use synthetic examples and remove paths, account details and private media from any report.

## Camera recordings and upgrades

VideoNest reads nearby camera filenames, lens calibration, audio timing and optional motion samples to validate and display a recording. The app associates reviews with both original files. Camera views and bookmarks are stored locally under `views-v1`. Preview data that you explicitly import may also be stored in the review database. Clearing ratings, history or the archive index leaves saved camera views intact. Remove bookmarks from the 360° menu. PNG exports and clipboard copies are created only on request.

Where available, a volume UUID helps identify the same originals after a disk reconnects. VideoNest can migrate earlier device-based keys when it verifies a matching recording. If the device number changed before that first match, earlier decisions may remain unlinked. Importing Preview data includes all ordinary ratings and folder positions, plus verified camera matches in the selection.

While moving a group, a local recovery journal records source and destination paths. Verify any interrupted move before acknowledging the notice. The app never replays an interrupted move automatically.

When upgrading from 2.2.0 for the first time, VideoNest copies the previous review database into the separate `VideoNest System 3` profile. If you return to 2.2.0 it reads its original database. Versions 3.0.0, 3.1.0, 3.2.0 and 3.3.0 share the same review database. New decisions stay in that profile. Production preferences use the existing app identifier. All 3.0 release candidates share their test profile. Quit one before opening the other. The isolated RC series uses `VideoNest System 3 RC` with separate preferences. It does not upgrade the installed profile.
