# VideoNest System

**2.1.0 · Build 11** · Apple silicon · macOS 27 or later · [GPL-3.0-or-later](LICENSE)

Review a folder of local videos on your Mac. Move between clips with the arrow keys, step through a paused shot and compare possible duplicates. Quick Review plays short samples from different points in a video. Ratings, folder sessions and the optional index stay on the Mac.

[Published releases for Mac](https://github.com/humble-meteor-studio/VideoNest-System/releases)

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

For the most predictable playback use H.264 and AAC in MP4. The app uses macOS playback first. A limited FFmpeg helper handles selected Xvid and DivX AVI files with B pictures and VP8 video with one visible picture per frame in WebM or MKV. The player also supports selected MKV files with H.264 and FLAC. HEVC (H.265) requires direct macOS playback, such as a compatible MP4 or MOV. Compatibility playback cannot open HEVC in MKV. Other compatible tracks can be read through a local virtual movie or repackaged into a temporary file. Check [format support](FORMATS.md) before relying on an archive of older files.

## Build and test

Use an Apple silicon Mac with macOS 27 or newer, Swift 6 and the macOS 27 SDK or newer. From a fresh checkout or the extracted source directory, run the following.

```sh
./Tests/run.sh
./build.sh
./Tests/Audit.sh "outputs/VideoNest System 2.1.0.app"
```

The default build creates the release configuration. Its [decoder inventory](Decoder/release.txt) is checked during the build and audit. The optional developer profile has a separate inventory. Its results do not describe the release download.

The build compiles a limited FFmpeg helper from the included source archive without downloads. Swift Package Manager compiles the executable, then the script adds the icon, notices and license and applies a local signature. It stops if the destination exists. To use a different destination, pass an unused path ending in .app to build.sh and audit that same path. The Swift source for the icon is included in Brand.

Run `./Tests/run.sh` to check bounded file-cache hints, local file boundaries, subtitle handling, media headers, MPEG timing policy, Matroska audio grouping, display geometry, AVI sample layout and invalid packets. The audit checks the app inventory, platform, signature, library paths, document roles and bundled notices. For a playback check, use a copy of a known local MP4, seek forward and back, pause, step and switch files. See [installation](INSTALLATION.md) for a clean-machine test.

For a repeatable, muted playback test, pass local constant-frame-rate test clips with sound and more than three seconds of material to `./Tests/PlaybackProfiles.sh`. The test uses the player to seek to 78% and back to 12%, checks decoded pictures and verifies both step directions at one second. For HEVC clips the test also checks that the original file is the playback source. Use a graphical macOS session with access to the system decoders. See [decoder build and test instructions](Decoder/README.md).

### Skip regression tests

See [Skip timing](Decoder/README.md#skip-timing) for the muted playback test and the synthetic fixtures for MPEG program streams, transport streams and other playback paths. Use the release helper for the standard sample set.

## License

Copyright © 2026 Humble Meteor Studio. You may redistribute and modify this software under the GNU General Public License, version 3 or any later version. It comes without warranty to the extent allowed by law. See [LICENSE](LICENSE) and [component notices](THIRD_PARTY_NOTICES.md).
