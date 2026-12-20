# VideoNest 8.1 testing

**Production · 8.1.1 build 61 · Apple silicon · macOS 27 or later**

## Build 61 checks

Audit the production bundle with `zsh Tests/Audit.sh outputs/VideoNest.app`. Compare its Info.plist with build 60. Only CFBundleName, CFBundleDisplayName, CFBundleShortVersionString and CFBundleVersion may differ. Check the Finder name, menu, About, Settings and offline help. Use a disposable profile for upgrade tests. Create synthetic Studio and Quick Edit projects, review decisions and preferences in build 60. Read them in 61, verify original files are unchanged, save a new copy, then reopen in 60. Keep the two versions closed between launches.

## Build 60 checks

Run the offline guide check with `python3 -B Manual/build.py --check`. The app audit compares the bundled guide to the source HTML and checks each topic entry. Use Help from Watch, Studio and the queue. Search for a keyboard shortcut while offline.

Run `zsh Tests/AudioEndian60.sh "$FFMPEG"` and `zsh Tests/Camera/fresh-pair.sh "$SYNTHETIC_LENS_00"`. Repeat the speech checks with both AIFF and WAV. Test a new camera pair immediately after copying and verify that changing a file during inspection still cancels the operation. In a paused movie, drag to each edge and reverse without releasing. Check the picture before release.

## Creative editing

Run the following checks on synthetic files. Use a fresh directory for the film. FFMPEG is a developer test executable with fixture encoders. CORE is the current arm64 PlayerCore test module directory used for Final80. Speech checks need installed voices and models. A skipped language provides no transcript evidence.

    zsh Tests/SequenceText.sh
    zsh Tests/SequenceSpeech.sh
    zsh Tests/NLEBlends.sh "$FFMPEG"
    VN_ENTRY_CORE="$CORE" zsh Tests/Selective81.sh
    zsh Tests/Creative81.sh "$FFMPEG" "$CORE" "$NEW_FILM_DIR"

Check the 200-frame output, four color samples against the preview, four audio frequencies, soundtrack and original hashes. Also run SpeedRamp56, Quality56, NLEExportQueue and Final80. Follow the [walkthrough](STUDIO-8.1.md) on project copies for the human review. Check cue audio, mask positions between keys, subtitles against speech, and the difference between monitor and exported sound. Test one normal edit and one edit requiring Save As. Confirm the earlier project still opens in 8.0.

## Earlier 8.0 test procedures

## Camera startup and interruption

Run `zsh Tests/Camera/opening.sh /path/to/VID_…_00_….insv` on a Mac with Metal. Use a disposable copy of a supported pair with audio and at least seven frames. The test compares the first frame with synchronous rendering at three angles and interrupts a muted audio start before seeking in both directions. It reads the pair in place.

## Studio 7 checks

Use a fresh PlayerCore test module from these sources (Swift 6, arm64, macOS 27, enable testing, remove the app entry attribute in the test copy only). The script below creates it from a copy. Use an absolute test FFmpeg executable with libx264 and prores_ks. FFmpeg is a fixture generator and independent output reader here.

```zsh
export VN_ENTRY_CORE=$(mktemp -d /private/tmp/vn-core.XXXXXXXX)
cp -R Sources "$VN_ENTRY_CORE/"
sed -i '' '/^@main$/d' "$VN_ENTRY_CORE/Sources/VideoNest/VideoNestApp.swift"
(cd "$VN_ENTRY_CORE" && xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-name PlayerCore -enable-testing -emit-library -emit-module -emit-module-path PlayerCore.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift -o "$VN_ENTRY_CORE/libPlayerCore.dylib")
zsh Tests/Studio70.sh "$FFMPEG" "$REPORT/studio"
zsh Tests/Timeline70.sh "$FFMPEG" "$REPORT/timeline"
zsh Tests/Picture70.sh "$FFMPEG"
zsh Tests/NLERevision.sh
```

Studio70 exercises the hidden workspace host, version recovery, offline checks, timeline lookup equivalence and sample-level audio checks. Delivery70 exports a color test source and a 10-bit ramp. Probe the codec and count decoded luminance levels. Timeline70 verifies camera switches and continuous reference sound, nested refresh and lock handling. Picture70 compares effects, stabilization, preview and output. Run the existing entry, transport and Review tests as separate regressions. Use real media copies for additional spot checks. The index comparison is a microbenchmark, not playback throughput.

