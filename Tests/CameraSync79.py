# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Three MOV files, two angles, embedded timecode across midnight, independent mix and frame verification."""
import array, math, random, subprocess, sys, wave
from pathlib import Path
mode, ff = sys.argv[1:]
def run(*args, raw=None):
    return subprocess.run([ff, '-nostdin', '-loglevel', 'error', '-n', *args], input=raw,
                          stdout=subprocess.PIPE, check=True).stdout
def read_audio(name):
    return array.array('f',run('-i',name,'-vn','-ar','48000','-ac','1','-f','f32le','-'))

if mode == 'seed':
    rng = random.Random(792)
    soundtrack = array.array('h')
    for _ in range(1000):
        peak = rng.randint(200,8300)
        soundtrack.extend(rng.randint(-peak,peak) for _ in range(480))
    with wave.open('master.wav','wb') as sound:
        sound.setparams((1,2,48000,len(soundtrack),'NONE','not compressed'))
        sound.writeframes(soundtrack)
    for i,(angle,start,frames,tc) in enumerate([('A',0,250,'23:59:58:00'),('B',0,50,'23:59:58:00'),('B2',4,150,'00:00:02:00')]):
        video = bytearray()
        for k in range(frames):
            bits = b''.join(bytes([255 if k & (1<<b) else 0])*120 for b in range(8))
            video += bits*40 + bytes([255 if c == i else 0 for c in range(3)])*(320*140)
        run('-f','rawvideo','-s','320x180','-r','25','-pix_fmt','rgb24','-i','-',
            '-ss',str(start),'-t',str(frames/25),'-i','master.wav',
            '-c:v','libx264','-threads','2','-preset','veryfast','-g','25','-pix_fmt','yuv420p',
            '-timecode',tc,'-c:a','pcm_s16le',angle+'.mov',raw=video)
    run('-f','lavfi','-i','anoisesrc=d=120:c=white:a=0.1:r=48000:seed=791',
        '-af',"volume='mod(random(3)*10,1)':eval=frame",'longA.wav')
    run('-i','longA.wav','-af','asetrate=48012,aresample=48000','longB.wav')
    print("PASS 2 angles, B restart, gap, midnight timecode, external PCM 48 kHz")
elif mode == 'verify':
    raw = run('-i','Restart.mov','-an','-f','rawvideo','-pix_fmt','rgb24','-')
    pitch = 320*180*3
    assert len(raw) == 250*pitch
    for k in range(250):
        pixel = raw[k*pitch+320*100*3:][:3]
        camera = pixel.index(max(pixel))
        time = sum((1<<b) for b in range(8) if raw[k*pitch+320*20*3+120*b+60] > 128)
        expected = 1 if 20<=k<50 else 2 if k>=101 else 0
        frame = (k-100)*1000//1009 if expected == 2 else k
        assert camera == expected and time == frame, (k,camera,time,expected,frame)
    audio = read_audio('Restart.mov')
    reference = read_audio('master.wav')
    assert len(audio)==len(reference)==480000
    gain = sum(x*y for x,y in zip(reference,audio))/sum(x*x for x in reference)
    peak = max(abs(x*gain-y) for x,y in zip(reference,audio))
    assert 0.2 < gain <= 2 and peak < 0.0001, (gain,peak)
    print("PASS independent decode 250 frames, angles, 9000 ppm drift, gap fallback, 480000 master samples")
