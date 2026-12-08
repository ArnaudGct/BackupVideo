#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root=$(pwd)
if [[ -z "${DEVELOPER_DIR:-}" ]] && ! xcrun --find swiftc >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
version=$(cat VERSION)
case "${1:-}" in
    --local) mode=local; suffix=interne.zip ;;
    --stable-local) mode=stable-local; suffix=macOS.dmg ;;
    "$version"|--public) mode=public; suffix=macOS.dmg ;;
    *) echo "Usage : ./release.sh --local, --stable-local ou --public" >&2; exit 2 ;;
esac
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then
    echo "La livraison exige une révision Git propre." >&2
    exit 1
fi
if [[ "$mode" == public ]]; then
    : "${DEVELOPER_ID_APPLICATION:?Identité Developer ID Application requise}"
    : "${NOTARY_PROFILE:?Profil notarytool requis}"
fi
if [[ "$mode" != local ]]; then
    git tag --points-at HEAD | grep -Fx "v$version" >/dev/null || { echo "Tag v$version requis." >&2; exit 1; }
fi
release_dir="${BACKUPVIDEO_OUTPUT:-$root/Releases}"
mkdir -p "$release_dir"
name="BackupVideo-$version-$suffix"
[[ ! -e "$release_dir/$name" ]] || { echo "Version déjà présente." >&2; exit 1; }
work=$(mktemp -d "$release_dir/.fabrication.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
bash Scripts/build_app.sh "$work" "$mode"
app="$work/BackupVideo.app"
if [[ "$mode" != local ]]; then
    mkdir "$work/image"
    mv "$app" "$work/image/"
    ln -s /Applications "$work/image/Applications"
    hdiutil create -volname "BackupVideo $version" -srcfolder "$work/image" -format UDZO "$work/$name"
    if [[ "$mode" == public ]]; then
        codesign --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$work/$name"
        xcrun notarytool submit "$work/$name" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$work/$name"
        xcrun stapler validate "$work/$name"
    fi
    hdiutil verify "$work/$name"
    mkdir "$work/mounted"
    hdiutil attach -readonly -nobrowse -mountpoint "$work/mounted" "$work/$name"
    trap 'hdiutil detach "$work/mounted" >/dev/null && rm -rf "$work"' EXIT
    codesign --verify --strict --all-architectures "$work/mounted/BackupVideo.app"
    for arch in arm64 x86_64; do
        xcrun lipo -verify_arch "$arch" "$work/mounted/BackupVideo.app/Contents/MacOS/BackupVideo"
    done
    if [[ "$mode" == public ]]; then
        spctl --assess --type execute "$work/mounted/BackupVideo.app"
    fi
    hdiutil detach "$work/mounted"
    trap 'rm -rf "$work"' EXIT
else
    ditto -c -k --keepParent "$app" "$work/$name"
    mkdir "$work/extracted"
    ditto -x -k "$work/$name" "$work/extracted"
    codesign --verify --all-architectures --strict "$work/extracted/BackupVideo.app"
    for arch in arm64 x86_64; do
        xcrun lipo -verify_arch "$arch" "$work/extracted/BackupVideo.app/Contents/MacOS/BackupVideo"
    done
fi
ln "$work/$name" "$release_dir/$name"
(cd "$release_dir" && shasum -a 256 "$name")
