# Compatibility decoder

This directory contains the complete build inputs for the separate AVIDecoder process. The Swift player tries system playback and its container reader first. For selected codec combinations it can serve a virtual QuickTime movie with uncompressed UYVY video and optional PCM audio to AVFoundation. The playback session continues decoding adjacent blocks and can resume from an earlier keyframe for random access. Its decoded block cache is limited to 64 MiB. Total process memory also includes sample tables, decoder state and the system player's own buffers.

## Build and relink

Run from the root of the source tree on Apple silicon with macOS 27 and its developer tools. No Homebrew libraries or network access are needed.

```sh
work=$(mktemp -d)
./Decoder/build.sh "$work/codec" release
"$work/codec/AVIDecoder" --inventory
```

The build verifies [FFmpeg 8.0.4](https://ffmpeg.org/releases/ffmpeg-8.0.4.tar.xz) and both patches, then extracts the archive into a new directory. The release applies CVE-2026-150003.patch to the disabled swscale code and visible-vp8.patch to the VP8 decoder. It removes the generated H.263 decoder entry. See build.sh for hashes, options and component selection. FFmpeg is under LGPL-2.1-or-later in this configuration. The player, wrapper and build scripts are GPL-3.0-or-later. See [notices](../THIRD_PARTY_NOTICES.md).

To modify FFmpeg, edit the extracted sources in `$work/codec/ffmpeg-8.0.4`, rebuild the libraries and relink the wrapper. The inventory comparison flags any changes to the enabled formats or library version. Review intentional changes before updating baseline.txt or inventory.txt in your own copy.

```sh
make -C "$work/codec/ffmpeg-8.0.4" -j 6
./Decoder/link.sh "$work/codec"
./build.sh "$work/VideoNest.app"
install -m 755 "$work/codec/AVIDecoder" "$work/VideoNest.app/Contents/Helpers/AVIDecoder"
codesign --force --sign - "$work/VideoNest.app"
./Tests/Audit.sh "$work/VideoNest.app"
```

The app and standalone helper both default to [release](release.txt). Its demuxers are AVI and Matroska/WebM. The H.263 parser and common routines are dependencies of MPEG-4. The H.263 decoder is not registered. VP8 streams must use visible pictures throughout. The decoder rejects a hidden frame before decoding its picture data, including during stream discovery.

For local development only, pass `preview` instead of `release` in the direct helper build. The matching app build and audit commands take `--format-preview` before the output path. The preview has a separate [inventory](inventory.txt), including Microsoft formats and VP9. The release audit rejects this configuration. The AVI-only `baseline` is available for comparison with older test results.

## Local reader protocol

The player passes a read-only regular file as standard input. The helper has no registered network or file protocol. The separate process is not a security sandbox.

- `--probe CONTAINER` prints width, height, frame-rate numerator and denominator, frame count, sample rate, channels and duration in milliseconds.
- `--block FIRST_FRAME COUNT CONTAINER` writes packed 4:2:2 frames followed by interleaved little-endian 16-bit audio. Sample boundaries use the floor of the absolute frame time multiplied by the sample rate. All three commands accept `avi` or `matroska` for MKV/WebM. The developer preview also accepts `asf`.
- `--serve CONTAINER` prints the same probe line, then accepts newline-delimited commands from a dedicated pipe on descriptor 2. A serial reader owns the output. The video cursor stays open for this movie. A separate PCM cursor opens on the first audio read, so audio read-ahead cannot displace the current picture or advance the video cursor.

Use `V FIRST_FRAME COUNT` for video, `A FIRST_FRAME COUNT` for audio and `S FIRST_FRAME COUNT` for a combined test read. Each payload has a little-endian 32-bit length followed by that many bytes. Stop at the expected total byte count. Send `X` to interrupt a read. Finish consuming the advertised payload, then discard an incomplete response on a zero length. A late cancellation after a complete response is harmless. Only one read may be in flight.

`W FRAME` hints the file cache around each valid skip destination. `P FRAME` is a best-effort request to prepare a costly predicted jump while idle. Neither command produces output. The player limits speculative decoding to a short period after a skip. Closing the movie also stops the helper.

## Playback checks

Use a local constant-rate Xvid or DivX AVI with B pictures and MP3 sound. The test is muted. It waits for fresh pictures during playback and after forward and backward seeks, checks frame capture, then verifies adjacent frames. Use the actual packaged helper to avoid rebuilding it.

```sh
VN_AVI_SECONDS=45 VN_AVI_HELPER="$work/VideoNest.app/Contents/Helpers/AVIDecoder" \
    ./Tests/PlaybackProfiles.sh "/path/to/test.avi"
```

Use a clip longer than the requested playback interval. Expect **Built-in AVI decoder** for the fallback and **Direct from original file** for a normal MP4 control. Test media are not distributed. Distribute the complete corresponding source tree, including this directory and the original source archive, alongside any binaries.

## Skip timing

To compare builds, create one set of clips with a separate development FFmpeg executable with lavfi, x264, x265, libmp3lame, libvpx, Vorbis, Opus and WMA encoding. Allow about 1 GiB of temporary space. Use the same files, machine, optimization level and test settings for both runs. Keep other playback tests idle during timing measurements.

```sh
work=$(mktemp -d)
./Tests/MakeSkipSamples.sh /path/to/ffmpeg "$work/media"
./build.sh "$work/Release.app"
export VN_AVI_HELPER="$work/Release.app/Contents/Helpers/AVIDecoder"
VN_SKIP_SYSTEM=1 VN_SKIP_STRESS=1 ./Tests/SkipLatency.sh "$work/media/"*
```

The optional stress sequence adds simultaneous keys and direction changes at 7 and 20 ms intervals. It checks continued playback at the last destination, reversing at the beginning, pausing and stepping with a skip pending, and closing with requests still queued. Run it separately from `VN_SKIP_COLD_MS`. MPEG fixtures include reordered frames, fractional frame rates and large streams. For directly played local originals over 64 MiB the player issues at most three advisory reads of up to 1 MiB in the three seconds following a skip. A cache hint is not a guarantee of faster storage access.


Use a constant-rate clip routed to the built-in decoder with audio and at least 60 seconds of material. To include system playback or remuxed controls, set `VN_SKIP_SYSTEM=1`. The output identifies the route for each clip. Run the same command on the same files for each build, using the matching source tree and helper. The default sequence starts at 36%, skips five seconds twice in each direction and then sends three rapid skips in each direction.

```sh
VN_AVI_HELPER="$work/VideoNest.app/Contents/Helpers/AVIDecoder" \
    VN_SKIP_REVERSALS=1 ./Tests/SkipLatency.sh "/path/to/test.avi"
```

`frame_ms` measures from the final skip call until a fresh frame at the requested position is available from AVPlayerItemVideoOutput. Physical screen latency is outside this measurement. `motion_ms` measures through the next advancing frame. `playing_ms` measures the player's state and can be much shorter. `offset_ms` compares the displayed sample timestamp to the requested time. The test also requires subsequent motion and an enabled audio track. Use `VN_SKIP_SECONDS` to vary the step, `VN_SKIP_LOOPS` to repeat and `VN_SKIP_SETTLE_MS` to change the gap between groups. Set `VN_SKIP_COLD_MS=6000` to test a single forward jump after the prediction window expires. The OS file cache can still be warm. Choose a long enough file to avoid hitting either end.

## Extended local tests

Use a development FFmpeg executable with lavfi, x264, libvpx, Vorbis, Opus, MP3, WMA, FLAC and experimental DCA encoding for the synthetic fixtures. It stays outside the app. Use a graphical macOS session and Python 3 for the optional timing check. These tests are muted.

```sh
helper="$work/Release.app/Contents/Helpers/AVIDecoder"
./build.sh "$work/Release.app"
./Tests/Audit.sh --format-preview "$work/Preview.app"
./Tests/FormatMatrix.sh /path/to/ffmpeg "$helper"
python3 Decoder/CheckTiming.py "$helper" /path/to/ffmpeg
python3 Decoder/CheckTimedSession.py "$helper" /path/to/ffmpeg
python3 Decoder/CheckSession.py "$helper" /path/to/ffmpeg
```

The matrix exercises native and compatibility paths, audio and subtitle switching, silent review, disabled compatibility, failure recovery, replay, seeking and rapid file changes. The timing check compares flash and tone onsets across block boundaries. The timed session check compares ASF, MKV and WebM picture and PCM reads against uninterrupted decoding, including cancellation, prediction and rewinding to the first audio sample at integer and fractional frame rates. The AVI session check compares decoded bytes across continuous and random reads, interleaved audio and video, cancellation and files with and without a final index. For an optional 15-minute real-time check, pass a constant-frame-rate video with audio longer than 15 minutes to PlaybackProfiles.sh, setting `VN_SOAK_SECONDS=900` and `VN_AVI_HELPER` to the helper path.

## Release checks

Run these optional tests with the release app, Python 3 and a separate FFmpeg executable with the encoders listed above. The matrix checks supported playback, silent review, file switching, fallback, and refusal of unsupported combinations including a VP8 clip with hidden reference pictures.

```sh
helper="outputs/VideoNest System 3.3.0.app/Contents/Helpers/AVIDecoder"
ff=/path/to/ffmpeg
./Tests/FormatMatrix.sh "$ff" "$helper"
python3 -B Decoder/CheckTiming.py "$helper" "$ff"
python3 -B Decoder/CheckSession.py "$helper" "$ff"
python3 -B Decoder/CheckTimedSession.py "$helper" "$ff"
```