## New Project checks

Run in a disposable profile with synthetic clips. The FFmpeg executable generates fixtures only. Use separate, new directories for each report.

```sh
zsh Tests/Templates71.sh "$FFMPEG" "$REPORT/templates"
zsh Tests/Rates71.sh "$FFMPEG" "$REPORT/rates"
zsh Tests/SetupLayout.sh "$FFMPEG" "$REPORT/layout"
zsh Tests/ProjectSetup.sh "$FFMPEG" "$REPORT/setup"
zsh Tests/ProjectCreation.sh "$FFMPEG" "$REPORT/creation"
zsh Tests/FirstClip.sh "$FFMPEG"
```

Use the shared module above for Rates71. Templates71 runs catalog validation, creates all 12 templates and opens the saved projects. It checks named tracks, editor defaults, JSON exchange, favorites, recent choices, first-clip matching, recovery from a valid backup and safe failure when a backup is damaged. Rates71 checks all 12 frame clocks. It renders 48, 100 and 120000/1001 fps fixtures and two seconds each of 5K and 8K ProRes at 25 fps. It verifies frame timestamps, three seeks per clip and the sample count and correlation of decoded audio. Use a separate sustained playback test for real-time claims.

SetupLayout checks all three tabs, preview sizing, validation, long labels and Review. ProjectSetup covers the actual Home and Studio sheet, preset persistence, a changed source, protected kept media, one-shot skip and preserving another tab. ProjectCreation verifies file safety, linked and copied projects, reopening and a 120 fps render. FirstClip covers orientation, mismatch decisions, undo, proxy generation and recovery. The mismatch decisions use injected responses. Check native pickers, focus and drag gestures separately on a user Mac.

## Graphite Home checks

Use a fresh output directory for each report and synthetic media only. Run these on the target Mac.

- `zsh Tests/GraphiteLayout.sh NEW_DIR` checks the five sections, buttons, privacy and resizing with a transparent panel.
- `zsh Tests/PlaybackHome.sh /path/to/synthetic.mp4` uses a local H.264 sample of at least four seconds. It checks project and folder drops, generated posters, hide and forget, duplicate scope, queue identity, safe return and review restoration.
- `zsh Tests/ProjectLaunch.sh /path/to/ffmpeg NEW_DIR` covers blank and template projects, Quick Edit export, kept sources, cancellation and unsaved changes.
- Repeat PlayerEntry, PlayerNavigation, PlayerTransport, ReviewWorkflow, ReviewScope and Generation6Film for the surrounding workflows. Check Finder associations separately with a registered build. The local candidate deliberately omits them.

## 6.0 development checks

Use a fresh report directory and a developer copy of FFmpeg with drawtext, lavfi and libx264. These checks use generated media. Run them on a local temporary volume where file metadata stays stable.

```sh
./Tests/CutReview.sh
./Tests/NLEShot.sh "$FFMPEG"
./Tests/SequenceDeliveryPlan.sh
./Tests/Generation6Film.sh "$FFMPEG" "$REPORT"
```

The film check builds an isolated test module. It verifies a reordered scene strip, a missing source, both edges of an insert, return from Match Frame, cancellation, a rejected short range, a 100-frame replacement, undo, redo, reopening and single and separate exports. The independent reader checks numbered pictures and compares decoded sound against the unchanged reference each second. It does not evaluate speaker output. Use the same sources and screen sizes in both versions for a visual comparison. Use 5.1 build 47 as the player reference.

## Historical 5.1 checks

Use Tests/NLESplitEdit.sh, Tests/NLETimeline51.sh and Tests/SequenceOTIO.sh for edit rules, gestures and interchange. Provide a developer FFmpeg executable to Tests/NLELiveMix.sh, Tests/NLEExport.sh and Tests/NLEExportQueue.sh. Compare Player against a separate build 46 source snapshot with Tests/PlayerBaseline.sh and Tests/PlayerBaselineFormats.sh. Use disposable profiles and media throughout.

## Evidence and limits

The following results came from targeted development checks on successive local revisions. They describe the sampled files and test processes only. Repeat affected checks against the frozen candidate before assigning release status.

