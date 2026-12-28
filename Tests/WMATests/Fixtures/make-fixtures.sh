#!/bin/sh
# Rebuilds the test sounds with FFmpeg. The tests do not need FFmpeg.
set -eu
cd "$(dirname "$0")"
encode() {
  ffmpeg -v error -y -f lavfi -i "$1" -ar 44100 -c:a wmav2 -b:a "$2" -fflags +bitexact -flags:a +bitexact "$3.wma"
}
encode 'aevalsrc=0.2*sin(440*2*PI*t)|0.3*sin(710*2*PI*t):s=44100:d=0.5' 128k stereo
encode 'aevalsrc=0.3*sin(440*2*PI*t):s=44100:d=1' 96k immediate
encode 'aevalsrc=0.3*sin(440*2*PI*t)*gte(t\,0.2):s=44100:d=1' 96k delayed
encode 'aevalsrc=0.3*sin(440*2*PI*(t-2048/44100))*gte(n\,2048):s=44100:d=0.5' 96k one-block-delay
encode 'anullsrc=r=44100:cl=mono:d=0.03' 96k silent
ffmpeg -v error -y -f lavfi -i 'aevalsrc=0.3*sin(440*2*PI*t):s=22050:d=0.1' -c:a wmav2 -b:a 32k rate22050.wma
ffmpeg -v error -y -f lavfi -i 'aevalsrc=0.3*sin(440*2*PI*t):s=44100:d=0.1' -c:a wmav1 -b:a 96k version1.wma
ffmpeg -v error -y -i stereo.wma -f lavfi -i color=black:s=16x16:r=5:d=0.5 -map 0:a -map 1:v -c:a copy -c:v wmv2 -fflags +bitexact -flags:v +bitexact -f asf with-video.wmv
ffmpeg -v error -y -i stereo.wma -map 0:a -map 0:a -c copy -fflags +bitexact two-streams.wma
ffmpeg -v error -i stereo.wma -c copy -fflags +bitexact -f asf pipe:1 > piped.wma
ffmpeg -v error -y -i stereo.wma -f s16le stereo.ffmpeg.s16le
