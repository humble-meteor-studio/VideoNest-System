#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${1:-../outputs}"
mkdir -p "$dest"
swiftc -D GYRO_PROBE -parse-as-library -O -enable-bare-slash-regex -module-cache-path "$dest/cache" Camera.swift Frames.swift Render.swift Tests/GyroCheck.swift -o "$dest/GyroCheck"
