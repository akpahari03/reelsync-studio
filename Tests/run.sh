#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d "${TMPDIR:-/tmp}/reelsync.XXXXXXXX")
trap 'rm -rf "$root"' EXIT

for ffmpeg in /opt/homebrew/bin/ffmpeg /usr/local/bin/ffmpeg /opt/local/bin/ffmpeg /opt/local/bin/ffmpeg7; do
    if [[ -x "$ffmpeg" && -x "${ffmpeg%ffmpeg*}ffprobe${ffmpeg##*ffmpeg}" ]]; then break; fi
done
"$ffmpeg" -loglevel error -f lavfi -i "testsrc2=s=320x180:r=30:d=0.4" \
    -c:v libx264 -pix_fmt yuv420p "$root/short.mp4"
"$ffmpeg" -version | sed -n '1p'
# Six solid-color shots, 15 frames each. The tone is a test signal for audio sync.
"$ffmpeg" -loglevel error -f lavfi -i 'color=black:s=320x180:r=30:d=3' \
    -f lavfi -i 'sine=frequency=440:sample_rate=48000:duration=3' \
    -vf "drawbox=color=white:t=fill:enable='lt(mod(n,30),15)'" \
    -c:v libx264 -pix_fmt yuv420p -c:a aac "$root/reference.mp4"
for i in 1 2 3 4; do
    "$ffmpeg" -loglevel error -f lavfi -i "testsrc2=s=320x180:r=30:d=4" \
        -vf "hue=h=$((i*60))+10*t" -c:v libx264 -pix_fmt yuv420p "$root/source $i.mp4"
done
xcrun swiftc -module-cache-path "$PWD/build/cache" -target "$(uname -m)-apple-macos14.0" \
    -warnings-as-errors -O Media.swift Analysis.swift Editing.swift Planner.swift LocalFiles.swift Project.swift Tests/Smoke.swift -o "$root/smoke"
"$root/smoke" "$root"
