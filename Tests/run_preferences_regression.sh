#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Tests/swift_environment.sh
"$compiler" -O -parse-as-library Models/*.swift Services/*.swift Views/StudioStyle.swift Views/BackupDock.swift ViewModels/BackupViewModel.swift Tests/PreferencesRegressionTests.swift -module-cache-path "$cache" -o "$output/BackupVideoPreferencesQA"
"$output/BackupVideoPreferencesQA"
