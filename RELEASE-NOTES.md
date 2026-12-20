# VideoNest 8.1.1 · Build 61

VideoNest System is now **VideoNest**. The app is named `VideoNest.app`. Version 8.1.1 keeps the same project formats, settings, review history and export queue as the production 8.1.0 release. No conversion or profile migration is needed. Quit the old app and open VideoNest from Applications. Verify the build in **VideoNest → About VideoNest**. The older app has a different filename and can remain installed. Use one version at a time.

VideoNest brings folder playback, review and multitrack editing together on Apple silicon Macs running macOS 27 or later. No account, external player or codec pack is required.

## Included from build 60

- Open the offline guide from Help. Choose the current workspace or browse the full guide.
- Read big-endian AIFF samples correctly for mixing, caption drafts, waveform previews, scene analysis and audio comparison.
- Allow a short settling period for a just-copied 360° pair before its first inspection. Changes after inspection still stop the operation.
- Reduce repeated reads of playback state during scrubbing. Reversing direction at the start or end of the movie moves the preview immediately.

## Creative editing

Follow [Guided Edit](STUDIO-8.1.md) from adding clips to delivery. Try six new transitions, animated stills, chroma key, manual masks, cinematic looks, title templates and music ducking. Check local captions before applying them. Keep Studio media copies with the project. Save a separate project for 8.1 when using features that require VNEDIT 6.

## Moving from 3.3.0

- **Watch, Clean Up and Review** open directly from Home. Keep browsing folders without creating a project. Send a filtered selection or named ranges into a new edit. Check the selection summary for clips that can play but cannot enter Studio.
- **Quick Edit** trims, rotates, crops and exports copies. Move supported adjustments into Studio when you need more control.
- **Studio** adds multitrack editing with Media, Cut, Edit, Effects, Color, Audio and Deliver workspaces. Start from a clip, choose one of 12 production templates or customize the project. Change the frame rate while keeping track and delivery settings.
- **Speed & Ramping** changes the timing of linked video and sound. Drag three points to shape one turn per clip. Pitch changes during a ramp. Reverse playback is silent.
- **Delivery** brings the same settings together across export commands. Review the range, pending audio decisions, format and destination before adding a job. Deliver compatible H.264, HEVC or ProRes output with system encoders. Hardware and source format affect availability.
- **Project recovery** opens backups as separate copies. Check source files after relinking. Keep original media even when you have a backup of the edit.

## Before your first cleanup

Quit previous versions and back up your files. Production 8.1 shares the 3.3.0 review profile. Test builds have separate profiles. If you used one, check **Settings → Studio → Protect Original Media** and finish any exports in the original build. Add project folders explicitly for unregistered documents. Checks cover a single folder level at a time. In Duplicate Review, **Remove** sends a file to Trash immediately. **X** stages a choice.

The app is locally signed without Apple notarization. See the [installation and upgrade guide](INSTALLATION.md) before opening a downloaded copy. Keep copies of older projects. Multi-stage speed ramps require VNEDIT 5. See [project compatibility](PROJECTS-8.0.md), [supported formats](FORMATS.md), [editing](EDIT-GUIDE.md), [speed controls](SPEED-RAMPING.md) and [local data](PRIVACY.md).
