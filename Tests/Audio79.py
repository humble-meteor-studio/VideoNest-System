# Optional test reader (pyaaf2), isolated from the application.
import aaf2, wave
from pathlib import Path
for folder in ['Audio','Edit','Surround']:
    with aaf2.open(folder+'/Timeline.aaf','r') as f:
        for obj, *_ in f.root.walk_references():
            obj.validate()
        seq, = f.content.compositionmobs()
        for lane in seq.slots:
            cuts = [c for c in lane.segment.components if isinstance(c,aaf2.components.SourceClip)]
            for c in cuts:
                assert c.media_kind == 'Sound'
                src = c.mob.slots[0].segment.mob
                wav = src.descriptor['Locator'].value[0]['URLString'].value
                with wave.open(str(Path(folder)/wav)) as audio:
                    assert audio.getnframes()==src.descriptor['Length'].value
                    assert c.start+c.length<=audio.getnframes()
                    if folder=='Edit':
                        assert cuts[0].start==6406 and cuts[1].start==49601,(cuts[0].start,cuts[1].start)
                        assert c.length in (4805,3203)
                        audio.setpos(c.start-200 if c is cuts[0] else c.start+4000)
                        raw = audio.readframes(1)
                        assert abs(int.from_bytes(raw,"little",signed=True)) in range(1048574,2097155)
        print("PASS external AAF reader",folder,len(seq.slots),"lanes")
