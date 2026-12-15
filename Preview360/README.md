# VideoNest System 3.0.0 · 360° Preview 6

This local preview adds a 360° review window for paired Insta360 ONE R 5.7K AVC files at 30000/1001 fps. Requires Apple silicon and macOS 27 or later. No camera SDK, external player, download or conversion is required. The preview has its own identifier and registers no document types. Its ordinary player uses the standard release decoder inventory, including the direct-only policy for HEVC. The camera window uses Apple frameworks and Metal.

From this directory, choose a new destination on a local volume. Use the macOS 27 SDK.

```sh
./combined.sh "../outputs/VideoNest System 3.0.0 - 360 Preview 6.app"
```

Open normal videos as usual. Choose File → Open 360° Recording or Folder… (Option-Command-O) for a camera folder, or open a single INSV file from the ordinary player. A separate 360° window keeps each lens pair together. Closing that window returns to the ordinary queue. In a mixed folder, ordinary and paired recordings have separate counts, review data and controls. The 360° window starts with its own view and rating storage shared with earlier 360° previews. The standalone camera target is also available via `./build.sh`.

## Camera controls

In the camera window, open a folder or either lens file with Command-O. Keep both VID files with the original camera names. Playback starts paused. Use Space to play, M to mute, drag or scroll with two fingers to look around, pinch or Command +/− to zoom, Command-0 to reset and double-click to toggle full screen. Up and Down select another recording. Left and Right step in pause or jump by the configured interval during playback (five seconds by default).

## Finding events around the camera

- Command-1 opens 360° View. Command-2 opens Dual View with two headings 180° apart. Reset with Command-0 to put the front on the left and rear on the right. Command-3 shows a full 2:1 Panorama. Drag to turn, or click a point in either overview to pause and inspect it in 360° View. Double-click toggles full screen.
- Choose View → Play Samples → Guided Tour to look forward, right, back, left and forward again at 10%, 30%, 50%, 70% and 90% of the recording. Each sample lasts up to four seconds. Slow Pan turns through one revolution over the same samples. It turns faster on short recordings.
- Drag to stop a tour and examine a detail. Space stops the tour. Press Space again to play normally from this point. Sampling skips parts of longer recordings and never assigns a rating.

## Saving views and inspecting motion

- Command-4 opens Little Planet. Drag to rotate and zoom to change the size of the planet. Click a detail to open it in 360° View. The ground is in the center.
- Remember View saves the chosen projection, direction and field of view locally for each verified master pair. Enable it from View. Lock Direction temporarily carries a view across recordings and takes priority over saved views without overwriting them. The lock lasts for the session.
- Command-D bookmarks a frame with its view. Choose View → 360° Bookmarks to return paused or remove a bookmark. Bookmarks are separate from ratings. Positions and view data stay in the local preview store.
- Motion Smoothing (Experimental) is optional for each recording. The tested firmware v1.2.64_build1 supplies a 500 Hz sensor track with a verified timing profile. Corrections are capped at 10° and based on a centered two-second window. This may soften short shakes or introduce unwanted movement. The horizon is not dynamically locked. Untested camera modes, incomplete traces and other firmware are outside the verified profile.
- File → Capture View… saves the paused view as a PNG without player controls, up to 4096 pixels on the longest side. File → 360° Contact Sheet… renders four headings at up to five times from the master pair. Choose a new filename. Existing files are protected. Both actions use the current smoothing setting.

## Reviewing recordings

