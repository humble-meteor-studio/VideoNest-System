import sys,subprocess
ff=sys.argv[1]
def read(video,params):
    return subprocess.check_output([ff,'-v','error','-i',video]+params+['-'])
for file,w,h in [('covered2.mov',320,192),('portrait2.mov',180,320)]:
    frames=read(file,['-f','rawvideo','-pix_fmt','gray'])
    assert len(frames)==50*w*h
    misses=[]
    for i in range(50):
        x=40+5*i
        if w==180:x=round((x-max(0,min(212,x-54)))*320/192)
        y=round(76*h/192)
        r=9 if h==192 else 15
        vals=[frames[(i*h+j)*w+k] for j in range(y-r,y+r+1) for k in range(x-r,x+r+1)]
        if max(vals)>12:misses.append((i,max(vals)))
    print(file,"50 frames, coverage misses",misses)
    assert not misses
for name in sys.argv[2:]:
    frames=read(name,['-vf','scale=160:96','-f','rawvideo','-pix_fmt','gray'])
    pcm=read(name,['-ar','48000','-ac','1','-f','s16le'])
    print(name,len(frames)//15360,len(pcm)//2,max(pcm))
    assert len(frames)==50*15360 and abs(len(pcm)//2-96000)<2 and max(pcm)>0
