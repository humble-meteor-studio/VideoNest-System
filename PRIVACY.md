# VideoNest System and your data

VideoNest plays local media without an account. It includes no advertising, analytics, crash uploader, cloud library or automatic update service. It does not send viewing history to Humble Meteor Studio.

| Data | Purpose and location | What you control |
| --- | --- | --- |
| Video, audio and subtitle files | Opened from folders you select. Browsing can read neighboring filenames, media metadata and matching subtitle files. The sidebar can read frames from other videos in the folder to generate thumbnails. | Playback reads the originals. Archive and Move to Trash change file locations. Frame export writes a picture or uses the system clipboard. |
| Settings | macOS preferences for VideoNest, including playback, archiving, language choices, saved filters and the selected and excluded library folders. | Change them in Settings. Remove saved filters in the filter panel. |
| Ratings and sessions | A local SQLite database in `~/Library/Application Support/VideoNest System` holds file identities and ratings. Optional folder resume can store paths, playback position, sort order, filters, search text, review scope, sample mode, progress counts and the identities of known, visited, skipped and last-rated videos. | In **Settings → Review**, use **Clear History…** to clear sessions and turn off folder resume. **Clear Ratings…** removes the ratings separately. |
| Library and thumbnails | Indexed paths, file information and previews support the archive index in `~/Library/Caches/VideoNest System/Library`. The player also keeps short-lived caches in memory. | Use **File → Archive Library → Clear Index…** to clear the local index, folder list and previews. This leaves original media in place. |
| Temporary playback data | Indexed playback serves data through a local virtual movie. Selected AVI, WebM and MKV files use a bundled helper that receives a read-only file descriptor and returns decoded blocks in memory. Fallback repackaging creates a temporary MOV or MP4. A silent review copy omits the audio. | Normal cleanup releases temporary data when no longer needed. Quit normally. A crash or forced shutdown can leave temporary files. |

The app uses macOS playback services. Only open media from sources you trust.

The system player can update Now Playing and macOS media controls. Finder, Recent Items, macOS diagnostics, backups, clipboard sharing, network drives and cloud-synced folders follow their own settings. Removing the app does not automatically erase preferences or review data. Clearing a database is not secure erasure of backups or storage media.

Contact Humble Meteor Studio privately about a security concern. Use synthetic examples and remove paths, account details and private media from any report.
