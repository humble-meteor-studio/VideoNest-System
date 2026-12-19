# Stage 2A timing and edit rules

Run `Tests/NLEModel.sh` from the source root. The optimized Swift 6 test uses synthetic presentation times and an offline file URL. It does not open a window or read media. Use the separate audiovisual proof for decoding, rendering and export.

## Clock

All time values are signed 64-bit integers at 35,280,000 ticks per second. Durations are positive and starts are nonnegative. Every range includes In and excludes Out. At a join, the incoming clip supplies the first picture at its start. Gaps have no clip. Track order determines layer order. Clips on different tracks may overlap. The prototype rejects simultaneous clips on a single track.

1. A sequence frame spans exactly `35_280_000 × fpsDenominator / fpsNumerator` ticks. The model rejects fractional tick periods. A frame at 25 fps spans 1,411,200 ticks and a frame at 60 fps spans 588,000 ticks.
2. Subtract the clip's start from the sequence tick to obtain local time. At constant forward speed, the source tick is `sourceIn + floor(local × (sourceOut − sourceIn) / duration)`. Products use 128-bit intermediates. A split or trim whose new boundary falls between two source ticks fails atomically. Rounding that cut could change both segments' playback rates.
3. Use the latest actual presentation timestamp at or before that source tick. There is no picture before the first timestamp. Import converts media timestamps to the clock by rounding to the nearest tick with ties away from zero. Never derive a VFR picture index from nominal fps.
4. Sample n starts at `n × 35_280_000 / sampleRate`. Both 44,100 and 48,000 Hz have integral periods. A half-open time range takes the ceiling of both endpoints in sample units. This assigns a boundary sample exactly once. Audio resampling and source decoding are separate renderer decisions.

## Editing

Source UUIDs identify media references independently of file location. Clip UUIDs identify occurrences. A source scene is evaluated on the source clock for every occurrence in its sequence. A clip mark is measured from that occurrence's start. A fixed sequence mark keeps its absolute ticks even if the last clip is removed. Marks do not extend the sequence.

Linked picture and sound share a start, duration and link UUID. Move, split, trim, retime and remove apply to the entire group. The original left half retains its IDs on split. Each right occurrence gets a new ID and the right group gets one new shared link ID. Locks, invalid source bounds and collisions reject the whole operation. Silent timeline shifts are never implied.

Use `history.preview(edit)` to inspect affected clips and the original local marks that would change or disappear. The proposed project includes their replacements. Previewing a split allocates provisional IDs. Read committed IDs from the project after applying the edit. A local range crossing a cut becomes two pieces, and a range starting at the cut belongs only to the right. A trim intersects marks with the retained section and rebases them to zero. A speed change maps both boundaries with `ceil(oldLocal × newDuration / oldDuration)`. A change that would collapse an entire local mark is rejected. Undo and redo restore the exact stored decisions, including occurrence IDs.

## Reserved for later stages

Linked subtitle intervals should follow clip marks. Point keyframes should follow the same local clock, moving with the occurrence and going to the right at an exact cut. Curve continuity at new boundaries needs separate interpolation tests.

Freeze, reverse and speed ramps are outside this prototype. The planned freeze holds one indexed picture with silent linked audio. Reverse starts at the last included source tick, never at exclusive Out, with linked audio silent until reverse audio is explicitly supported. A speed ramp will need a monotonic accumulated source-time map per direction and one shared inverse for marks, subtitles and keyframes. Do not infer these modes from a zero or negative duration.

The JSON round trip verifies value preservation only. Media authentication, revision control, migration and the durable document format remain separate checks.
