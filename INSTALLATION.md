# VideoNest System 2.0.0

VideoNest System requires an Apple silicon Mac running macOS 27 or later. No account, additional media player, codec pack or developer tools are needed to run the app.

## Install

1. Obtain the app ZIP and SHA256SUMS from the same trusted release. The corresponding source ZIP is available separately. To check for a damaged download, use the command below in the download folder and compare the result with the matching line in SHA256SUMS.
2. Double-click the ZIP in Finder. Move **VideoNest System 2.0.0.app** into Applications. Do not replace a different app.
3. Open the app. It has a local signature and has not been notarized by Apple. macOS may block a downloaded copy because the developer cannot be verified. Only if you trust the source and your Mac allows it, follow [Apple’s instructions for opening an app](https://support.apple.com/en-us/102445) for that specific app. After the first attempt, check System Settings → Privacy & Security for Open Anyway. If the option is unavailable, stop and check your Mac’s policy. Stop if the checksum differs or macOS reports damage or malware. Do not disable system security.
4. Choose File → Open and select a trusted movie. Grant access only to the folders you intend to use.

```sh
shasum -a 256 VideoNest-System-2.0.0-macOS-arm64.zip
```

Checksums detect changes to the archive. They do not authenticate the publisher. A managed Mac may require administrator approval.

## First-run check

Use copies of two short H.264/AAC MP4 files. Open one from Finder using Open With. Confirm that it plays with sound, then jump forward and back. Press Space, step with the left and right arrows and use the down arrow to open the next file. Quit with Command-Q and reopen. Check that the app can be used without a network connection. If playback fails, review FORMATS.md and the Mac's audio output.

## Remove

Quit VideoNest System and move the app to Trash. The app does not install background services. Ratings and other local data can remain. See PRIVACY.md for their locations and clearing options.
