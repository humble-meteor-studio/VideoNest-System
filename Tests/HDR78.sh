#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && ! -e "$1" && -d "$2" && -x "$3" ]] || exit 2
out=${1:A}
core=${2:A}
ff=${3:A}
src=${0:A:h}/HDR78.swift
mkdir -p "$out"/{home,tmp,profile}
cd "$out"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$src" -o probe
export HOME=$out/home CFFIXED_USER_HOME=$out/home TMPDIR=$out/tmp/ VIDEONEST_REGRESSION_DIR=$out/profile DYLD_LIBRARY_PATH=$core
"$ff" -loglevel error -f lavfi -i "nullsrc=s=320x180:r=25:d=1,format=yuv420p10le,geq=lum='if(lt(X,80),230,if(lt(X,160),570,if(lt(X,240),765,903)))+N':cb='if(gt(Y,60),470,512)':cr='if(gt(Y,60),552,512)'" -color_primaries bt2020 -colorspace bt2020nc -color_trc arib-std-b67 -c:v libx265 -preset ultrafast -x265-params crf=8:log-level=error:pools=1:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc -tag:v hvc1 hlg.mov
./probe
python3 - "$ff" <<'PY'
from array import array
import subprocess,sys
def frames(file,format):
    command=[sys.argv[1],'-i',file]
    info=subprocess.run(command,capture_output=True,text=True).stderr
    video=next(line for line in info.splitlines() if 'Video:' in line)
    print(video)
    if file.endswith('.mov'):
        assert 'Main 10' in video and 'yuv420p10le' in video and 'bt2020nc/bt2020/arib-std-b67' in video
    if file.endswith('.mp4'):
        assert 'h264' in video and 'bt709' in video and 'yuv420p(' in video
    data=subprocess.check_output(command+['-loglevel','error','-pix_fmt',format,'-f','rawvideo','-'])
    return array('H' if format.endswith('10le') else 'B',data)
source=frames('hlg.mov','yuv420p10le')
result=frames('graded.mov','yuv420p10le')
def bars(data,k):
    return [data[86400*k+320*75+x] for x in (40,120,200,280)]
def chroma(data,k):
    return [data[86400*k+57600+i*14400+160*73+60] for i in (0,1)]
assert len(result)==20*86400
error=max(abs(a-b) for i in range(10) for f in (bars,chroma) for a,b in zip(f(source,12+i),f(result,i)))
print("First clip, reference and output",bars(source,12),bars(result,0),chroma(source,12),chroma(result,0),"max sampled error",error)
assert error <= 7 and bars(result,0)[3] > 900 and bars(result,0)[2] > 750
print("Second clip, reference and -1 EV",bars(source,1),bars(result,10))
assert all(a>b+30 for a,b in zip(bars(source,1),bars(result,10)))
sdr=frames('sdr.mp4','yuv420p')
assert len(sdr)==20*86400
preview=frames('monitor.png','rgb24')
brightness=[preview[(320*75+x)*3] for x in (40,120,200,280)]
print("SDR monitor",brightness)
assert all(a<b for a,b in zip(brightness,brightness[1:]))
print("PASS independent decoder, transfer, primaries, matrix, near-white detail, cut, grade, monitor and Rec.709")
PY
