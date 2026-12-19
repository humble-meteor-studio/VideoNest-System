# Projects and delivery in VideoNest System 8.0.0

## Before you reorganize your media

VideoNest projects usually refer to media where it is stored. Moving an original can take a saved project or a paused export offline. Keep backups of both media and documents. When you need a self-contained copy, collect the media in a portable project and check that it opens without the original folder.

1. If you also use a local test build, finish its queued exports there. The production version does not move your test queue or import test settings.
2. Before cleanup, go to **Settings → Studio → Protect Original Media**. Enable **Check earlier VideoNest project indexes** to check registered Studio projects and outstanding export jobs in earlier local profiles, including the 8.0 test profile. The check is optional and reads those profiles without changing them.
3. Choose **Add Project Folders…** for saved Studio, Quick Edit and portable projects. Choose the folder containing the project document. VideoNest checks that level only. Add nested project folders separately. For a Studio file, a clip removed from the current edit can still be needed to restore the previous revision.
4. If the check is incomplete, reconnect the volume, verify access and inspect unreadable documents before trying again. Unregistered projects outside the selected folders can be missed. Never rely on this check as your only backup.

## Save and recover a project

The project window distinguishes the main file, recovery draft and local backup. **Retry Backup** verifies the saved revision before updating a backup. If the main file changed or the backup is damaged, save to a new location. **Restore Backup as Copy** opens a project with a new identity. A backup can preserve edit decisions while some original media is offline. Relink and verify the missing sources before delivery.

| Document | What to expect |
|---|---|
| Quick Edit | Continue in Studio to create a separate multitrack project. Review the transfer summary. Some changes may need a separate export. |
| VNEDIT 2 or 3 | Opening leaves the original intact. The first save requires a new file. |
| VNEDIT 4 | Used for ordinary projects and linear speed ramps. Adding a multi-stage ramp to a v4 file requires saving a new file. |
| VNEDIT 5 | Preserves multi-stage ramps. A previous revision can still require v5 after removing the ramp. Save a separate copy after removing all structured ramps to return to v4. |

Keep the earlier project and its media for any older editor you may need. Changes in the 8.0 copy do not travel back to the earlier document. Versions that predate Studio, including 3.3.0, cannot reopen a multitrack Studio project. To view a finished edit in an older player, export a compatible movie.

Developers using local builds 55 and 56 share a test queue. Complete or remove multi-stage ramp jobs in build 56 before returning to 55. The 8.0 production build uses a different profile.

## Choose a frame rate and deliver

**Use 25 fps** adopts the first source’s rate in this example and preserves the active production template, tracks and delivery choice. **Match Frame Size and Rate** also changes dimensions. **Switch Preset** previews the differences. Panel placement belongs to your workspace.

Use **Export**, **Project → Export**, ⌘E, ⇧⌘E or **Deliver → Review Export** to review the same plan. Select the destination, confirm the range and check unapplied audio changes before **Add to Queue**. Each job keeps a snapshot of the project. Later changes require a new job. Preview proxies assist editing. Export checks the original clips. For offline projects, choose a verified range that has all its sources, including transitions and referenced tracks.

Queue journal version 2 supports effects and marked ranges. VideoNest also reads version 1. Keep test profiles separate. See [Testing](TESTING.md), [Speed & Ramping](SPEED-RAMPING.md) and [Privacy](PRIVACY.md).
