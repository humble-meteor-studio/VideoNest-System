#!/bin/bash
set -eu
cd "$(dirname "$0")/../../Sources/Nest360"
mkdir -p ../../outputs
swiftc -O -enable-bare-slash-regex -module-cache-path ../../outputs/cache -parse-as-library Camera.swift Frames.swift Render.swift ../../Tests/Camera/Geometry.swift ../../Tests/Camera/Overlap.swift -o ../../outputs/Geometry
swiftc -O -enable-bare-slash-regex -module-cache-path ../../outputs/cache -parse-as-library Camera.swift Frames.swift Render.swift Proxy.swift ../../Tests/Camera/ProxyCheck.swift -o ../../outputs/ProxyCheck
swiftc -O -enable-bare-slash-regex -module-cache-path ../../outputs/cache -parse-as-library Camera.swift Frames.swift Audio.swift ../../Tests/Camera/AudioCheck.swift -o ../../outputs/AudioCheck
