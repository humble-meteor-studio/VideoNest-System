set -eu
ff=$1
"$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=320x192:r=25:d=2,geq=lum='if(between(N,23,26),90,if(between(X,31+5*N,49+5*N)*between(Y,67,85),if(gt(X,40+5*N),234,156),90))':cb=128:cr=128" -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" -c:v libx264 -preset ultrafast -crf 9 -c:a pcm_s16le follow.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x192:r=25:d=2" -vf "eq=brightness=-0.08:saturation=0.85" -c:v libx264 -threads 2 color.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x192:r=25:d=2" -c:v libx264 -threads 2 ref.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=400x240:r=1:d=1,geq=lum='random(1)*220+16':cb=128:cr=128,boxblur=1:1,loop=loop=2699:size=1:start=0,setpts=N,rotate=0.012*sin(n/5),crop=w=320:h=192:x='16+40*n/2700+4*mod(n,2)':y='22+4*mod(n,2)',settb=1/60,setpts=N" -frames:v 2700 -r 60 -c:v libx264 -threads 2 -preset ultrafast -crf 9 shake.mov
