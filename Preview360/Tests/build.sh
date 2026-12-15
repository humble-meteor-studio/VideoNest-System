#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p ../outputs
swiftc -O -enable-bare-slash-regex -module-cache-path ../outputs/cache -parse-as-library Camera.swift Frames.swift Render.swift Tests/Geometry.swift Tests/Overlap.swift -o ../outputs/Geometry
swiftc -O -enable-bare-slash-regex -module-cache-path ../outputs/cache -parse-as-library Camera.swift Frames.swift Render.swift Proxy.swift Tests/ProxyCheck.swift -o ../outputs/ProxyCheck
swiftc -O -enable-bare-slash-regex -module-cache-path ../outputs/cache -parse-as-library Camera.swift Frames.swift Audio.swift Tests/AudioCheck.swift -o ../outputs/AudioCheck
