#!/bin/bash
# Run with bash install.sh. The standalone download builds the verified v1.0.0 source.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

die() { printf 'ReelSync: %s\n' "$*" >&2; exit 1; }
[[ $# -eq 0 ]] || die "Run bash install.sh without arguments."
[[ $(uname -s) == Darwin ]] || die "ReelSync Studio requires macOS."
[[ $EUID != 0 ]] || die "Run this script as your normal user. It will ask for administrator access if needed."
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 14 )) || die "ReelSync Studio requires macOS 14 or later."
arch=$(uname -m)
case "$arch" in
    arm64|x86_64) ;;
    *) die "Unsupported processor: $arch" ;;
esac
if [[ $(sysctl -n sysctl.proc_translated 2>/dev/null || true) == 1 ]]; then
    die "Open Terminal without Rosetta and run the installer again."
fi

# Never overwrite an existing application or build in the user's Downloads directory.
app="$HOME/Applications/ReelSync Studio.app"
if [[ -e "$app" || -L "$app" ]]; then
    [[ -d "$app" && ! -L "$app" ]] &&
        [[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null) == local.reelsync.studio ]] &&
        codesign --verify --strict "$app" 2>/dev/null ||
        die "The destination is already in use. Move the existing item aside and try again."
    installed=1
else
    installed=0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/reelsync.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
download() {
    local url=$1 file=$2 digest=$3
    curl --fail --silent --show-error --location --retry 2 --connect-timeout 15 --max-time 180 \
        --proto '=https' --proto-redir '=https' \
        --output "$file" "$url"
    printf '%s  %s\n' "$digest" "$file" | shasum -a 256 -c - ||
        die "The download failed verification. No unverified package was run."
}

has_swift() {
    xcode-select -p >/dev/null 2>&1 && xcrun --find swiftc >/dev/null 2>&1
}
if ! has_swift; then
    echo "Approve Apple's Command Line Tools installation in the macOS dialog."
    xcode-select --install || die "Finish installing Apple's Command Line Tools, then run this script again."
    for ((i=0; i<180; i++)); do
        if has_swift; then break; fi
        sleep 5
    done
    has_swift || die "Finish installing Apple's Command Line Tools, then run this script again."
fi

# Use the same executable search order as build.sh and Media.swift.
has_media_tools() {
    local dir suffix encoders
    for dir in /opt/homebrew/bin /usr/local/bin /opt/local/bin; do
        for suffix in "" 7; do
            if [[ -x "$dir/ffmpeg$suffix" && -x "$dir/ffprobe$suffix" ]]; then
                encoders=$("$dir/ffmpeg$suffix" -hide_banner -encoders) || die "The existing FFmpeg installation failed."
                [[ $encoders == *libx264* ]] || die "$dir/ffmpeg$suffix lacks libx264. Update that installation before retrying."
                "$dir/ffprobe$suffix" -version >/dev/null || die "The existing FFprobe installation failed."
                return 0
            fi
        done
    done
    return 1
}

install_macports() {
    local pkg hash
    if [[ ! -x /opt/local/bin/port ]]; then
        case "$major" in
            14) pkg=14-Sonoma; hash=6e6e8a96f051035b34bf5e4c48f889370056f6139f05029dbc20bedfd1b65c4a ;;
            15) pkg=15-Sequoia; hash=87b2e87ed7adc4aca947b42eb7ff991614cc0edfccb486237f2bbc75f28aae63 ;;
            26) pkg=26-Tahoe; hash=588f14ccd3c6199559a070a80e6cddd6871721a08cc434775bf54378fd667910 ;;
            *) die "No verified MacPorts package is available for macOS $major." ;;
        esac
        echo "Installing MacPorts. macOS may request your administrator password."
        download "https://github.com/macports/macports-base/releases/download/v2.12.7/MacPorts-2.12.7-$pkg.pkg" \
            "$tmp/MacPorts.pkg" "$hash"
        sudo /usr/sbin/installer -pkg "$tmp/MacPorts.pkg" -target /
    fi
    sudo /opt/local/bin/port -N install ffmpeg7
}

if ! has_media_tools; then
    echo "Installing FFmpeg and FFprobe..."
    if [[ -x /opt/local/bin/port || $arch == x86_64 || $major == 14 ]]; then
        install_macports
    else
        if [[ ! -x /opt/homebrew/bin/brew ]]; then
            echo "Installing Homebrew. Follow its prompts in Terminal."
            download "https://raw.githubusercontent.com/Homebrew/install/1df8e3f87f3a84ebc3ec2ebde1e17fcd44909b68/install.sh" \
                "$tmp/homebrew.sh" 1a3e980f037257256f665a6dd3a67091d6f760e62459ea73c1bbd2e454c6530b
            /bin/bash "$tmp/homebrew.sh"
        fi
        /opt/homebrew/bin/brew install ffmpeg
    fi
    has_media_tools || die "FFmpeg and FFprobe were not found after installation."
fi

if [[ $installed == 1 ]]; then
    echo "ReelSync Studio is already installed. Opening it."
    open "$app"
    exit 0
fi

echo "Building ReelSync Studio..."
source_dir=$(cd "$(dirname "$0")" && pwd -P)
if [[ -f "$source_dir/build.sh" && -f "$source_dir/Info.plist" && -f "$source_dir/Interface.swift" ]]; then
    mkdir "$tmp/source"
    cp "$source_dir"/{build.sh,Info.plist,Analysis.swift,Editing.swift,Interface.swift,LocalFiles.swift,Media.swift,Planner.swift,Project.swift,ShotPicker.swift,Studio.swift,TimelineView.swift} "$tmp/source/"
    mkdir "$tmp/source/Resources"
    cp "$source_dir/Resources/ReelSync.icns" "$tmp/source/Resources/"
else
    download "https://github.com/akpahari03/reelsync-studio/archive/refs/tags/v1.0.0.zip" \
        "$tmp/source.zip" d2ebd1d057296d791aa395761e2354f887273094a821f3b9a73687103f1a0177
    unzip -q "$tmp/source.zip" -d "$tmp"
    mv "$tmp/reelsync-studio-1.0.0" "$tmp/source"
fi
/bin/bash "$tmp/source/build.sh"
built="$tmp/source/build/ReelSync Studio.app"
mkdir -p "$HOME/Applications"
# Reserve the destination atomically so two installs cannot overwrite one another.
mkdir "$app" || die "The app already exists at $app."
if ! ditto "$built" "$app" || ! codesign --verify --strict "$app"; then
    rm -rf "$app"
    die "The app could not be installed. Check available disk space and try again."
fi
echo "Installed $app"
open "$app"
