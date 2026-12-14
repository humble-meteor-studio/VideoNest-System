# VideoNest System

**2.0.0** · Apple silicon · macOS 27 or later · [GPL-3.0-or-later](LICENSE)

Review a folder of local videos on your Mac. Move between clips with the arrow keys, step through a paused shot and compare possible duplicates. Quick Review plays short samples from different points in a video. Ratings, folder sessions and the optional index stay on the Mac.

[Download VideoNest System 2.0.0 for Mac](https://github.com/humble-meteor-studio/VideoNest-System/releases/tag/videonest-system-v2.0.0)

The app is locally signed and has not been notarized by Apple. macOS may block the first launch. Read the installation guide before opening the app.

[Installation](INSTALLATION.md) · [Formats](FORMATS.md) · [Privacy](PRIVACY.md) · [Security](SECURITY.md)

## Getting started

Open a movie or folder from File. Try a copy first. **Archive and Move to Trash affect the original files.** Archive creates a subfolder beside the selected video if needed. You can change its name and shortcut in Settings.

| Action | Default shortcut |
| --- | --- |
| Previous or next file | ↑ or ↓ |
| Play or pause | Space |
| Jump while playing | ← or → |
| Step one frame while paused | ← or → |
| Toggle full screen | Double-click the video |
| Zoom | Pinch or ⌘+ and ⌘− |
| Pan when zoomed | Two-finger scroll |
| Archive | A |
| Move to Trash | ⌘⌫ |

For the most predictable playback use H.264 and AAC in MP4. The app relies on macOS decoders. HEVC (H.265) requires direct macOS playback, such as a compatible MP4 or MOV. Compatibility playback cannot open HEVC in MKV. Other compatible tracks can be read through a local virtual movie or repackaged into a temporary file. Check [format support](FORMATS.md) before relying on an archive of older files.

## Build and test

Use an Apple silicon Mac with macOS 27 or newer, Swift 6 and the macOS 27 SDK or newer. From a fresh checkout or the extracted source directory, run the following.

```sh
./Tests/run.sh
./build.sh
./Tests/Audit.sh "outputs/VideoNest System 2.0.0.app"
```

The build has no package downloads. Swift Package Manager compiles the executable, then the script adds the icon, notices and license and applies a local signature. It stops if the destination exists. To use a different destination, pass an unused path ending in .app to build.sh and audit that same path. The Swift source for the icon is included in Brand.

Run `./Tests/run.sh` to check local file boundaries, subtitle handling, media headers, MPEG timing policy, Matroska audio grouping, display geometry, AVI sample layout and invalid packets. The audit checks the app inventory, platform, signature, library paths, document roles and bundled notices. For a playback check, use a copy of a known local MP4, seek forward and back, pause, step and switch files. See [installation](INSTALLATION.md) for a clean-machine test.

For a repeatable, muted playback test, pass local constant-frame-rate test clips with sound and more than three seconds of material to `./Tests/PlaybackProfiles.sh`. The test uses the player to seek to 78% and back to 12%, checks decoded pictures and verifies both step directions at one second. For HEVC clips the test also checks that the original file is the playback source. Use a graphical macOS session with access to the system decoders. No test media or external tools are bundled.

## License

Copyright © 2026 Humble Meteor Studio. You may redistribute and modify this software under the GNU General Public License, version 3 or any later version. It comes without warranty to the extent allowed by law. See [LICENSE](LICENSE) and [component notices](THIRD_PARTY_NOTICES.md).