- Command-B opens the sidebar. One recording has one row, duration, thumbnail and rating. Command-I shows the files and any warnings. The current directory updates on changes. Use Command-R to toggle Review Mode.
- In Review Mode, Command-[ returns to the preceding rated recording in list order. Reopen the folder and choose Resume Review in the sidebar to return to the saved frame, paused. The × next to Resume Review forgets the position. The local checkpoint stores hashes and a frame number. It requires an unambiguous matching pair and folder on the same volume. A new copy or a remounted volume may not match. The view resets unless Remember View or Lock Direction is in effect.
- Ordinary videos and unrelated files in a mixed folder stay outside this 360° queue.
- The default rating keys are K for Keep, R for Review Again, X for Remove Later, U for Clear Rating and S for Skip. No rating moves any files. Ratings use a local fingerprint of both master files and survive matching renames on the same volume. New copies are independent. The camera window reads the combined preview's shortcut choices, review advance preference, skip interval and archive folder when it opens. The standalone camera target reads the stable app's saved preferences without writing to that domain.
- A requests Archive (default subfolder `archive`). Command-Delete requests Move to Trash only where the app can verify access and support Undo on the same volume. Check the names and confirm before moving. Command-Z undoes the last file move in this folder during this session. Switching folders or quitting clears move history. Keep any archive or Trash items intact until restored.
- Both VID files are required. The LRV 11 file is optional. This preview accepts the measured ONE R file layout and checks the lens roles, video timelines, calibration and shared audio samples. Unexpected siblings, active writes, mismatches and conflicts block moves. File checks are conservative and locks are advisory. Finish copying before reviewing. Do not disconnect storage or edit the files during a move.
- Each rename refuses to replace an existing file. A multi-file move is not atomic. After an error the app tries to roll back completed steps. If interrupted, check the displayed source and destination paths in Finder. Reconnect missing storage before deciding where to restore files. The app never replays a move automatically.
- Ratings are stored as keys and values under Application Support in `app.humblemeteor.videonest.preview360`. A temporary recovery note in that directory holds paths for the current move. Normal completion or full rollback removes the note. If recovery is incomplete, check all files before acknowledging the note. Thumbnails stay in memory.

## Playback

- The audio track from VID 00 drives both lens readers. Pause and frame stepping keep audio stopped. A short gap at the end of the audio is filled with silence through the final common frame. If audio is unavailable the player uses a monotonic clock.
- During a timeline drag, a compatible LRV 11 provides lower-resolution frames. Matching checks include calibration, initial orientation, timeline endpoints and audio samples. Missing or incompatible proxies fall back to the original pair. Release always resolves the exact frame from the originals and restores the previous playback state. New input supersedes pending seeks.
- Each lens keeps a small window of decoded frames for stepping. While changing the view or scrubbing, the render target is capped at 1440 pixels on its longest side. It returns to the window's native resolution when the interaction settles.
- The initial gravity estimate provides a fixed horizon for the tested mounting orientation. Heading is relative to the starting view. The radial correction is an approximation based on four recordings from one camera. Near objects, parallax, movement and exposure differences can make seams visible. Motion smoothing is evaluated only on the tested profile.

## Local checks

Set FIXTURES to the absolute path of the private four-recording fixture directory in chronological order. Keep camera data outside Git. Run from this directory. The audio and playback checks mute the player without changing system volume. The window test briefly switches to full screen and needs a visible, focused window.

```sh
bash Tests/explore.sh
../outputs/SampleCheck
../outputs/ProjectionCheck "$FIXTURES"
../outputs/PlanetCheck "$FIXTURES"
../outputs/ViewsCheck "$FIXTURES"
../outputs/ExportCheck "$FIXTURES"
bash Tests/gyro.sh
../outputs/GyroCheck "$FIXTURES"
../outputs/ResumeCheck "$FIXTURES"
../outputs/TourCheck "$FIXTURES"
bash Tests/review.sh
../outputs/GroupCheck "$FIXTURES"
../outputs/MoveCheck
../outputs/ReviewCheck "$FIXTURES"
../outputs/Workflow "$FIXTURES"
bash Tests/build.sh
../outputs/Geometry "$FIXTURES"
../outputs/ProxyCheck "$FIXTURES"
../outputs/AudioCheck "$FIXTURES"
bash Tests/playback.sh ../outputs/Playback
../outputs/Playback "$FIXTURES" 120
./build.sh "../outputs/WindowCheck.app" --test
open -n -W --stdout "$PWD/../outputs/window.log" -a "$PWD/../outputs/WindowCheck.app" "$FIXTURES" --args "$FIXTURES"
```

The combined-window smoke test uses a disposable folder containing copies of one short camera group (three INSV files) and one playable MP4 with sound. Choose unused destinations. Do not select the original folder. For ordinary regression coverage see the top-level test instructions.

```sh
./combined.sh ../outputs/Bridge.app --test
VN_BRIDGE_FOLDER="$MIXED" VIDEONEST_REGRESSION_DIR="$(mktemp -d)" ../outputs/Bridge.app/Contents/MacOS/VideoNest
```

PlanetCheck checks projection and inverse focus. GyroCheck compares nearby frames and validates the sensor timing and correction. ViewsCheck tests persistence and restoration. ExportCheck renders in temporary storage and checks image pixels, metadata and collision protection. SampleCheck verifies sample timing and headings. ProjectionCheck compares both halves against independent views and tests click coordinates on the GPU. ResumeCheck uses a temporary mixed folder. TourCheck runs both styles with muted playback and tests interruptions and review recovery.

GroupCheck and Workflow mutate only temporary copies. MoveCheck injects a private test bin, collisions, cancellation, a simulated disconnect and failed rollback. ReviewCheck uses disposable ratings. The window harness disables file moves, checks the confirmation sheet and cancels it. Check for PASS in the window log. The geometry probe uses off-screen Metal textures. The proxy check compares each lens with its original and exercises cancellation and buffer limits. The audio check compares decoded PCM and clock progression. Playback measures error against the audio clock after GPU completion, including a timed run on the third recording. The window test separately estimates screen presentation delay using Metal presentation timestamps and the audio clock at submission. Neither measures acoustic output latency.

For a paired decoder benchmark, set BASELINE to a separate copy of the phase 2 Preview360 directory. Each run samples both planes in both lenses for 532 requests.

```sh
bash Tests/latency.sh "$BASELINE" ../outputs/Before
bash Tests/latency.sh . ../outputs/After
../outputs/Before "$FIXTURES" > ../outputs/before.txt
../outputs/After "$FIXTURES" > ../outputs/after.txt
python3 Tests/compare.py ../outputs/before.txt ../outputs/after.txt
```
