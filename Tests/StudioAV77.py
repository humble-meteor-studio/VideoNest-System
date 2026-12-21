# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Independent MOV decoder and speech test material for P07/P09."""
import array, json, math, random, struct, subprocess, sys, wave
from pathlib import Path

mode, ff = sys.argv[1:]
def run(*args, raw=None):
    return subprocess.run([ff, '-nostdin', '-loglevel', 'error', '-n', *args], input=raw,
                          stdout=subprocess.PIPE, check=True).stdout
def read_audio(name):
    return array.array('f',run('-i',name,'-vn','-ar','48000','-ac','1','-f','f32le','-'))

def seed():
    rng = random.Random(773)
    # Continuous low reference for sample-accurate dropout tests across silences.
    soundtrack = array.array('h', (rng.randint(-380,380) for _ in range(7*48000)))
    for n,(lo,hi) in enumerate([(240,1000),(1260,1900),(3200,4000),(4200,4700),(4900,5500),(6400,6900)]):
        speech = read_audio('v%d.aiff'%n)
        audible = [j for j,s in enumerate(speech) if abs(s) > 0.003]
        assert audible
        speech = speech[min(audible):max(audible)+1]
        # Fit each word to its measured cue.
        count = (hi-lo)*48
        for j in range(count):
            soundtrack[lo*48+j] += round(21000 * speech[j*len(speech)//count])
    with wave.open('master.wav','wb') as sound:
        sound.setparams((1,2,48000,len(soundtrack),'NONE','not compressed'))
        sound.writeframes(soundtrack)
    # Top strip encodes the camera clock with eight binary bars, lower
    # portion is the camera ID. B starts 80 ms early.
    for i,angle in enumerate('ABC'):
        video = bytearray()
        for k in range(175):
            bits = b''.join(bytes([255 if k & (1<<b) else 0])*120 for b in range(8))
            video += bits*40 + bytes([255 if c == i else 0 for c in range(3)])*(320*140)
        run('-f','rawvideo','-s','320x180','-r','25','-pix_fmt','rgb24','-i','-',
            '-i','master.wav','-filter:a','adelay=80:all=1,atrim=duration=7' if i == 1 else 'anull',
            '-c:v','libx264','-threads','2','-preset','veryfast','-g','25','-pix_fmt','yuv420p',
            '-c:a','pcm_s16le',angle+'.mov',raw=video)
    print("PASS 3 cameras at 25 fps, 2 synthetic speakers, external PCM 48 kHz")

def verify(name, original, frames):
    raw = run('-i',name+'.mov','-an','-f','rawvideo','-pix_fmt','rgb24','-')
    expected = json.loads(Path(name+'.json').read_text())
    pitch = 320*180*3
    assert len(raw) == len(frames)*pitch
    assert len(expected) == len(frames)
    for k,t in enumerate(frames):
        pixel = raw[k*pitch+320*100*3:][:3]
        camera = pixel.index(max(pixel))
        time = sum((1<<b) for b in range(8) if raw[k*pitch+320*20*3+120*b+60] > 128)
        assert camera == expected[k], (name,k,camera,expected[k])
        assert time == t + (2 if camera == 1 else 0), (name,k,time,t,camera)
    audio = read_audio(name+'.mov')
    assert len(audio) == len(frames)*1920, len(audio)
    reference = array.array('f')
    for t in frames:
        reference.extend(original[t*1920:(t+1)*1920])
    gain = sum(x*y for x,y in zip(reference,audio))/sum(x*x for x in reference)
    peak = max(abs(x*gain-y) for x,y in zip(reference,audio))
    assert 0.2 < gain <= 2 and peak < 0.0001, (name,gain,peak)
    print("PASS",name,"all",len(frames),"angle IDs and frame numbers,",len(audio),
          "PCM samples, peak residual",peak)

if mode == 'seed':
    seed()
else:
    original = read_audio('master.wav')
    verify('Live',original,list(range(175)))
    # Remove [4120,4760) and [5600,6320), retain original pause at 1.90–3.20.
    verify('Interview',original,list(range(103))+list(range(119,140))+list(range(158,175)))
