# Install VideoNest 8.1.1

You need a Mac with Apple silicon and macOS 27 or later. No account, additional player or codec pack is required.

**Before you start** — This build is locally signed and has not been notarized by Apple. macOS may block the first launch. Keep this guide open while installing.

## Upgrading from an earlier version

VideoNest System is now **VideoNest**. The app is named `VideoNest.app`. Version 8.1.1 keeps the same project formats, settings, review history and export queue as the production 8.1.0 release. No conversion or profile migration is needed.

Quit all versions before switching. Back up your media, projects and local app data. Version 8.1.1 build 61 uses the same production ratings, sessions and preferences as 3.3.0. With the app closed, preserve a copy of the entire `~/Library/Application Support/VideoNest System 3` folder. Do not copy individual database files while the app is running. A direct upgrade from 2.2.0 copies the older review database on first launch.

If you used a test version, finish exports in that version. Test profiles and export queues stay separate. Before moving files, open **Settings → Studio → Protect Original Media** and decide whether to check earlier project indexes. Add each folder containing project files you want checked. Read the [project compatibility notes](STUDIO-8.1.md#project-compatibility). New transitions, chroma key and masks require VNEDIT 6. Keep your earlier project and its media.

Finder keeps an older version with a different filename. Open **VideoNest.app** from Applications and confirm **VideoNest → About VideoNest** shows 8.1.1 (Build 61). Use only one version at a time. After checking your projects you can keep the earlier app as a backup or move just that app to the Trash. Leave all settings, support folders and project files in place. If needed, update the Dock shortcut and use Open With in Finder.

## Copy the app

1. Open **VideoNest-8.1.1-macOS-arm64.dmg** in Finder. If the disk window stays closed, select **VideoNest 8.1.1** in the Finder sidebar.
2. Drag the VideoNest icon on the left onto the **Applications** folder on the right. Wait for the copy to finish. If asked to replace an app, check which version is already installed before proceeding.
3. Click the eject button next to **VideoNest 8.1.1** in the Finder sidebar.
4. In Finder press **Shift-Command-A** to open Applications. Double-click **VideoNest** there.

If you chose the app ZIP instead, double-click it in Finder, move the extracted app to Applications and continue at step 4. The source ZIP is for building the app yourself.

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

## Check the download

Download SHA256SUMS from the same trusted release. Run the following in Terminal if you saved the disk image in Downloads.

```sh
cd ~/Downloads
shasum -a 256 VideoNest-8.1.1-macOS-arm64.dmg
```

Compare the entire result with the matching line in SHA256SUMS. For the app ZIP, change the filename extension to .zip. Checksums help detect changes to a file. They cannot authenticate the publisher.

## Return to an earlier version

Quit 8.1 before opening the earlier app. If you need the earlier state, preserve a separate copy of the current profile before restoring a complete, known-good backup with every version closed. Restoring an older profile can discard newer ratings and sessions. Use the original project and media with the version that created them. Version 3.3.0 can play a compatible exported movie but cannot open Studio projects.

## Remove VideoNest

Quit the app and move it from Applications to the Trash. Local settings, history and ratings may remain. See [Privacy](PRIVACY.md) for storage locations and clearing options.
