# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Read only our generated transfer fixtures through independent APIs."""
import os, xml.etree.ElementTree as ET
from fractions import Fraction as F
from urllib.parse import unquote
from unicodedata import normalize

dt = F(1001, 30000)
sample = F(1, 48000)
expected = [(1,5*dt,4*dt,20*dt),(1,28*dt,25*dt,2*dt),(2,7*dt,12*dt,12*dt),
            (-1,5*dt,4*dt,20*dt),(-2,10*dt+sample,0,7*dt)]
root = ET.parse("cuts.fcpxml")
assert root.find("resources/format").get("frameDuration") == "1001/30000s"
assert normalize("NFC",unquote(root.find("resources/asset/media-rep").get("src"))).endswith("/Räven & #1.mov")
clips = root.findall("project/sequence/spine/gap/asset-clip")
assert [(int(c.get("lane")), *(F(c.get(k)[:-1]) for k in ("offset","start","duration"))) for c in clips] == expected
assert [c.get("srcEnable") for c in clips] == ["video"]*3+["audio"]*2
assert [c.get("audioRole") for c in clips[-2:]] == ["dialogue","music"]
assert clips[-1].get("enabled") == "0"
print("PASS independent XML read and Fraction timing, paths, roles and lanes")
if os.getenv("VN_OTIO_READER"):
    import sys
    sys.path.insert(0,os.environ["VN_OTIO_READER"])
    import opentimelineio as otio
    t=otio.adapters.read_from_file("cuts.otio")
    assert [r.name for r in t.tracks]==["V1","V2","A1","A2","V3"]
    clips = [(i,c) for i,r in zip([1,2,-1,-2,3],t.tracks) for c in r if isinstance(c,otio.schema.Clip)]
    assert len(clips)==len(expected)
    for (i,c),(n,start,source,length) in zip(clips,expected):
        assert i==n
        for tm,goal in zip([c.range_in_parent().start_time,c.source_range.start_time,c.duration()],[start,source,length]):
            assert abs(tm.to_seconds()-float(goal)) < 1e-10
    print("PASS OpenTimelineIO",otio.__version__,"independent read, sample-precise times")
