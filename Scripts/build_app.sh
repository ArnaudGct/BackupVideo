#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$1
mode=$2
app="$work/BackupVideo.app"
identifier=com.arnaudgct.BackupVideo
if [[ "$mode" == debug ]]; then
    identifier=com.arnaudgct.BackupVideo.development
fi
[[ ! -e "$app" ]] || exit 1
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
if [[ -z "${DEVELOPER_DIR:-}" ]] && ! xcrun --find swiftc >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
export SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
version=$(cat VERSION)
revision=$(git rev-parse HEAD)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
architectures=(arm64 x86_64)
flags=(-O)
if [[ "$mode" == "debug" ]]; then
    architectures=("$(uname -m)")
    flags=(-Onone -g)
fi
cache="${BACKUPVIDEO_MODULE_CACHE:-$work/cache}"
mkdir -p "$cache"
bins=()
for arch in "${architectures[@]}"; do
    binary="$work/BackupVideo-$arch"
    xcrun swiftc "${flags[@]}" -parse-as-library -module-name BackupVideo -swift-version 5 \
        -module-cache-path "$cache" -sdk "$SDKROOT" -target "$arch-apple-macosx14.0" \
        Models/*.swift Services/*.swift ViewModels/*.swift Views/*.swift BackupVideoApp.swift -o "$binary"
    bins+=("$binary")
done
xcrun lipo -create "${bins[@]}" -output "$app/Contents/MacOS/BackupVideo"
cp AppIcon.icns Resources/BackupVideoMark.svg Resources/Outfit.ttf Resources/Outfit-OFL.txt "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
for pair in "CFBundleDevelopmentRegion=fr" "CFBundleIdentifier=$identifier" "CFBundleExecutable=BackupVideo" \
    "CFBundleIconFile=AppIcon.icns" "CFBundleName=BackupVideo" "CFBundlePackageType=APPL" \
    "CFBundleShortVersionString=$version" "CFBundleVersion=$version" "LSMinimumSystemVersion=14.0" \
    "BackupVideoRevision=$revision" "BackupVideoSDK=$(xcrun --sdk macosx --show-sdk-version)" \
    "BackupVideoBuildMode=$mode"; do
    plutil -insert "${pair%%=*}" -string "${pair#*=}" "$plist"
done
if [[ "$mode" == public ]]; then
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict --all-architectures "$app"
