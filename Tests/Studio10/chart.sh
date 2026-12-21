set -eu
ff=$1
src="color=c=0x808080:s=320x192:r=25:d=1,drawbox=x=64:y=0:w=64:h=192:c=0xc68768:t=fill,drawbox=x=128:y=0:w=64:h=192:c=0x775241:t=fill,drawbox=x=192:y=0:w=64:h=192:c=0xe0e0e0:t=fill,drawbox=x=256:y=0:w=64:h=192:c=0xf5f5f5:t=fill"
"$ff" -nostdin -loglevel error -n -f lavfi -i "$src" -c:v libx264 -crf 5 ref.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "$src,eq=brightness=-0.03:saturation=0.90" -c:v libx264 -crf 5 color.mov
zsh run.sh chart "$2" color
