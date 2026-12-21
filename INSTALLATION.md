# Install VideoNest 10.2.0 · Build 86

You need a Mac with Apple silicon and macOS 27 or later. This production-profile candidate is signed locally (ad hoc) and has no Apple notarization. Only use a trusted copy. No account, additional player or codec pack is required.

## Upgrading from an earlier version

1. **Finish exports in the version that queued them.** Check their output paths and save your work. Quit all versions. Keep the earlier app or its installer. Do not run two versions together.
2. **Make a complete backup before first launch.** Include `~/Library/Application Support/VideoNest System 3` and the preferences for `app.humblemeteor.videonest.system`. A full Mac backup can preserve both. Keep the folder name and contents together, including databases, adjacent files, queues and project backups. Also back up projects, linked originals, Studio media copies, recordings and exported files wherever you saved them.
3. **Plan for a shared profile.** Production 8.1.1 build 61 and 10.2.0 build 86 use the same local profile. Build 61 cannot read newer queue journals, including version 4 written for a delivery receipt, or VNEDIT 10 projects. Test builds have separate preferences and queues. Opening a production copy does not merge them. See [project compatibility](PROJECTS-8.0.md).
4. **Try copies first.** After launch, check **VideoNest → About VideoNest** for 10.2.0 (Build 86). Open a duplicate project, use Save As under a new name, then reopen it. Check media, ratings, export destinations and a short rendered sample. Keep the earlier documents unchanged.
5. Before moving recordings, open **Settings → Media Protection**. Enable **Protect media used in older projects** if appropriate and choose **Add Project Folders…** for each folder containing unregistered documents. Add nested folders separately. Reconnect offline drives before checking.

## Check the download

Compare the exact package filename and its complete SHA-256 value with the matching entry in the checksums supplied with that build. In Terminal, type `shasum -a 256 ` with a trailing space, drag the unopened DMG or ZIP into the window and press Return. Stop if the values differ. A checksum alone cannot establish the publisher’s identity.

## Copy the app

1. Open the verified disk image and drag **VideoNest.app** to **Applications**. For an app ZIP, extract it first and move the app there. A source ZIP contains the [build files](README.md#build-and-test).
2. If Finder asks to replace an app, check its version and make sure you have the earlier copy and backups first. Wait for copying to finish. Eject the disk image if you used one.
3. In Finder press **Shift-Command-A** and open **VideoNest**. Check About before opening projects. The production app offers Finder handlers. To choose a player for a file type, use **Settings → Playback → Default video player**. This optional change applies to your account.

## If Apple cannot verify VideoNest

Only proceed if you trust the source and your Mac allows it. **Stop if macOS reports damage or malware, or if the download checksum does not match.** Leave system security protections enabled.

1. For the alert that Apple could not verify the app, choose **Done** to close the alert and keep the app. **Move to Trash** removes it.
2. Open **Apple menu → System Settings → Privacy & Security**. Stay on that page and scroll to **Security**. App Management is a different section.
3. Find the message for **VideoNest** and click **Open Anyway**. Authenticate if asked and confirm **Open**.
4. If the button is missing, try opening VideoNest from Applications once more and return to Privacy & Security. If the option is still unavailable, stop and check with your administrator.

[Apple’s guide to safely opening apps](https://support.apple.com/en-us/102445)

## Play your first video

Choose **Help → VideoNest User Guide** for the complete offline guide or **Help → Help for This Workspace** for the current task.

Choose **File → Open** and select a local video. Try a copy first. Archive moves the original file to a subfolder and Move to Trash sends the original to the Trash. Use Space to play or pause and the up and down arrows to switch files. See [supported formats](FORMATS.md) for playback limits.

## Return to an earlier version

1. Finish exports, save new projects separately and quit every version. Preserve the entire newer profile, preferences, documents, recordings and outputs in a **second** backup. Keep the pre-upgrade backup unchanged.
2. Restore the earlier app and the **complete matching pre-upgrade profile and preferences** with all versions closed. Never combine individual queue journals or database files from two backups. Earlier versions may refuse the updated journal even if every job finished. Restoring an old profile brings back the ratings and sessions from that date.
3. Open the earlier app with the untouched earlier project and its original media. Check **About**, source links, ratings and pending jobs. Verify destinations against existing output files before resuming anything. Choose fresh names for new exports. To watch a newer cut in an older player, use a compatible rendered movie.

## Remove VideoNest

Quit the app and move it from Applications to the Trash. Local settings, history and ratings may remain. See [Privacy](PRIVACY.md) for storage locations and clearing options.
