# Creative editing in VideoNest System 8.1

Keep your earlier project, original media and export queue separate. In a previous local test version, finish active exports before switching to the production app. Use **Save As** before experimenting.

## Make a short film

1. **Start with Guided Edit.** In an empty Studio project, choose **Guide me through my first edit** or turn on **Project → Guided Edit**. Use the step list to jump between tools. You can dismiss the guide at any time.
2. **Bring in media.** Use **Add Media…** or **Project → Append Media…**. Choose a destination when Studio offers to prepare compatible copies. It checks the input, writes each copy under a fresh name and links the sequence to the new media. Keep those files alongside the project. Undo removes the edit. Already completed files remain in the destination even if you cancel. The initial project setup still requires directly supported media.
3. **Cut and blend.** Trim by dragging the edges. Select the incoming clip and open **Keyframes & Transitions**. The 14 transitions include Iris, Soft Sweep, Diagonal, Split Open, Push Up and Zoom Dissolve. Scrub the trial composition before applying. Leave enough source footage beyond the cut for the blend.
4. **Animate photographs.** Select a still and open Ken Burns. Choose a preset or adjust the start and end framing. Check the easing, faces and edges at both ends.
5. **Replace a background.** Place the foreground on a higher video track. In Effects, select one clip and add **Chroma Key**. Choose green, blue or a custom color. Adjust tolerance, softness and spill suppression. Inspect hair and moving edges over the lower track.
6. **Mask a region.** Add up to eight oval or rectangular masks per clip. Choose blur, pixelation, cover or selective monochrome. Drag the mask, adjust feathering and place keys manually as the subject moves. Check every frame, including transitions. There is no automatic tracking. Only share a checked rendered movie when concealing details. Project media and portable copies still contain the original image.
7. **Choose a grade.** In Color, try the six **Cinematic Looks** and compare against the original. A look replaces the selected grade including its LUT. Undo to recover the prior grade or edit the new settings.
8. **Add text.** Open **Titles and Subtitles**. Choose from ten editable title styles and a subtitle style. Try a lower third on a shot, then add rolling credits. Reapply styling to an existing title while keeping its timing.
9. **Mix speech and music.** Add Background Music on its own track. In **Project → Auto Duck Music…**, choose separate voice and music tracks. Preview up to 15 seconds and set the reduction from 1 to 36 dB or turn it off. Audible levels on voice clips drive the reduction, so noise on those clips can also trigger it. Apply pending mixer edits first.
10. **Caption the sequence.** In **Titles and Subtitles → Auto Captions**, choose an installed language and **Generate Draft**. The Mac processes the applied sequence mix locally. Proofread the words and timing, use **Cue audio** to listen, and check overlaps with existing captions before **Apply to Sequence**. Choose SRT or WebVTT for a separate subtitle file. If no compatible model is installed, import a subtitle file or enter text manually.

Save the project and reopen it. Check the first and last frames, transitions, audio balance and captions. Review the range, output settings and destination in Deliver. Play the rendered movie before sharing it.

## Project compatibility

- Ordinary projects can still use VNEDIT 4. Multi-stage speed ramps require at least VNEDIT 5. The six new transitions, chroma key and masks require VNEDIT 6. An earlier revision can keep the higher requirement even after removing a feature.
- Save a new file to upgrade a v4 or v5 project to v6. Keep the original and its media for 8.0. Use 8.1 to reopen v6 projects, VNPORT 3 collections and version 3 queue journals. Complete earlier jobs using the version that created them.
- [Project recovery in 8.0](PROJECTS-8.0.md) describes the earlier formats. See [media support](FORMATS.md) for tested combinations and [privacy](PRIVACY.md) for storage details.
