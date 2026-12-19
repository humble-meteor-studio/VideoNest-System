# Editorial review of the Studio manual

## Findings and changes

- The delivery walkthrough explained how to queue a movie. An editor choosing a master also needs bit depth, audio encoding and exact frame rates. Added a comparison table and output limits in [Format compatibility](index.html#formats).
- Playback, direct editing, preparation and stream copy have different requirements. Separated these decisions and documented how keyframe alignment, changed sound and picture processing affect the two copy modes.
- Terms with multiple meanings can cause costly mistakes. The [glossary](index.html#glossary) distinguishes animation keys from full source keyframes, proxy previews from persistent Studio copies, and Ripple Delete from Lift. It links to the relevant tasks.

## Verification and remaining user test

Checked the two articles against VideoNest System 8.1.0 source, including EditMedia, StudioCopies, NLEImport, NLEModel, SequenceDeliveryPlan, SequenceDelivery and NLEWriter. Checked fragment structure and local article destinations. This was a source review.

Ask an experienced editor to use only the offline manual to export a 10-bit SDR master and an MP4 review copy. Then try a simple H.264 MOV trim with aligned PCM, change the mix and add a title. Have the editor predict which copy options remain available after each change. Inspect the files for codec, depth, timing, audio and title placement on the receiving system.
