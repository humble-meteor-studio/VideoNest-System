# VideoNest 10.2.0 · Build 86 · Notices

Copyright © 2026 Humble Meteor Studio. The VideoNest application and compatibility helper source are licensed under GPL-3.0-or-later. They come without warranty to the extent permitted by law. See VideoNest-GPL.txt in Contents/Resources/Licenses.

## Compatibility playback

VideoNest uses code from [FFmpeg](https://ffmpeg.org/), copyright the FFmpeg developers, licensed under the GNU Lesser General Public License version 2.1 or later. See FFmpeg-LGPL-2.1.txt alongside this notice. The separate AVIDecoder process statically links selected portions of libavformat, libavcodec, libswresample and libavutil from FFmpeg 8.0.4. The release profile registers AVI and Matroska/WebM demuxers and MPEG-4 Part 2, VP8, MP3, Opus, Vorbis and little-endian 16-bit PCM decoders. The optional developer preview has a different inventory. Run the helper with `--inventory` to identify the included components. No FFmpeg command line program, encoder or network protocol is included.

Humble Meteor Studio modified the FFmpeg build on 13–14 December 2026. We applied a local swscale correction (that library is disabled), restricted VP8 input to visible pictures in the release build and removed H.263 decoder registration from the generated list. MPEG-4 still uses shared routines. The matching VideoNest 10.2.0 source package includes the original FFmpeg archive, both patches, helper source, licenses and scripts in Decoder/. See Decoder/README.md to rebuild, modify or relink the helper. Recipients may modify and reverse engineer the software for debugging those changes. Distribute the matching complete source with the binary or provide equivalent access under the license terms.

## Software provided by macOS

VideoNest uses macOS frameworks and system libraries including AVFoundation, AVKit, Core Media, VideoToolbox, Image I/O, SQLite and the Swift runtime. For supported HEVC tracks in Matroska files, VideoNest reads the original packets and uses the VideoToolbox hardware decoder. The app includes no HEVC decoder or encoder. Apple supplies those components under their respective terms. For exports, proxies and review movies, VideoNest can ask macOS to encode video, including H.264, HEVC and ProRes. Media support also depends on the system and hardware. Project licenses do not grant rights to third-party media or patents held by other parties.

## 360° playback

The ONE R reader, projection code and Metal shader are part of VideoNest. The app uses Apple system frameworks for this playback path and distributes no camera vendor SDK. Insta360 and ONE R identify the tested camera. This project is independent of the camera manufacturer.

## Artwork and formats

The application icon, example scenes on the five start screens and the archipelago image in About are bundled project assets. The source package includes these resources in Brand/. Screenshots can show system interface elements and illustrative media. They are separate from the user's library.

VideoNest includes its own project exchange code. References to AAF, FCPXML, OpenTimelineIO and other formats describe interoperability. They do not imply endorsement or certification. No third-party editing application or interchange SDK is bundled.