| Area | Observed in development | What remains separate |
| --- | --- | --- |
| Player | Short checks exercised normal navigation, seeking, focus and load with synthetic media. Earlier comparisons showed variation in seek latency. | Repeat full comparative measurements under controlled load. A scripted key event cannot establish usability. |
| Projects | Isolated 3.3 and 4.1 profile checks, revision recovery, rejection of a changed source, relinking and portable reopening without the original folder. | Repeat against the final source and a fresh profile. Verify user-facing recovery and interrupted storage on suitable hardware. |
| Timeline | Synthetic VFR and fixed-rate picture identifiers, linked edits, overlays and mixed audio. Targeted injected key events covered switching viewers, undo and redo in a window and full screen. | Compare actual user workflows, focus and assistive technology in both layouts. |
| Sound and text | Waveform-based alignment in both directions, silence rejection, synthetic narration input, subtitle timing and fresh-process reopening of saved text. | Real microphone permission, audible monitoring, latency, speaker sync and human reading remain separate checks. |
| Color and preview | Normalized LUT input, rejected malformed or substituted data and matching relink. A rotated VFR fixture matched 24 presentation times. Pictures were sampled at the beginning, middle and end. | Check grading on real displays and long clips. SDR conversion cannot establish HDR fidelity. |
| Cache | Injected low capacity and out-of-space errors, cancellation, simultaneous cleanup requests, active reservations, modified copies and regeneration. The original, recording, subtitle and project test files retained their checksums. | Simulated capacity does not exercise a physically full or disconnected production drive. |
| Delivery | A synthetic queue test restarted after file five, kept the first five and decoded exactly 20 outputs. Further cases covered an altered input, a stale journal, destination conflict, pause, stop and redirection. Packet checks compared copied H.264 and PCM data and a remixed soundtrack. | Unattended decoding does not verify how cuts look or sound. Review delivery on an independent player and check any new profile. |

## Run focused checks

