# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare 2x Switch80 panels. Arguments: ffmpeg, before54, after55."""
from collections import Counter
import math, subprocess, sys, tempfile
from pathlib import Path
ff, old, new = sys.argv[1:]
def pixels(folder, name, srgb=False):
    path = Path(folder)/(name+'.png')
    with tempfile.TemporaryDirectory() as t:
        if srgb:
            converted = Path(t)/'converted.png'
            subprocess.run(['sips','-m','/System/Library/ColorSync/Profiles/sRGB Profile.icc',path,'--out',converted],check=True,stdout=subprocess.DEVNULL)
            path = converted
        return subprocess.check_output([ff,'-v','error','-i',path,'-f','rawvideo','-pix_fmt','rgb24','-'])
def crop(data,box):
    x,y,u,v = (int(i*2) for i in box)
    assert len(data)==2560*1600*3
    return b''.join(data[(l*2560+x)*3:(l*2560+u)*3] for l in range(y,v))
def colors(data,box):
    s=crop(data,box)
    return Counter(zip(s[::3],s[1::3],s[2::3]))
def near(counts,h):
    return sum(n for rgb,n in counts.items() if max(abs(x-y) for x,y in zip(rgb,bytes.fromhex(h)))<=2)
def contrast(c1,c2):
    def luminance(rgb):
        a=[i/255 for i in rgb]
        return sum(m*(x/12.92 if x<=0.04045 else ((x+0.055)/1.055)**2.4) for x,m in zip(a,(.2126,.7152,.0722)))
    x,y=sorted(map(luminance,[c1,c2]))
    return (y+.05)/(x+.05)
for name,box in [('Edit',(310,125,917,460)),('Audio',(22,125,630,460)),('Color',(124,125,732,460)),('Color',(877,130,1258,243)),('DarkScene',(310,125,917,460)),('BrightScene',(310,125,917,460))]:
    a,b=[crop(pixels(root,name),box) for root in (old,new)]
    print(name,box,'pixels',len(a)//3,'identical',a==b)
    assert a==b
for i,name in enumerate('Media Cut Edit Effects Color Audio Deliver'.split()):
    panel=pixels(new,name,True)
    amounts=[near(colors(panel,(x-52,84,x+52,87)),'f8bb3f') for x in [640+(k-3)*109 for k in range(7)]]
    print('Underline',name,amounts)
    assert amounts[i]>=104*3*4*.94 and sum(amounts)==amounts[i]
for name in ['Empty','Edit','Deliver']:
    panel=pixels(new,name,True)
    counts=[near(colors(panel,b),'f8b32e') for b in [(1150,1,1280,48),(250,119,967,459),(876,394,1278,500)]]
    print('Gold pixels in Export, Add Media, Review Export',name,counts)
    assert [v>2000 for v in counts]==[name=='Edit',name=='Empty',name=='Deliver']
for key in ('Light','Dark'):
    assert pixels(new,'Contrast'+key)!=pixels(new,'Light' if key=='Light' else 'Empty')
    print('Distinct increased contrast panel',key)
panel=pixels(new,'Edit',True)
counts=colors(panel,(0,0,1280,800))
def sample(h):
    return max([(v,k) for k,v in counts.items() if max(abs(x-y) for x,y in zip(k,bytes.fromhex(h)))<=2])[1]
for role,a,b,minimum in [('Button','07111c','f8b32e',4.5),('Tab','f8bb3f','2d281e',4.5),('Other tabs','bcc0c8','111317',4.5),('Media','f8bb3f','191b20',4.5),('Video target','f8bb3f','305676',3),('Audio target','f8bb3f','305d4c',3),('Playhead','ff7356','0e1014',3),('Icon','c9cad0','212328',3)]:
    first,second=sample(a),sample(b)
    value=contrast(first,second)
    print(role,bytes(first).hex(),bytes(second).hex(),round(value,2),'min',minimum)
    assert value>=minimum
print('PASS Amber Gold')
