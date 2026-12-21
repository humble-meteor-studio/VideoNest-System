# VideoNest 10.2.0 · Build 86 · Security

## Reporting a security issue

Use the [Humble Meteor Studio contact form](https://humblemeteor.app/contact?topic=general&product=videonest) and start the message with **VideoNest**. Please keep security reports private until the issue can be assessed.

Include the app version and build, macOS version, expected behavior and what happened. Describe a minimal example using synthetic media if possible. Omit private files, filenames, account details, paths, credentials and unredacted logs.

## Using the app safely

- Keep macOS updated. VideoNest relies on the system media frameworks and can read neighboring filenames, subtitles and thumbnails. Open files and folders from sources you trust.
- Container readers run in the app. For supported HEVC video in MKV, the app reads Matroska blocks directly and uses the macOS hardware decoder. Selected AVI, WebM and MKV files use a separate FFmpeg process with limited codecs, read-only media input and no registered protocols. This process is not a security sandbox. Turning off **Settings → Playback → Play additional video formats** limits playback to the system path. It does not isolate a file from the rest of the system.
- Rename, Move, Archive and Move to Trash affect original files. In Duplicate Review, **Remove** moves the selected file to the Trash immediately. **Mark** and **X** stage a decision for later review. Check sidecar subtitles and protected copies before confirming a batch. If a previous profile or project folder is missing, reconnect it before proceeding. Review [the limits of project checks](PROJECTS-8.0.md). Enabling earlier profile checks does not migrate project files or queue jobs. Keep backups. Repaired copies can retain metadata and unused bytes from the original. Temporary playback copies can remain after an unexpected exit. See [Privacy](PRIVACY.md) for local storage details.
- Open only trusted projects, review pages, comment files and interchange documents. A project can reference files outside its own folder. Review links, filenames and destinations before opening or collecting media. Checksums in local documents help detect corruption. They cannot establish who wrote a document.
- Enable only Audio Unit effects you trust. Local approval of an installed effect can apply across projects. Bypass an unavailable or unfamiliar effect.
- On a shared display, check the video output, source names and comments before sharing a screen. Inspect review movies and audio handles for material outside the intended edit. Remove private media and metadata from any support sample.
- The production app has a local ad hoc signature. It has no Developer ID signature or Apple notarization. Compare the downloaded file with the same filename in the release's SHA256SUMS. A matching checksum cannot verify publisher identity. Stop if it differs or macOS reports damage or malware. Follow [Apple's guidance](https://support.apple.com/en-us/102445) if macOS flags a download. Leave system security protections enabled.

## Camera recordings

Keep original lens names together on a trusted local volume. Check the whole group before moving it. Report the camera model, capture mode and affected role numbers without attaching private video, motion data, local paths or the recovery journal.
