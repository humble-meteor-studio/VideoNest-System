# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Three minutes of synthetic local UHD material, moving indicators, unique frame IDs and a continuous audio reference."""
import array, json, math, random, struct, subprocess, sys, wave
from pathlib import Path
action,ff=sys.argv[1:]
duration=180
rate=25
n=duration*rate

def seed():
    rng=random.Random(87061)
    with wave.open("master.wav","wb") as w:
        w.setparams((1,2,48000,0,"NONE","not compressed"))
        for second in range(duration):
            w.writeframes(array.array("h",(rng.randrange(-3000,3001) for i in range(48000))))
    for angle,letter in enumerate("ABC"):
        p=subprocess.Popen([ff,"-nostdin","-v","error","-n","-f","rawvideo","-s","320x180","-pix_fmt","rgb24","-r","25","-i","-","-i","master.wav","-filter:a","adelay=80:all=1,atrim=duration=180" if angle==1 else "anull","-vf","scale=3840:2160:flags=neighbor,format=nv12","-threads","3","-c:v","h264_videotoolbox","-b:v","5M","-g","50","-c:a","pcm_s16le",letter+".mov"],stdin=subprocess.PIPE)
        base=bytes(240 if i==angle else 12 for i in range(3))*320
        for i in range(n):
            bits=b"".join(bytes([240 if (i>>b)&1 else 12])*60 for b in range(16))
            x=(i*4+angle*10)%290*3
            p.stdin.write(bits*42+base*72+(base[:x]+bytes([212,175,56])*30+base[x+90:])*66)
        p.stdin.close()
        assert p.wait()==0
        print("Created",letter,n,"frames",flush=True)

def read():
    expected=json.loads(Path("Live.json").read_text())
    assert len(expected)==n
    p=subprocess.Popen([ff,"-nostdin","-v","error","-threads","3","-filter_threads","2","-i","Live.mov","-vf","scale=320:180:flags=neighbor","-an","-f","rawvideo","-pix_fmt","rgb24","-"],stdout=subprocess.PIPE)
    for i,camera in enumerate(expected):
        frame=p.stdout.read(320*180*3)
        assert len(frame)==320*180*3
        cols=frame[80*960:80*960+3]
        c=cols.index(max(cols))
        clock=sum(1<<j for j in range(16) if frame[20*960+j*60+30]>128)
        assert (c,clock)==(camera,i+(2 if camera==1 else 0)),(i,c,clock,camera)
    assert not p.stdout.read(1) and p.wait()==0
    print("PASS UHD output",n,"frames, every angle and original clock")
    report=subprocess.run([ff,"-nostdin","-i","Live.mov","-map","0:v","-frames:v","1","-f","null","-"],check=True,capture_output=True,text=True)
    assert "3840x2160" in report.stderr and "48000 Hz, stereo" in report.stderr
    p=subprocess.Popen([ff,"-nostdin","-v","error","-i","Live.mov","-vn","-f","f32le","-"],stdout=subprocess.PIPE)
    peak=0
    with wave.open("master.wav") as w:
        for i in range(duration):
            x=array.array('h',w.readframes(48000)); both=array.array('f',p.stdout.read(48000*8))
            y=both[::2]
            assert y == both[1::2]
            assert len(y)==len(x)==48000
            if not i:
                gain=sum(a*b for a,b in zip(x,y))/sum(a*a for a in x)
                assert 0.2<gain*32768<2
            peak=max(peak,max(abs(a*gain-b) for a,b in zip(x,y)))
    assert not p.stdout.read(1) and p.wait()==0 and peak<0.0001,peak
    print("PASS external stereo mix from mono, samples per channel",duration*48000,"max residual",peak)
if action=="seed":seed()
elif action=="verify":read()
else: raise SystemExit(2)
