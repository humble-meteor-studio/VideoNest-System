# VideoNest media support

For the most predictable playback, choose **MP4 with H.264 video and AAC audio**. VideoNest plays local files on Apple silicon with macOS 27 or later. It uses macOS playback first and includes a limited compatibility decoder. A file extension identifies a container, and the tracks inside determine whether it plays.

This guide covers VideoNest 10.2.0 build 86. The playback tables include results from earlier versions. A file can play through a compatibility path even when macOS cannot generate previews or edit its original tracks.

**Finder file types.** The production app offers alternate handlers for 20 video extensions, including VOB and DIVX, plus eight audio extensions and VNEDIT projects. Choosing VideoNest under **Settings → Playback → Default video player** affects the selected macOS file type. A file association promises neither decoding nor editing. Test the actual picture, sound, seeking and intended output.

## Studio compatibility copies

In an existing project, [append media](Manual/index.html#media) to prepare persistent MOV or MP4 files. A single mixed project was tested with MKV H.264 and AAC, AVI Motion JPEG and PCM, WebM VP9 and Opus, and ASF Motion JPEG and PCM. This test included linked audio, undo, redo and movie export. The table below describes the original files. The multitrack editor uses the prepared copies.

The original filename extension alone cannot establish compatibility. HEVC in MKV and VP8 do not have this editing route. Unsupported tracks, including embedded subtitles that cannot be retained, can prevent preparation. Local captions were tested with 22.05 kHz mono AIFF and 48 kHz stereo WAV in build 60. Review wording and timing before applying a draft.

## Format matrix

Read each row as a limited combination. **Native** means the installed macOS frameworks must be able to read, index and decode the actual tracks. **Original editor** means the single-timeline workflow described under [Edit Video](#edit-video-and-audio-export). Its temporary compatibility routes do not automatically carry over to multitrack projects. **Earlier sample** refers to development fixtures described below. An unverified cell provides no assurance for other files.

| Container | Picture | Sound | Player | Edit preview | Editing | Stream copy | Re-encode |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MOV | H.264, SDR | PCM or silent | Native | Native and generated proxy | Both editors, compatible sources | Restricted multitrack copy when eligible | Multitrack H.264 with PCM or AAC |
| MP4, M4V or MOV | H.264 | AAC | Native | Native | Both editors, compatible sources | Original editor may copy. Multitrack renders | Multitrack MOV uses PCM, MP4 uses AAC |
| MP4 or MOV | HEVC | AAC or silent | Native where supported | Native, SDR project preview | Native import subject to decode | Original editor may copy. Multitrack renders | SDR or HEVC HLG with a compatible sequence and encoder |
| QT or MOV | ProRes | PCM | Earlier sample | Depends on native import | Check source and output individually | No multitrack packet copy | Test before use |
| MKV | H.264 | AAC, FLAC or silent | Compatibility | Original editor, earlier samples | Original editor on compatible tracks | Earlier silent sample only | Earlier audio samples |
| MKV | HEVC Main or Main 10, 4:2:0 | AAC-LC or silent | Restricted hardware playback | No Edit route | Unsupported | No | No |
| AVI | Baseline H.264 or Motion JPEG | PCM 16-bit | Check playback path | Original editor, earlier samples | Original editor, selected sources | Unverified | Earlier samples |
| AVI | Xvid or DivX | Supported audio or silent | Limited helper | No general Edit route | Unverified | Unverified | Unverified |
| ASF | Motion JPEG | PCM 16-bit | Check playback path | Original editor, earlier sample | Original editor, selected sources | Unverified | Earlier sample |
| WebM | VP9 | Opus | Compatibility | Original editor, earlier sample | Original editor, selected sources | Unverified | Earlier sample |
| WebM or MKV | VP8 | Supported audio or silent | Limited helper | No Edit route | Unsupported | No | No |
| MPG or MPEG | MPEG-1 or MPEG-2 | MP2 | Earlier system sample | No Edit route | Unsupported | No | No |
| TS, MTS or M2TS | H.264 | AC-3 or supported AAC | Earlier system samples | No Edit route | Unsupported | No | No |
| WAV | None | PCM | Native | Audio timeline | Multitrack, including narration | No | Mix to PCM |
| PNG | Single still | None | Outside movie matrix | Image I/O | Multitrack layer | No | Composite into H.264 |
| Paired ONE R INSV | Two lens streams | Camera sound | Camera viewer | 360° Studio | Studio framing | No multitrack copy | Flat Studio export |

### New project timelines

Automatic uses the first decodable Studio video, including its display orientation. Supported timeline rates are 23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 100, 119.88 and 120 fps. The 119.88 setting uses 120000/1001 fps. 5K and 8K are timeline sizes. Check codec availability and playback performance on your Mac before committing large projects. For other rates, choose a preset or a custom timeline. Variable-rate material is placed on a fixed-rate timeline. Even dimensions from 16 to 8192 pixels per side are accepted for setup. Delivery remains subject to the selected encoder and hardware. Project setup does not extend player-only formats to Studio.

### Multitrack output

The project records presentation times on a 35,280,000-tick clock. Cuts use an exclusive end. The importer accepts at most four million picture timestamps per source. A VFR preview proxy must retain all presentation times and the total duration. The final render samples the selected sequence frame rate. A fixed-rate export can repeat or omit source pictures.

- **Picture.** Rec.709 SDR supports H.264 (8-bit), HEVC (8-bit or Main 10) and ProRes 422 or 422 HQ (10-bit 4:2:2). For Rec.2100 HLG, select a 10-bit HLG sequence and HEVC Main 10 MOV with a compatible encoder. HLG uses original media. Check the rendered picture on a suitable display. The on-screen preview is SDR.
- **Sound.** Rendered MOV files can contain 32-bit floating-point PCM. Audio Only supplies PCM in MOV. Choose mono, stereo, 5.1, 7.1 or 3–8 discrete channels at 44.1, 48 or 96 kHz. H.264 MP4 uses AAC when sound is present and requires mono or stereo at 44.1 or 48 kHz. Choose alternate tracks explicitly. Use Delivery Set for a WAV mix or stems in 16-bit, 24-bit or 32-bit float.
- **Transfer.** OTIO and FCPXML exchange a subset of cuts with local paths. A rendered segment has no extra handles. Linked media may reveal unmasked footage. CMX EDL is limited to simple single-track picture edits. AAF audio (Beta) requires 48 kHz. Check its WAV files, handles, channel order and sync against the reference before use. See [exchange details](Manual/index.html#exchange).
- **Copy Video** requires one unchanged, unrotated H.264 MOV picture spanning the interval. Its original dimensions and constant frame grid must match the sequence. Reordering, effects, picture keys, in-picture titles and unsafe boundaries rule out this path. Use full sync samples for both boundaries or the source end for Out. **Snap to Keyframe** is an explicit choice. Changed audio can be remixed to PCM when the picture is eligible.
- **Original Quality** also requires either no audio or one unchanged, aligned linear PCM track from the same source with matching rate and channel count. It copies eligible media packets into a new container. It does not duplicate the original file or promise to retain metadata. Partial re-encoding within compressed picture groups remains outside the delivery choices.
- **Text** can be rendered into the picture or exported as separate SRT or WebVTT cues. Project styling does not travel in a plain sidecar. Burned captions and titles require rendering. Embedded input subtitles are not automatically transferred.
- **Verification** decodes the staged multitrack output through the end, checks expected tracks, duration and timestamp continuity, and checks source identity before publication to the chosen local folder. Visual match, intelligibility and perceived sync still need review. The original editor uses separate checks described below.

## Visual Review and Storyboard

The grid uses local thumbnails and silent samples. Storyboard requests a picture at each displayed time. It can try a compatible local video track when native timing is unavailable. If a picture cannot be decoded, select its timestamp. If duration is unknown, open the file in the player or enter a time in seconds. A jump still requires a playable, seekable file.

A synthetic two-second sample request decoded H.264 in MP4, MOV, MKV and TS, plus MPEG video in a program stream. The tested H.264 AVI, WebM and WMV samples had no preview at that position. These checks cover a single timestamp per fixture. They do not establish format-wide support. Camera groups use their existing 360° preview and bookmarks.

## Edit Video and audio export

This section describes the original editor. For multitrack projects use the [multitrack output rules](#multitrack-output).

The editor opens unprotected local MP4, M4V and MOV files with tracks macOS can read and combine. For a recovered recording, first save and inspect a repaired copy.

With **Play additional video formats** enabled, the editor can repackage selected other inputs as private temporary MP4 or MOV files. Allow space for a full working copy of each original plus the output. The original paths stay in the timeline and project. The editor checks the files again before export.

### Compatibility samples

The following synthetic inputs passed muted preview and a two-second export. Independent decoding checked the first and last pictures and the test tone where present. The silent MKV selection copied streams. The other six selections required re-encoding. Different tracks, timing or cut points can change the result.

| Container | Tested video | Tested sound |
| --- | --- | --- |
| MKV | H.264 | AAC, FLAC or no audio |
| AVI | Baseline H.264 or Motion JPEG | 16-bit PCM |
| ASF | Motion JPEG | 16-bit PCM |
| WebM | VP9 | Opus |

**Playback support is broader than editing support.** The editor rejects HEVC in MKV, VP8 and inputs that need a silent playback fallback. It also rejects MKV or WebM inputs with embedded subtitles, attachments, chapters or unsupported alternate audio, even when another soundtrack plays. Tests confirmed rejection of DTS alongside AAC, VP9 with Vorbis, ASF with WMA and a WMV2 sample. The editor can inspect WMV containers, but the successful ASF sample used Motion JPEG. MPEG program and transport streams remain outside Edit Video.

### Output choices

| Setting | Effect |
| --- | --- |
| Container | **Automatic** chooses MOV when the first exported clip comes from MOV and MP4 otherwise. Select **MP4** or **MOV** to request a specific container. |
| Resolution | Keep **Source** or limit the frame to 4K UHD, 1080p, 720p or 480p. The limit preserves aspect ratio, follows portrait orientation and avoids enlarging a smaller source. |
| Encoding quality | **High** uses the macOS high-quality preset for a single source. For multiple sources it encodes 8-bit H.264 with stereo AAC when sound is present. **Balanced** and **Compact** use the same video and audio formats at lower target bitrates. Check the export summary for changes to HDR, bit depth and channel count. Quality applies only during re-encoding. Size estimates are approximate. |
| Copy streams | Requires compatible tracks, timing, orientation and verified boundaries. Candidates include matching H.264 or HEVC video in supported containers and optional AAC audio. macOS must support the requested destination. |
| Re-encode | May be required for a cut between keyframes or audio packets, a picture change, resizing, silent gaps or different clip formats. **Always re-encode** also requests it for an otherwise copyable movie. Quality may change. |
| Sound with video | Choose one track index for the sequence or mute it. The default first track permits silent gaps. A higher index must be available in every clip. |
| Audio only | **Save audio only** creates M4A. The selected range needs usable sound throughout. Remove silent clips or export a movie instead. |

Cropping uses the displayed orientation before rotation. Later clips fit the first output canvas. The editor uses the first video track and omits extra tracks, embedded subtitles and separate subtitle files from exports. Metadata can change. Check portrait footage, variable frame rates and every join in the saved movie.

VideoNest verifies a temporary output in the destination folder before saving it under an unused name. Checks cover playability, track counts, timing, available audio and pictures near segment boundaries. They cannot establish visual quality or audible sync.

## Insta360 ONE R originals

| Input | Result |
| --- | --- |
| ONE R 5.7K AVC, 30000/1001 fps, matching INSV lens files 00 and 10 | One 360° item in the regular list. The player decodes both originals locally and projects the view using Metal. No prior export required. |
| Matching LRV role 11 with an INSV extension | Optional fast scrub preview. Final frames come from the originals. |
| Valid pair with an inconsistent preview | Review the warning. Rating, export and moves remain unavailable until the group is unambiguous. |
| Missing lens, conflicting roles or unrecognized file | Check Needs Attention. Wait for transfers to finish. Keep original names and both lenses in the same directory. |

A standalone JPEG or exported MP4 with the same base name stays separate. An incomplete transfer or an ambiguous extra camera file can block group actions. Keep the originals together. The player checks lens timing and matching audio samples. Some pairs with silent audio or unfamiliar track lengths may fail verification.

Motion smoothing is experimental, off by default and limited to the validated 500 Hz sensor profile on firmware `v1.2.64_build1`. It reduces some short movements. It does not provide horizon lock. Stitching is approximate, especially for subjects close to a seam. General spherical MP4 detection, automatic chapter chaining, standalone LRV input and spherical movie output are unsupported. Other camera models, capture modes and frame rates remain unverified.

### 360° Studio

Studio uses the supported original lens pair and the recording soundtrack. Wait for the full-quality view and resolve group warnings before editing. The optional preview cannot replace a missing original. Studio interpolates pan along the shorter arc between points, including across the ±180° seam. It also interpolates tilt and field of view.

The output is a flat **1280 × 720 MOV at 30000/1001 fps**. Studio renders the chosen view and re-encodes H.264 video and AAC audio. The remaining sphere, camera metadata and motion data are omitted. Check the framing, seams, first and last frames and sound. A saved movie cannot be panned like the original pair. Stereoscopic 3D is outside this workflow.

## Compatibility playback

| Container | Video and sound | Limits |
| --- | --- | --- |
| AVI | Selected Xvid and DivX MPEG-4 Part 2 files with packed or reordered pictures, including B pictures. MP3, 16-bit PCM or no audio. | Indexed, constant frame rate, no delayed audio. DivX 3 and WMA are outside the release profile. |
| WebM and MKV | VP8 with Opus, Vorbis or no audio. VP9 profile 0 with Opus uses the system decoder. | The VP8 decoder accepts visible pictures only. A hidden reference frame can stop playback. VP9 with Vorbis may offer silent review. |
| MKV | H.264 with supported FLAC audio. | See the FLAC limits below. |
| MKV | HEVC Main or Main 10, 4:2:0, with AAC-LC mono/stereo or no audio. | Requires Apple hardware decoding and Play additional video formats. |
| ASF and WMV | Selected Motion JPEG, MPEG-4 Part 2 and H.264 files with compatible audio. | The WMV extension alone does not establish support. Windows Media Video 1, 2 and 3 and WMA audio are not decoded by the release. |

The built-in decoder accepts one video track and at most one mono or stereo audio track. It reads short blocks on demand. A full track list, unusual start offsets, variable frame rates, missing indexes or gaps can prevent playback. Enable **Play additional video formats** for these paths. A failed fallback cannot restart indefinitely.

The decoder keeps the current file open, reads audio and video independently and prepares likely skips using your chosen interval. A distant keyframe or incomplete index can still slow down a jump.

MKV with FLAC uses macOS to decode the original audio packets. Tested layouts include mono, stereo, 24-bit stereo and standard six-channel 5.1. The reader accepts fixed-block audio up to 48 kHz, with a shorter final packet where present. It can skip an unsupported DTS or TrueHD track if another track can play. If no audio track can play, **Review Without Audio** may be available for compatible video.

## Supported combinations

| File | Video | Audio |
| --- | --- | --- |
| MP4 | H.264 or HEVC | AAC |
| M4V | H.264 | AAC |
| QuickTime MOV | HEVC | AAC |
| QuickTime QT | ProRes | PCM |

The player also opened standalone AAC, ALAC in M4A, MP3, WAV, FLAC, AIFF, CAF, Ogg Vorbis and Opus test files. Profiles, hardware capabilities and damaged or protected files can affect playback.

## Recovery for interrupted H.264 recordings

With **Play additional video formats** enabled, VideoNest can recover some local MP4, M4V and MOV recordings in memory. **File Information** shows **Recovered H.264 playback** when this happens. The original file stays unchanged.

- VideoNest can use H.264 configuration data inside keyframes to correct a conflicting profile in the file header or follow a change in resolution.
- When a damaged frame can be identified safely, the previous picture stays on screen until the next independently decodable keyframe. Later frames keep their original timestamps.
- For supported AAC recordings with missing audio packets, VideoNest leaves silence in the gaps so later sound stays aligned with the video. Short pauses or visible glitches can remain.

Recovery needs readable MP4 sample tables, a single H.264 track and usable keyframes with configuration data. It cannot reconstruct missing footage. Fragmented or encrypted files and complex edit lists may prevent recovery. Checks of dependent frames are limited to simple, ordered video tracks with at most 100,000 samples and a media section of at most 512 MiB. Larger recordings can still receive keyframe checks.

**File → Video Health Check…** checks playback tracks by decoding them locally. Some playback routes, including 360° recordings, are outside its scope. Unsupported tracks and inconclusive reads are reported separately from damage. A successful decode cannot detect all picture defects or identify footage missing from an otherwise valid file. The orange marks locate known skipped frames and audio gaps. A repaired header alone may have no marked interval.

**File → Save Repaired Copy…** writes a new MP4 for MP4 or M4V input, or a MOV for MOV input. VideoNest saves the corrected sample index and timing without re-encoding. It retains embedded tracks and metadata. External subtitles are separate files. The copy may contain unused original data, including damaged samples.

Before the new file appears, VideoNest checks track identities and duration, decodes the expected video frames in presentation order and checks each audio track using macOS. If verification fails or the destination already exists, choose another location or keep using in-memory playback. Decoding cannot guarantee that every picture is free of visible damage.

## HEVC (H.265) playback

Compatible MP4 and MOV files continue to use macOS playback.

Enable **Settings → Playback → Play additional video formats** to play supported MKV files through VideoToolbox. VideoNest indexes the original file and sends the compressed pictures directly to the system hardware decoder. It creates no MP4 copy. Use the timeline to seek, the arrow keys to skip while playing and the same keys to step through individual pictures while paused.

This path supports one video track with four-byte NAL lengths, a 1 ms Matroska timestamp scale and IDR or CRA access points. The reader limits files to 64 GiB, six hours, one million pictures and one million audio packets, with at most 1.5 million blocks in total. It selects a compatible AAC-LC track, preferring the default. If only unsupported soundtracks are present, **Review Without Audio** is offered after a successful picture check. External subtitles are available. Embedded subtitles, alternate audio selection, HDR output and Dolby Vision are outside this playback path.

## Verified playback profiles

These specific combinations passed tests with moving pictures, an enabled audio track, seeks in both directions and single-frame steps forward and back on an Apple M5 running macOS 27.2.1. The tests used local constant-frame-rate clips. For MKV and WebM, keep **Settings → Playback → Play additional video formats** enabled. Timing, packet layout, device and codec profile can change the outcome.

| File | Tested video and sound | Playback path |
| --- | --- | --- |
| MKV | H.264 with AAC-LC, Opus, MP3 or stereo AC-3, VP9 profile 0 with Opus | On-demand or temporary MP4 |
| WebM | VP9 profile 0 with Opus | On-demand or temporary MP4 |
| MPG / MPEG | MPEG-1 or MPEG-2 video with MPEG-1 Layer II audio (MP2) | System player |
| TS / MTS / M2TS | H.264 with AC-3, H.264 with properly identified AAC in the tested streams | System player |

MPEG files up to 64 MiB use precise timing when available. Larger files use standard macOS timing to avoid an up-front scan. For MPEG-1/2 video, a backward skip normally goes straight to the requested time. Near the start of the stream, or if an earlier skip stalled, VideoNest first decodes from an earlier sample. If a seek advances the clock without delivering a picture, the player can retry once. A new skip, a frame step or a file change cancels pending recovery. Incomplete recordings may have no usable seek index. AAC marked as a private stream in M2TS may play without sound.

## Skipping during playback

VideoNest adds each key press to the pending destination, using the interval in Settings. If several presses arrive together, the latest destination takes priority. Paused arrow keys still step through individual frames.

After a skip in a directly played local video larger than 64 MiB, VideoNest may ask macOS to cache a small region near the next likely destination. This uses the last direction and the interval in Settings. It can use an existing sample index or estimate the byte position in an MPEG stream. The estimate affects only the file cache. The player still seeks to the requested time. Storage speed, keyframe spacing and file structure affect the result.

## Other combinations and limits

Keep **Play additional video formats** enabled for the following files. Repackaging preserves the original and may take time and free disk space. Turning the option off limits playback to files macOS can open directly.

| File | Examples that played | Limits |
| --- | --- | --- |
| MKV / WebM | AV1 on compatible Macs, selected MKV files with AC-3 or E-AC-3 5.1 | VP8 and Vorbis require a combination listed above. Attachments and chapter navigation are skipped. |
| AVI | Motion JPEG or Baseline H.264 with PCM, MPEG-4 Part 2 with PCM, selected G.711, MP2 or MP3 audio, MPEG-1 with MP2 | MPEG-1 requires independently seekable I pictures and whole MP2 frames. Selected Xvid and DivX files with I and P pictures use macOS. A separate decoder handles selected packed or reordered B pictures with MP3, 16-bit PCM or no audio. |
| ASF and WMV containers | Motion JPEG, selected H.264 or simple MPEG-4 video with compatible audio | Selected PCM (including 24-bit little-endian mono and stereo), MP2, MP3, A-law and μ-law streams work. H.264 with WMA may offer silent review only. |

H.264 in ASF accepts Baseline and selected progressive 8-bit Main or High profile files with picture order count type 2 and no B pictures. Other H.264 layouts may be rejected.

### Xvid and DivX in AVI

The built-in decoder targets indexed, constant-frame-rate MPEG-4 Part 2 video with one optional mono or stereo MP3 or 16-bit PCM track and no start offset. It decodes short sections on demand. The original file stays unchanged. Limits include 64 GiB, six hours, two million frames and even widths up to 4096 pixels at up to 2160 lines. Some AVI files without a final index can still seek. A damaged index, variable timing, extra tracks, other audio formats or unsupported DivX variants may prevent playback. Playback support does not guarantee Finder or sidebar thumbnails.

## Tracks and subtitles

Choose among available audio tracks and compatible embedded text subtitles. For a separate subtitle file, place it next to the video with a matching name, such as `Film.en.srt` for `Film.mp4`. Supported sidecar formats include SRT, WebVTT and plain dialogue from ASS or SSA. Complex styling, animation and image subtitles are outside this support policy.

## Unsupported formats and features

VideoNest does not offer general support for WMV3, VC-1, WMA Pro, WMA Lossless, RealMedia, FLV, Theora, MXF, raw DV or raw MPEG-2 video. DTS and Dolby TrueHD audio are unsupported. Some MKV, WebM, ASF and WMV files offer **Review Without Audio** when the video is compatible but the soundtrack cannot play. This choice applies only to the current file and never removes audio from the original. The player does not provide Dolby Atmos rendering or HDMI bitstream passthrough.

## Test scope

Checks on an Apple M5 running macOS 27.2.1 covered playback, an active audio track and forward and backward seeks for the original system playback profiles. Additional checks include deliberately silent clips, explicit silent review and expected refusals. Other checks covered selected formats, track switching, stepping and navigation. These checks do not certify every Mac, every encoding profile, HDR output or a particular speaker or receiver setup.
