# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare exported zero crossings to the integrated velocity, independent of Studio."""
import sys, subprocess, array

pcm=array.array('f',subprocess.check_output([sys.argv[1],'-v','error','-i','flow2.mov','-vn','-ar','48000','-ac','1','-f','f32le','-']))
assert len(pcm)==96000
def integrated(t):
    points=[(0,1),(.2,.25),(.5,1.9),(.8,.25),(1,1)]
    s=0
    for (x,y),(end,last) in zip(points,points[1:]):
        f=max(0,min(1,(t-x)/(end-x)))
        s+=(end-x)*(y*f+(last-y)*(f**3-f**4/2))
    return s
cycles=0
worst=0
for i in range(1,len(pcm)):
    if pcm[i-1]<0<=pcm[i]:
        cycles+=1
    if i%1920==0 or i==len(pcm)-1:
        target=880*integrated(i/96000)/integrated(1)
        worst=max(worst,abs(cycles-target))
print('P08 mono 48 kHz, samples',len(pcm),'cycles',cycles,'worst error (cycles) at video boundaries',worst)
assert worst<1.1 and max(pcm)>0.01
