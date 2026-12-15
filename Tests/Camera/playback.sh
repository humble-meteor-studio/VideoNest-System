#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../Sources/Nest360"
mkdir -p "$(dirname "$1")"
swiftc -parse-as-library -O -swift-version 6 -module-cache-path "$(dirname "$1")/cache" *.swift ../VideoNest/Camera/*.swift ../../Tests/Camera/Playback.swift -o "$1"
