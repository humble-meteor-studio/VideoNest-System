# Speed & Ramping · VideoNest System 8.0.0 build 58

## Edit a clip

1. In Edit, select moving picture or sound. Open **Inspector → Speed & Ramping**. Check **Apply to Selected Clips** or **Apply to All Clips**. Linked picture and sound move together. For mixed timing, the graph starts with the first clip.
2. Set **Speed %** or **Duration s** first, if needed. Press Return. This changes the length and requires free space when making a shot longer. The percentage is the average speed.
3. Choose **Constant**, **Accelerate**, **Decelerate**, **Slow → fast → slow** or **Fast → slow → fast**. **Strength** controls how far speeds move away from the average. **Turn** moves the change of direction through the shot.
4. Drag any of the three points, or expand **Adjust points** for sliders. Drag the middle point sideways to set the turn. The dotted line marks the average. Start, middle and end are relative weights. Read the actual speed multipliers below the graph. VideoNest rescales the curve so both source boundaries and clip duration stay fixed.
5. Choose **Apply… → Apply Timing** and play the result. Changes to the curve remain local until confirmed. Changing selection abandons the draft. One Undo reverses the entire application, including linked sound. **Reset Curve** followed by **Apply…** returns to constant forward playback at the current average speed and clears pitch lock.

## Editing limits

- Forward ramps vary audio pitch. **Preserve Pitch** works at constant forward speeds from 50% to 200%. Reverse playback is silent.
- A J-cut or L-cut has independently trimmed edges. Undo that split trim or deliberately unlink before changing timing. Unlinked clips must be synchronized manually.
- A locked linked track blocks changes. Stills and holds expose duration only. Remove a transition that requires extending a ramped or reversed outgoing shot. Splitting and shortening a ramp preserve its source-time mapping within timeline rounding.
- The graph controls one turn per clip. Split a clip for more stages. Picture keys stay on their source frames. Review captions and timeline markers after retiming.

## Compatibility

Version 8.0 reads the earlier numeric ramp unchanged. Ordinary projects and linear ramps continue to use VNEDIT 4. Editing the graph points or using a two-stage preset creates a structured ramp requiring VNEDIT 5. When saving such a change to an open v4 project, VideoNest prompts for a new file to preserve the original. Existing v5 files retain that version after reset because their previous revision may still contain the curve. After removing every structured ramp, save a new copy to return to v4.

Drafts are separate files. Open drafts containing structured ramps with build 56 or later. When switching back to build 55 on the shared local test profile, first complete or remove all queued jobs containing those ramps in build 56. Until then build 55 cannot read the shared queue. A finished job releases its frozen project. Keep the new project copy and original separate.

## Regression check

Run in a macOS 27 development checkout with an existing Core80 test module and a test-only FFmpeg binary. Supply a fresh results directory.

```sh
zsh Tests/SpeedRamp56.sh "$ffmpeg" "$core" "$results"
```

The test generates synthetic binary frame IDs and quarter-second sound pulses. It compares preview and decoded export with an independent integral and measures pulse positions at 48 kHz. It also checks J/L guards, locks, copy protection, drafts, undo, redo, trim, saved revisions and queue recovery. FFmpeg is only a fixture generator and independent decoder for the test.
