#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../Sources/Nest360"
src="$1"
out="$2"
mkdir -p "$(dirname "$out")"
swiftc -parse-as-library -O -enable-bare-slash-regex -module-cache-path "$(dirname "$out")/cache" "$src"/Camera.swift "$src"/Frames.swift ../../Tests/Camera/Latency.swift -o "$out"
