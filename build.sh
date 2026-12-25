#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ "$(uname -s)" != Darwin ]]; then
    echo "ReelSync Studio requires macOS." >&2
    exit 1
fi
arch=$(uname -m)
case "$arch" in
    arm64|x86_64) ;;
    *) echo "Unsupported processor: $arch" >&2; exit 1 ;;
esac
if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Install Apple's command line tools with xcode-select --install." >&2
    exit 1
fi

ffmpeg=""
for directory in /opt/homebrew/bin /usr/local/bin /opt/local/bin; do
    for suffix in "" 7; do
        if [[ -x "$directory/ffmpeg$suffix" && -x "$directory/ffprobe$suffix" ]]; then
            ffmpeg="$directory/ffmpeg$suffix"
            ffprobe="$directory/ffprobe$suffix"
            break 2
        fi
    done
done
if [[ -z "$ffmpeg" ]]; then
    echo "FFmpeg and FFprobe are required. See the installation steps in README.md." >&2
    exit 1
fi
encoders=$("$ffmpeg" -hide_banner -encoders)
if [[ "$encoders" != *libx264* ]]; then
    echo "This FFmpeg lacks libx264, required for software encoding. See README.md." >&2
    exit 1
fi
"$ffprobe" -version >/dev/null
echo "Building for $arch using $ffmpeg"
xcrun swiftc --version
"$ffmpeg" -version | sed -n '1p'

if [[ -L build || -L build/cache ]]; then
    echo "Choose a build directory without symbolic links." >&2
    exit 1
fi
mkdir -p build
staging=$(mktemp -d "$PWD/build/.staging.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/ReelSync Studio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp Resources/ReelSync.icns "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist"
xcrun swiftc -module-cache-path "$PWD/build/cache" -target "$arch-apple-macos14.0" \
    -O -warnings-as-errors ./*.swift -o "$app/Contents/MacOS/ReelSync"
codesign --sign - "$app"
codesign --verify --strict "$app"
target="$PWD/build/ReelSync Studio.app"
if [[ -L "$target" || ( -e "$target" && ! -f "$target/Contents/MacOS/ReelSync" ) ]]; then
    echo "The output path is already in use: $target" >&2
    exit 1
fi
if [[ -d "$target" ]]; then
    if ! codesign --verify --strict "$target" || [[ "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" != local.reelsync.studio.v2 ]]; then
        echo "Move the existing app out of the build directory before rebuilding." >&2
        exit 1
    fi
    mv "$target" "$staging/previous.app"
fi
if ! mv "$app" "$target"; then
    if [[ -d "$staging/previous.app" ]]; then
        trap - EXIT
        mv "$staging/previous.app" "$target"
    fi
    exit 1
fi
echo "Built $target"
