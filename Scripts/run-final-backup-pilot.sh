#!/bin/bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage : bash Scripts/run-final-backup-pilot.sh DEMANDE.json [SUIVI.json]" >&2
    exit 64
fi

args=()
for supplied in "$@"; do
    if [[ "$supplied" = /* ]]; then args+=("$supplied"); else args+=("$PWD/$supplied"); fi
done
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
export BACKUPVIDEO_TEST_BUILD="$output"
source Tests/swift_environment.sh
"$compiler" -O -parse-as-library Models/*.swift Services/*.swift Scripts/BackupFinale.swift \
    -module-cache-path "$cache" -o "$output/backup-finale"
"$output/backup-finale" "${args[@]}"
