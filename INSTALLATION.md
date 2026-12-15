# Install VideoNest System 3.0.0

You need a Mac with Apple silicon and macOS 27 or later. No account, additional player or codec pack is required.

**Before you start** — This build is locally signed and has not been notarized by Apple. macOS may block the first launch. Keep this guide open while installing.

## Upgrading from an earlier version

Quit VideoNest System first. The version is part of the filename, so copying 3.0.0 may leave the old app in Applications. Once you have tested 3.0.0, you can move the older app to the Trash. Keep your local settings, ratings and library data in place.

## Copy the app

1. Open **VideoNest-System-3.0.0-macOS-arm64.dmg** in Finder. If the disk window stays closed, select **VideoNest System 3.0.0** in the Finder sidebar.
2. Drag the VideoNest icon on the left onto the **Applications** folder on the right. Wait for the copy to finish. If asked to replace an app, check which version is already installed before proceeding.
3. Click the eject button next to **VideoNest System 3.0.0** in the Finder sidebar.
4. In Finder press **Shift-Command-A** to open Applications. Double-click **VideoNest System 3.0.0** there.

If you chose the app ZIP instead, double-click it in Finder, move the extracted app to Applications and continue at step 4. The source ZIP is for building the app yourself.

## If Apple cannot verify VideoNest

Only proceed if you trust the source and your Mac allows it. **Stop if macOS reports damage or malware, or if the download checksum does not match.** Leave system security protections enabled.

1. For the alert that Apple could not verify the app, choose **Done** to close the alert and keep the app. **Move to Trash** removes it.
2. Open **Apple menu → System Settings → Privacy & Security**. Stay on that page and scroll to **Security**. App Management is a different section.
3. Find the message for **VideoNest System** and click **Open Anyway**. Authenticate if asked and confirm **Open**.
4. If the button is missing, try opening VideoNest from Applications once more and return to Privacy & Security. If the option is still unavailable, stop and check with your administrator.

[Apple’s guide to safely opening apps](https://support.apple.com/en-us/102445)

## Play your first video

Choose **File → Open** and select a local video. Try a copy first. Archive moves the original file to a subfolder and Move to Trash sends the original to the Trash. Use Space to play or pause and the up and down arrows to switch files. See [supported formats](FORMATS.md) for playback limits.

## Check the download

Download SHA256SUMS from the same trusted release. Run the following in Terminal if you saved the disk image in Downloads.

```sh
cd ~/Downloads
shasum -a 256 VideoNest-System-3.0.0-macOS-arm64.dmg
```

Compare the entire result with the matching line in SHA256SUMS. For the app ZIP, change the filename extension to .zip. Checksums help detect changes to a file. They cannot authenticate the publisher.

## Remove VideoNest System

Quit the app and move it from Applications to the Trash. Local settings, history and ratings may remain. See [Privacy](PRIVACY.md) for storage locations and clearing options.

## Testing an isolated release candidate

Open the RC from a writable local folder. It keeps its own preferences and review data, and leaves Finder associations unchanged. Open files from inside the app or drag them onto its window. Test file moves on copies. A separate profile does not make copies of your videos. After testing, quit the RC before returning to the installed version.
