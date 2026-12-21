# VideoNest design guidelines

## One app across every version

Every new or changed view must be reviewed next to an existing view that performs a similar task. Reuse its components, typography, button hierarchy, symbol meanings, spacing, focus treatment and interaction states. If the shared component needs improvement, review the change across its consumers. Record the reason for any exception and how the user can still recognize the action.

This applies to all VideoNest surfaces, including transient states, menus, tooltips, sheets, overlays, auxiliary windows, full screen and 360° playback. Keep Player sparse and Studio precise. The same action should be recognizable in both.

The design decision is **Amber Gold, selective, 80%**, work order 04-AG revision 2. It supersedes earlier mint and Studio-only guidance. The values below are final sRGB values. Do not apply a second 80% multiplier. This document defines acceptance criteria. Build 54 is the pre-change baseline.

## Shared roles

| Role in dark appearance | sRGB | Use |
| --- | --- | --- |
| Active selection | `#F8BB3F` | Selected item, track target, active segment of a control or drop target |
| Primary action | `#F8B32E` | One enabled, safe next step in the active context |
| Primary action content | `#07111C` | Text and symbols on gold |
| Toolbar, panel, navigation | `#212328`, `#191B20`, `#111317` | Separate working areas |
| Timeline, image surround | `#0E1014`, `#090A0C` | Neutral backgrounds outside the image |
| Text, metadata | `#F0F0EE`, `#A5A9B0` | Primary and supporting text |
| Ordinary icons, inactive tabs | `#C9CAD0`, `#BCC0C8` | Tools at rest |
| Playhead, keyframe | `#FF7356`, `#FFCD7A` | Dark-edged line and triangle, distinct diamond |
| Video and audio track headers | `#305676`, `#305D4C` | Light labels, gold target outline and arrow |

Use shared semantic roles from `Sources/VideoNest/EditSurfaceStyle.swift`. Scope tint to the control that owns the state. Keep inactive controls neutral. Use a 3 pt underline and 12% accent background on the active workspace, 19% behind an active panel button. Avoid glows. In an empty Studio project emphasize Add Media and disable Export. When export becomes available emphasize Export. On dangerous or destructive operations preserve the macOS role, explicit verb and warning.

Keep status and signal colors independent, including review decisions, damage, errors, meters, scopes, waveforms and subtitles. Treat media pixels and rendered output as outside the interface palette. Preserve native macOS panels, menus and alerts. Use dynamic colors in light and increased-contrast modes.

## Component and review rules

- Use the existing system typography roles for titles, commands, metadata and time. Use monospaced digits for changing time values. Reuse the matching native button size, inset, spacing, radius and SF Symbol from the nearest equivalent control.
- Show a check, underline, outline, shape or text alongside color. Distinguish keyboard focus from selection. Keep the focus ring visible during keyboard navigation. Scope hover feedback to the pointed control.
- Review resting, hover, pressed, selected, focused, disabled, loading, empty and error states where applicable. Check text at 4.5:1 and essential non-text indicators at 3:1 against the actual composited background. Check both appearances and increased contrast.
- For each change record the comparable component, affected checks below, build, window size, appearance, before/after evidence and deviations. Capture the same project and frame at 1280 × 800 and 860 × 620 or the supported minimum. Include bright and dark scenes. Recheck keyboard commands and focus. A source scan alone does not pass a visual check.
- For shared changes review every affected area in the runnable app. Keep untested checks open. Preserve project format, media handling, playback, audio and export behavior.

## Coverage for work order 04-AG

| Checks | Area | What to compare |
| --- | --- | --- |
| AG01–03 | Studio | Empty and populated project, seven workspace tabs, panel toggles and primary action |
| AG04 | Home, projects and templates | Selection, drop target, preset, secondary actions |
| AG05–06 | Timeline, effects, color, audio and delivery | Clip and track targets, playhead, meters, scopes, queue and failure states |
| AG07–08 | All layouts | Focus, contrast, light and dark appearance, compact and wide geometry |
| AG09 | Player, full screen and 360° | Transport, mode switches, overlays, subtitles and media neutrality |
| AG10 | Review and culling | Active video and filter versus ratings and decisions |
| AG11 | Clean Up, duplicates, archive and repair | Selected source, safe action, warning and deletion |
| AG12 | Quick Edit | Trim handles and selected ranges compared with Studio |
| AG13 | Settings, About, custom dialogs and menus | Confirmation, cancel, focus, tooltips and native boundaries |
| AG14 | Every current and future view | Compare shared controls and record exceptions before approval |

## Build 55 reference decisions

- Use the selected overlay role with a dark edge for the window drop target and a dashed outline for the active composition layer. Keep the system focus ring independent of these selection outlines.
- Match the compact Export menu in Quick Edit to the native controls in its row. A focus change must not displace the two trim previews. Compare frame regions at identical coordinates.
- Keep system menus, alert buttons and Settings tab chrome under macOS control. Keep the original application artwork. Reserve other colors for their functional meaning, including the waveform and cut boundaries.
- Include AG01–AG14 in reviews of shared components. Attach paired captures where a baseline exists, record untested cases explicitly and check the same controls in the shipping configuration. See [the test recipes](TESTING.md#amber-gold).

## Build 56

Keep rare Quick Edit commands under More Tools at compact sizes. Keep playback, undo, trim and export immediately reachable. Prefix timeline clips with their position on the track. Use the existing accent for the speed curve and the Apply action. The dotted average, numeric multipliers, labelled sliders and explicit Apply step convey meaning without relying on color. Missing media and pending audio need visible status beside the action they affect. Allow enough space for filter rows while keeping the confirmation controls separate.

## Home · 10.2.0 build 86

Use a single Graphite navigation surface and Amber Gold for selection and primary actions. Watch uses a full-width archipelago photograph with Open Video and Open Folder directly on the image. Let the existing drag overlay appear only on drag. Clean Up illustrates a duplicate pair, Review marks one of three shots and Quick Edit shows one trim range. The illustration in Quick Edit opens the video chooser. Keep the four footer shortcuts and the normal file dispatcher.

Decorative artwork in Brand/Home consists of 14 locally packaged JPEGs generated for these views, including separate cells from two photographic sheets. Do not copy example names or generated examples into the actual project list. Studio can show one cover and three cards from the local history. Empty and private states use the same local sample without revealing user titles or paths. Keep New Project and Open Project visible throughout the sample. With insufficient height, keep history in the menu.

Use finite movements and stop on departure, loss of active appearance, open operations or reduced motion. Zoom the in-memory Studio poster only during hover. Home must never start playback or scan user folders for decorative media.


Studio’s six-second sample opens on the cabin and ends at the lighthouse. Show the title only during the opening shot. Keep the title, color wipe, dissolves and aurora synchronized to the same frame as the playhead. The Effects button compares the current sample frame against the original shot and never modifies a project or a global preference. Only the sample artwork changes. The project controls and timeline stay readable and stationary. Omit the sample tracks and effects below a 225-point card height.
