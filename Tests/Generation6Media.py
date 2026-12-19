# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build original, numbered synthetic footage, then independently read every output frame."""
import math, subprocess, sys
from pathlib import Path
from array import array

ff, op = sys.argv[1:3]
w,h=480,270
def call(*args,**kw):
    return subprocess.run([ff,'-nostdin','-v','error','-n',*map(str,args)],check=True,**kw)
def generate():
    for source,(file,seconds,tint) in enumerate([('A/Lake.mov',30,'265475'),('B/Lake.mov',8,'984325'),('C/Pier.mov',8,'16583a')],1):
        Path(file).parent.mkdir()
        vf="drawtext=fontfile=/System/Library/Fonts/SFNSMono.ttf:text='SHOT "+str(source)+"    %{n}':fontsize=35:fontcolor=white:x=(w-text_w)/2:y=115"
        with subprocess.Popen([ff,'-v','error','-n','-f','rawvideo','-pix_fmt','rgb24','-s','480x270','-r','25','-i','-', '-f','lavfi','-i',f'sine=f={350*source}:d={seconds}:r=48000','-vf',vf,'-pix_fmt','yuv420p','-c:v','libx264','-preset','veryfast','-threads','2','-crf','12','-g','25','-bf','0','-c:a','pcm_s16le',file],stdin=subprocess.PIPE) as proc:
            color=bytes.fromhex(tint)
            back=b''.join(bytes(max(0,min(255,c+int(30*math.sin(y*.019)))) for c in color)*w for y in range(h-18))
            for n in range(seconds*25):
                bits=source*1024+n
                line=b''.join((b'\xff' if bits&(1<<i) else b'\x00')*(40*3) for i in range(12))
                proc.stdin.write(back+line*18)
            proc.stdin.close()
            assert proc.wait()==0
    for name,f in [('music',660),('air',990)]:
        call('-f','lavfi','-i',f'sine=f={f}:d=30:r=48000','-af',"volume='if(lt(mod(t,1),0.14),1,0.12)':eval=frame",name+'.wav')

def verify(file,wanted):
    raw=call('-i',file,'-an','-vf','scale=480:270,crop=480:6:0:258,format=gray','-fps_mode','passthrough','-f','rawvideo','-',stdout=subprocess.PIPE).stdout
    data=[sum(1<<j for j in range(12) if raw[k+20+40*j]>128) for k in range(0,len(raw),w*6)]
    assert len(data)==len(wanted),(file,len(data),len(wanted))
    for k,(a,b) in enumerate(zip(data,wanted)):
        assert a==b,(file,k,divmod(a,1024),divmod(b,1024))
    print('PASS',file,len(data),'verified picture identifiers', [divmod(data[i],1024) for i in [199,200,299,300] if i<len(data)])
def audio(file):
    samples=array('f',call('-i',file,'-vn','-ar','48000','-ac','1','-f','f32le','-',stdout=subprocess.PIPE).stdout)
    assert 1440000-1<=len(samples)<=1441024,(file,len(samples))
    assert max(map(abs,samples))>0.025
    return samples
def verify_scene_audio():
    samples=array('f',call('-i','scenes.mp4','-vn','-ar','48000','-ac','1','-f','f32le','-',stdout=subprocess.PIPE).stdout)
    assert 288000-1<=len(samples)<=289024, len(samples)
    # Each camera has its own tone. Check order and continuity on both sides
    # of each edit, independently of the picture identifiers.
    def energy(values,f):
        k=2*math.pi*f/48000
        return sum(x*math.sin(k*i) for i,x in enumerate(values))**2 + sum(x*math.cos(k*i) for i,x in enumerate(values))**2
    for block in range(60):
        values=samples[block*4800:(block+1)*4800]
        expected=(350,1050,700)[block//20]
        levels={f:energy(values,f) for f in (350,700,1050)}
        other=max(e for f,e in levels.items() if f!=expected)
        assert levels[expected]>max(1,10*other),(block,expected,levels)
    print("PASS A–C–B audio in all 60 consecutive 100 ms blocks")
if op=='generate': generate()
else:
    def expected(s): return [(s*1024+n-175 if 200<=n<300 else 1024+n) for n in range(750)]
    verify('original.mp4',expected(2))
    if op=='verify':
        verify_scene_audio()
        verify('scenes.mp4', [1024+i for i in range(50)] + [3072+i for i in range(50,100)] + [2048+i for i in range(25,75)])
        verify('changed.mp4',expected(3))
        for i in range(3): verify(f'split/Part{i}.mp4',expected(3)[i*250:(i+1)*250])
        a,b=audio('original.mp4'),audio('changed.mp4')
        assert len(a)==len(b)
        assert len(a)>=30*48000
        for t in range(30):
            pos=t*48000
            # Same AAC encoder and clock. A whole sample shift in the combined signal must be visible.
            ref=a[pos:pos+48000]
            ratio=math.sqrt(sum((x-y)**2 for x,y in zip(ref,b[pos:pos+48000]))/sum(x*x for x in ref))
            assert ratio < 0.02,(t,ratio)
        print('PASS non-silent AAC reference vs replacement over all 30 seconds',len(a),'samples')
