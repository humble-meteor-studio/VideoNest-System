# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Read only our synthetic delivery. Independent of the Swift encoder."""
from pathlib import Path
from struct import unpack_from
from uuid import UUID
import wave

base = Path("Audio")
raw = (base / "Timeline.aaf").read_bytes()
free, end, reserved = 0xffffffff, 0xfffffffe, 0xfffffffd
assert raw[:8] == bytes.fromhex("d0cf11e0a1b11ae1")
assert UUID(bytes_le=raw[8:24]).hex == '42464141000d4d4f060e2b34010101ff'
assert len(raw)%512 == 0 and b'Stereo.wav'.decode().encode('utf-16le') not in raw
def val(fmt,b,offset=0):
    return unpack_from('<'+fmt,b,offset)[0]
def words(b):
    return unpack_from('<%dI'%(len(b)//4),b)
def sector(i):
    return raw[512*(i+1):512*(i+2)]
fatids = words(raw[76:512])[:val('I',raw,44)]
fat = words(b"".join(sector(i) for i in fatids))
assert all(fat[i]==reserved for i in fatids)
seen = set(fatids)
def chain(pos,table=fat,read=sector,taken=seen):
    result = []
    while pos != end:
        assert pos not in taken
        taken.add(pos)
        result.append(read(pos))
        pos = table[pos]
    return b"".join(result)

directory = chain(val("I",raw,48))
mini = chain(val("I",directory,116))[:val("Q",directory,120)]
minifat = words(chain(val("I",raw,60)))
used = set()
def stream(e):
    offset, size = unpack_from('<IQ',e,116)
    if size < 4096:
        return chain(offset,minifat,lambda i:mini[64*i:64*(i+1)],used)[:size]
    return chain(offset)[:size]

names = set()
def tree(i,out,parent_red=False):
    if i == free:
        return 0
    assert i not in names
    names.add(i)
    e = directory[128*i:128*i+128]
    name = e[:val("H",e,64)-2].decode("utf-16le")
    assert name not in out
    left,right,child = unpack_from('<3I',e,68)
    assert e[67] in (0,1) and not (parent_red and not e[67])
    a = tree(left,out,not e[67])
    if e[66] == 2:
        out[name] = stream(e)
    else:
        obj = {"class":UUID(bytes_le=e[80:96]).hex}
        tree(child,obj)
        out[name] = obj
    b = tree(right,out,not e[67])
    assert a == b
    return a + e[67]

doc = {}
tree(0,doc)
assert seen == set(range(len(raw)//512-1))
assert used == set(range(len(mini)//64))
root = doc["Root Entry"]
assert root["referenced properties"] == bytes.fromhex("4c0100040000000200043b05260000")
def get(o,p):
    b = o['properties']
    assert b[:2] == b'L '
    n = val('H',b,2)
    cursor = 4+6*n
    for i in range(n):
        pid,form,length = unpack_from('<HHH',b,4+i*6)
        data = b[cursor:cursor+length]
        cursor += length
        if pid != p:
            continue
        if form == 0x82:
            return data
        if form == 2:
            assert data[:5] == bytes.fromhex("0000011b10")
            return data[5:]
        key = data.decode('utf-16le').rstrip('\0')
        if form == 0x22:
            return o[key]
        index = o[key+' index']
        size = val('I',index)
        start = 12
        if form == 0x3a:
            idpid,width = unpack_from('<HB',index,12)
            start = 15
        else:
            assert form == 0x32
        elements = []
        for j in range(size):
            obj = o[key+"{%x}"%val('I',index,start)]
            start += 4
            if form == 0x3a:
                assert get(obj,idpid) == index[start+4:start+4+width]
                start += 4+width
            elements.append(obj)
        assert start == len(index)
        return elements
    raise AssertionError(hex(p))

def kind(o):
    return int(o['class'][12:14],16)
def text(o,p):
    return get(o,p).decode("utf-16le").rstrip("\0")
header = get(root,2)
sound, = get(get(header,0x3b04),0x2605)
mobs = {get(m,0x4401):m for m in get(get(header,0x3b03),0x1901)}
assert len(mobs)==9
comp, = [m for m in mobs.values() if kind(m)==0x35]
assert text(comp,0x4402)=='Återklang'
lanes = get(comp,0x4403)
assert len(lanes)==4
for lane,slot in enumerate(lanes):
    assert val("I",get(slot,0x4801))==lane+1
    assert words(get(slot,0x4b01))==(48000,1) and val('q',get(slot,0x4b02))==0
    name = text(slot,0x4802)
    assert ("Röst" if lane<2 else "Musik") in name and name.endswith("LR"[lane%2])
    seq = get(slot,0x4803)
    assert kind(seq)==0xf and val("q",get(seq,0x202))==24001
    cursor = 0
    segments = []
    for c in get(seq,0x1001):
        assert get(c,0x201)==get(sound,0x1b01)
        duration = val('q',get(c,0x202))
        if kind(c)==0x11:
            assert val('q',get(c,0x1201))==cursor
            master = mobs[get(c,0x1101)]
            assert kind(master)==0x36
            src = mobs[get(get(get(master,0x4403)[0],0x4803),0x1101)]
            assert kind(src)==0x37
            wav = get(src,0x4701)
            assert words(get(wav,0x3001))==(48000,1) and val('q',get(wav,0x3002))==24001
            file = text(get(wav,0x2f01)[0],0x4001)
            assert file=='A%03d_C%02d.wav'%(lane//2+1,lane%2+1)
            assert get(wav,0x3801)==(base/file).read_bytes()[:44]
            segments.append((cursor,cursor+duration))
        else:
            assert kind(c)==9
        cursor += duration
    assert cursor==24001
    assert segments==([(1,4806),(4806,11213)] if lane<2 else [(12000,24001)]),segments
    with wave.open(str(base/file),'rb') as audio:
        assert audio.getparams()[:4]==(1,3,48000,24001)
        pcm = audio.readframes(24001)
        assert len(pcm)==72003
        start = segments[0][0]
        assert not any(pcm[:start*3]) and not any(pcm[segments[-1][1]*3:])
        peak = int.from_bytes(pcm[3*start:3*start+3],'little',signed=True)
        assert abs(peak-([8192,4096][lane%2]*256))<=2,peak
print("PASS standalone CFB tree, FAT, AAF links, WAV references, exact sample cuts, channel order and silence")
