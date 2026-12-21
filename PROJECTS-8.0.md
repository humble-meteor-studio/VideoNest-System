# Projects and delivery in VideoNest 10.2.0 · Build 86

## Before you reorganize your media

VideoNest projects usually refer to media where it is stored. Moving an original can take a saved project or a paused export offline. Keep backups of both media and documents. When you need a self-contained copy, collect the media in a portable project and check that it opens without the original folder.

1. If you also use a local test build, finish its queued exports there. The production version does not move your test queue or import test settings.
2. Before cleanup, go to **Settings → Media Protection**. Enable **Protect media used in older projects** to check registered Studio projects and outstanding export jobs in earlier local profiles, including known development profiles through 10.2 build 83. The check is optional and reads those profiles without changing them.
3. Choose **Add Project Folders…** for saved Studio, Quick Edit and portable projects. Choose the folder containing the project document. VideoNest checks that level only. Add nested project folders separately. For a Studio file, a clip removed from the current edit can still be needed to restore the previous revision.
4. If the check is incomplete, reconnect the volume, verify access and inspect unreadable documents before trying again. Unregistered projects outside the selected folders can be missed. Never rely on this check as your only backup.

## Save and recover a project

The project window distinguishes the main file, recovery draft and local backup. **Retry Backup** verifies the saved revision before updating a backup. If the main file changed or the backup is damaged, save to a new location. **Restore Backup as Copy** opens a project with a new identity. A backup can preserve edit decisions while some original media is offline. Relink and verify the missing sources before delivery.

| Document | What to expect |
|---|---|
| Quick Edit | Continue in Studio to create a separate multitrack project. Review the transfer summary. Some changes may need a separate export. |
| VNEDIT 2 or 3 | Opening leaves the original intact. The first save requires a new file. |
| VNEDIT 4 | Used for ordinary projects and linear speed ramps. Adding a multi-stage ramp to a v4 file requires saving a new file. |
| VNEDIT 5 | Preserves multi-stage ramps. A previous revision can still require this format after removing a ramp. |
| VNEDIT 6 | Adds chroma key, early masks and transitions introduced in 8.1. |
| VNEDIT 7 | Stores Audio Studio settings such as advanced routing. |
| VNEDIT 8 | Supports advanced picture edits, linked graphics and multi-point speed curves. |
| VNEDIT 9 | Supports Rec.2100 HLG and additional effects and transitions introduced in 10.1. |
| VNEDIT 10 | Supports object masks and camera lane or timing correction data introduced in 10.2. |

Studio chooses the required document format from the edits and retained revision. Use **Save As…** with an unused name and keep the original document unchanged. A portable copy also needs a compatible reader. Its container can reach VNPORT 7. A portable copy includes source footage that may be concealed by masks in the rendered picture. Share only a checked movie when privacy matters.

## Return to build 61

The production builds share the same local profile. Build 61 cannot read VNEDIT 10. It also refuses a newer queue journal such as version 4 containing a completed delivery receipt. An empty list of active jobs does not ensure backward compatibility.

Before upgrading, finish queued work, quit every version, and back up the complete `~/Library/Application Support/VideoNest System 3` folder, settings, project documents, recordings and outputs. Before reverting, save the newer state separately, restore the complete earlier backup with the earlier app and open the untouched earlier document. Check existing output files and queued destinations before resuming. Follow the [rollback instructions](INSTALLATION.md#return-to-an-earlier-version).

## Choose a frame rate and deliver

**Use 25 fps** adopts the first source’s rate in this example and preserves the active production template, tracks and delivery choice. **Match Frame Size and Rate** also changes dimensions. **Switch Preset** previews the differences. Panel placement belongs to your workspace.

Use **Export**, **Project → Export**, ⌘E, ⇧⌘E or **Deliver → Review Export** to review the same plan. Select the destination, confirm the range and check unapplied audio changes before **Add to Queue**. Each job keeps a snapshot of the project. Later changes require a new job. Preview proxies assist editing. Export checks the original clips. For offline projects, choose a verified range that has all its sources, including transitions and referenced tracks.

Build 86 reads queue journal versions 1 through 7. The required version depends on saved jobs and delivery records. Keep test profiles separate. See [Testing](TESTING.md), [Speed & Ramping](SPEED-RAMPING.md) and [Privacy](PRIVACY.md).
