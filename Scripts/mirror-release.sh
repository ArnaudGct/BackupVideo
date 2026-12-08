#!/usr/bin/env bash
# Mirror the stable macOS download for authenticated access when GitHub is private.
set -euo pipefail
: "${BACKUPVIDEO_PUBLISH_KEY:?Missing BackupVideo publisher credential}"
: "${REPO:?Missing GitHub repository}"
destination=https://tracker.arnaudgct.fr/api/distribution/backupvideo
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
api="repos/$REPO/releases"
if ! gh api "$api/latest" > "$temp/release.json"; then
    # A transport error must leave the last verified release available.
    gh api "$api" --paginate --slurp | jq -e 'all(.[][]; .draft or .prerelease)' >/dev/null
    curl -fsS -X DELETE -H "Authorization: Bearer $BACKUPVIDEO_PUBLISH_KEY" "$destination"
    exit
fi
version=$(jq -er 'select(.draft == false and .prerelease == false) | .tag_name |
  capture("^v?(?<v>(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*))\\z").v' "$temp/release.json")
filename=$(jq -er --arg v "$version" '
  [.assets[] | select(.state == "uploaded" and .size > 0) | .name] as $available |
  first(("BackupVideo-"+$v+"-macOS.dmg", "BackupVideo-v"+$v+".dmg") | select(. as $n | $available | index($n)))' "$temp/release.json")
digest=$(jq -er --arg name "$filename" 'first(.assets[] | select(.name == $name)) |
  .digest | select(test("^sha256:[a-f0-9]{64}\\z")) | .[7:]' "$temp/release.json")
tag=$(jq -er '.tag_name' "$temp/release.json")
gh release download "$tag" --repo "$REPO" --pattern "$filename" --dir "$temp"
echo "$digest  $temp/$filename" | sha256sum --check
curl -fsS --retry 3 -T "$temp/$filename" -H "Authorization: Bearer $BACKUPVIDEO_PUBLISH_KEY" \
    -H "X-BackupVideo-Version: $version" -H "X-BackupVideo-SHA256: $digest" "$destination"