Use disposable material and an isolated profile. Start with the [local build and audit](README.md#build-and-test). These examples use zsh, the macOS 27 SDK, Swift 6 and Python 3. For fixture-based checks, set `FFMPEG` to a separate local executable with the encoders required by the script, including libx264 and libx265 for relevant media. The packaged decoder helper cannot generate fixtures. Some checks need a logged-in session with hardware decoding.

```sh
./Tests/NLEModel.sh
./Tests/NLERevision.sh
./Tests/SequenceInspector.sh
./Tests/SequenceSync.sh
./Tests/SequenceText.sh
./Tests/SequenceColor.sh
./Tests/SequenceLibrary.sh "$FFMPEG"
./Tests/SequenceDependencies.sh "$FFMPEG"
./Tests/NLEGrade.sh "$FFMPEG"
./Tests/SequenceProxy.sh "$FFMPEG"
./Tests/NLEStream.sh "$FFMPEG"
./Tests/NLEExportQueue.sh "$FFMPEG"
```

For the isolated public upgrade check, use a separate, trusted source copy of [3.3.0 build 31](https://github.com/humble-meteor-studio/VideoNest-macOS/tree/videonest-system-v3.3.0). Run the following in the extracted 8.1.1 source directory.

```sh
./Tests/ProductionUpgrade.sh --profiles /path/to/VideoNest-System-3.3.0
```

The check verifies the 3.3.0 source and Info.plist against the public tag before compilation. It needs no Git history, private snapshot, installed app or external encoder. Both readers use a temporary home. The check exercises ratings, folder sessions, a settings fixture and 360° bookmark metadata. It interrupts the new reader after reading but before new user edits and checks rollback, relaunch and subsequent writes with both readers. This is a profile check. Exercise Finder, permissions and the actual production app separately. A developer who also has a trusted 4.1.0 snapshot can append its path and a test FFmpeg executable as two extra arguments for the separate legacy project checks. Save logs and fixture hashes outside the source archive.

## Manual acceptance record

For each session, record the app version and build, hardware, OS, profile, task, elapsed time, assistance, missteps, interruptions, recovery, result and unresolved issues. Avoid personal paths or identifiable media in reports. Keep manual observations separate from automated output.

1. Open a movie, trim, export and return to the same queue without instructions. Measure active time separately from encoding. The target is under one minute without naming a project.
2. With a disposable 10,000-item archive, review by keyboard without opening Edit. Compare fresh and resumed sessions, time to usable picture, memory, navigation, filters and responsiveness. Check archive, Trash, undo, duplicates and two-file 360° recordings on copies.
3. Collect 20 scenes from several folders. Compare and repair disposable samples, create two sequences, combine overlays, transitions, text, mixed sound, voice, color and speed. Compare identical edits with one and two viewers. Check focus, history, position, keyboard, trackpad and spoken VoiceOver in a window and full screen.
4. Save, relaunch, move a test source, relink, regenerate a cleared proxy and recover an interrupted draft. Queue a movie, portrait excerpt, separate intervals and audio. Export sidecars. Interrupt and resume, decode independently, inspect every join, listen and verify original hashes. Return to the same archive selection and position.

A separate distribution review covers reproducible building from exported source, bundle contents, signing, installation, privacy, licensing and current security findings. This page makes no claim that those gates or the manual checks have been completed.


## Amber Gold

Follow [the component and review rules](DESIGN.md) for all new and changed views. Use a fresh, local report directory. Set QUICK_BEFORE to the HomeQuickAG captures from build 54, FF to the absolute path of a test FFmpeg executable, LENS to the 00 file of a paired ONE R test recording, and BEFORE to the Switch80 captures from the unmodified build 54 test module. The 10 file must be alongside the 00 file. PlayerAG makes disposable copies. Use the same display scale (2×) and fixture generator for both Switch80 runs.

```zsh
report=$(mktemp -d /private/tmp/vn-ag.XXXXXXXX)
zsh Tests/Core80.sh "$report/module"
export VN_ENTRY_CORE="$report/module/core"
zsh Tests/Switch80.sh "$FF" "$report/studio"
python3 Tests/AmberChecks.py "$FF" "$BEFORE" "$report/studio"
zsh Tests/GraphiteLayout.sh "$report/home-layout"
zsh Tests/HomeQuickAG.sh "$FF" "$VN_ENTRY_CORE" "$report/quick"
xcrun swift Tests/QuickPixelsAG.swift "$QUICK_BEFORE" "$report/quick"
zsh Tests/PlayerAG.sh "$FF" "$report/player" "$LENS"
```

For baseline captures use the same test scripts against the isolated 54 module. Set VN_AG_BASELINE=1 only for the baseline PlayerAG run. Compare settings, About, menus and playback on screen as well. A view snapshot can omit native tab chrome and video layers. Run focus and full-screen tests separately with an idle desktop and disposable media. Do not treat snapshots as an independent assessment of the complete app.

## Build 56 checks

Use disposable profiles on macOS 27 arm64. Build a fresh module with Tests/Core80.sh and set VN_ENTRY_CORE to its core directory. Supply the previous 7.1 module for legacy checks. The test tools and generated media are external to the app.

    zsh Tests/Quality56.sh "$VN_ENTRY_CORE" "$ffmpeg"
    zsh Tests/Protection56.sh "$VN_ENTRY_CORE" "$ffmpeg" "$core71"
    zsh Tests/Offline56.sh "$ffmpeg" "$results/offline"
    zsh Tests/SpeedRamp56.sh "$ffmpeg" "$VN_ENTRY_CORE" "$results/timing"
    zsh Tests/RampUI56.sh "$ffmpeg" "$VN_ENTRY_CORE" "$results/panels"
    zsh Tests/Final80.sh "$ffmpeg" "$ffprobe" "$core71" "$VN_ENTRY_CORE" "$results/core-checks"

Check recovery copies against an occupied destination, an unplugged source and an independent file modification. Exercise both J and L edits. Inspect rendered frame IDs, audio pulse edges, speed-graph dragging, mixed import and duplicate decisions. Window snapshots and injected events are separate from physical input tests.

### Offline help

Run this on macOS with the app path in `APP`. The test uses a nonpersistent WebKit session. Checking the generated file alone cannot detect broken JavaScript.

```sh
scratch=$(mktemp -d)
xcrun swiftc -swift-version 6 -parse-as-library Tests/Guide60.swift -o "$scratch/guide" &&
"$scratch/guide" "$APP/Contents/Resources/UserGuide"
```
