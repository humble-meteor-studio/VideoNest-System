set -eu
ff=$1
"$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=320x192:r=25:d=2,geq=lum='if(between(X,21+5*N,53+5*N)*between(Y,67,99),230,if(between(X,266-5*N,298-5*N)*between(Y,75,107),145,40))':cb=128:cr=128" -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" -c:v libx264 -preset ultrafast -crf 9 -c:a pcm_s16le follow.mov
zsh run.sh legacy "$2"
zsh run.sh check "$3" flow
"$ff" -nostdin -loglevel error -n -i flow2.mov -vf 'trim=start_frame=20:end_frame=32,crop=160:96:80:48,tile=4x3' -frames:v 1 crossing.png
"$ff" -nostdin -loglevel error -n -i flow2.mov -vn -ac 1 -ar 48000 -f f32le - |wc -c
