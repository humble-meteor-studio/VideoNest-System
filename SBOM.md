# Software bill of materials

**VideoNest System 8.1.0 · Build 60 · Production profile**

This source inventory describes the inputs selected by `./build.sh`. Verify an actual application separately with [the audit procedure](README.md#build-and-test).

| Component | Origin and version | Use | License or terms |
| --- | --- | --- | --- |
| VideoNest, Nest360, Sphere shader, AVIDecoder wrapper | This source tree, 8.1.0 | Main executable, 360° support, separate helper | [GPL-3.0-or-later](LICENSE) |
| Offline guide | [Manual](Manual) | Local HTML, styles, scripts and synthetic test images from the studio | [GPL-3.0-or-later](LICENSE) |
| App icon | [Brand](Brand) | Copied by the build script | Studio asset. Confirm redistribution rights with the package review. |
| FFmpeg | 8.0.4, local helper build `8.0.4-videonest-local` | Static subsets of libavformat, libavcodec, libswresample and libavutil in AVIDecoder | [LGPL-2.1-or-later](Decoder/FFmpeg-LGPL-2.1.txt) and [notices](THIRD_PARTY_NOTICES.md) |
| Apple frameworks, system libraries and runtime | Provided by the target Mac | Includes SwiftUI, AppKit, AVFoundation, AVKit, Core Media, Core Video, Core Image, Core Text, Image I/O, VideoToolbox, Speech, Metal, Accelerate, CryptoKit, SQLite and Swift runtime services | Platform terms. No separate installer in this project. |

[Package.swift](Package.swift) declares local targets only. The Edit paths for picture grading, titles, mixing, voice recording, proxy creation and export use project code and macOS services. The production build has no step to include a third-party model, LUT pack, font collection, external player, FFmpeg command-line tool or FFmpeg encoder. Test tools for generating fixtures are separate.

## Decoder provenance

The [release inventory](Decoder/release.txt) lists AVI and Matroska/WebM demuxers and MPEG-4 Part 2, VP8, MP3 float, Opus, Vorbis and little-endian 16-bit PCM decoders. No protocols are registered. Developer preview and baseline inventories describe other builds. [Build](Decoder/build.sh) and [link](Decoder/link.sh) scripts select components and compare the helper inventory.

| Input in Decoder | SHA-256 |
| --- | --- |
| `ffmpeg-8.0.4.tar.xz` | `4ac09a40b68b0d5328c195b264ed92021d821bfc26dfba80c3be25c47aec2e3a` |
| `CVE-2026-150003.patch` | `148ac7a33d5e7c3fff9ff7d833d6ee9509d50011825125280f3120c34e8d92b5` |
| `visible-vp8.patch` | `24c69a952390d48cd1dee7eb9dc49b9553b065710aa27a6b343298447ea7aac5` |

The build applies the local swscale change even though that library is disabled. The release profile also restricts VP8 pictures and the build removes generated H.263 decoder registration. See [decoder sources and relinking](Decoder/README.md). These hashes identify source inputs. They do not certify the security status or legal clearance of any package. Recheck current advisories, asset rights and corresponding source before distribution.
