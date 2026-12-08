#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/tmp}/BackupVideo-debug.XXXXXXXX")
bash Scripts/build_app.sh "$work" debug
echo "$work/BackupVideo.app"
if [[ "${1:-}" != --no-open ]]; then open "$work/BackupVideo.app"; fi
