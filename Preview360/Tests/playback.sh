#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$(dirname "$1")"
swiftc -parse-as-library -O -enable-bare-slash-regex -module-cache-path "$(dirname "$1")/cache" Audio.swift Camera.swift Frames.swift Render.swift Proxy.swift Group.swift Moves.swift Review.swift ReviewKeys.swift TakeWatch.swift Resume.swift Samples.swift Player.swift Views.swift Tests/Playback.swift -o "$1"
