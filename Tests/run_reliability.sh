#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Tests/swift_environment.sh
"$compiler" -O -parse-as-library Models/*.swift Services/*.swift Tests/ReliabilityHarness.swift Tests/EngineRegressionTests.swift Tests/ArchiveRegressionTests.swift Tests/UpdateRoutingTests.swift -module-cache-path "$cache" -o "$output/reliability-harness"
"$output/reliability-harness" "$@"
