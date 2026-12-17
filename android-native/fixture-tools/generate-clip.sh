#!/usr/bin/env bash
set -euo pipefail
out="${1:-app/src/main/res/raw/nextup_fixture.mp4}"
fonts="${FIXTURE_FONT_DIR:-/usr/share/fonts/truetype/dejavu}"
mkdir -p "$(dirname "$out")"
ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i "color=c=0x201b31:s=640x360:r=30:d=45" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=45" \
  -vf "drawgrid=w=80:h=60:t=1:c=0x7d6ca8@0.35,drawtext=fontfile=$fonts/DejaVuSans-Bold.ttf:text='NEXTUP  |  OFFLINE TEST':fontcolor=white:fontsize=24:x=(w-tw)/2:y=108,drawtext=fontfile=$fonts/DejaVuSansMono.ttf:text='%{pts\\:hms}':fontcolor=0xd5bfff:fontsize=44:x=(w-tw)/2:y=159" \
  -af "volume=0.07,afade=t=in:d=0.5,afade=t=out:st=44:d=1" -c:v libx264 -preset fast -crf 20 -pix_fmt yuv420p -g 30 -c:a aac -b:a 64k -movflags +faststart -shortest "$out"
