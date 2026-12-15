#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../Sources/Nest360"
dest="${1:-../../outputs}"
mkdir -p "$dest"
common=(-parse-as-library -O -swift-version 6 -module-cache-path "$dest/cache" Camera.swift Frames.swift)
swiftc "${common[@]}" ../VideoNest/Camera/Samples.swift ../../Tests/Camera/SampleCheck.swift -o "$dest/SampleCheck"
swiftc "${common[@]}" Render.swift ../../Tests/Camera/ProjectionCheck.swift -o "$dest/ProjectionCheck"
swiftc "${common[@]}" Proxy.swift Group.swift ../VideoNest/Camera/Resume.swift ../../Tests/Camera/{PreviewFixture,ResumeCheck}.swift -o "$dest/ResumeCheck"
swiftc "${common[@]}" Render.swift ../../Tests/Camera/PlanetCheck.swift -o "$dest/PlanetCheck"
for check in ViewsCheck TourCheck ExportCheck; do
  swiftc -parse-as-library -O -swift-version 6 -module-cache-path "$dest/cache" *.swift ../VideoNest/Camera/*.swift "../../Tests/Camera/$check.swift" -o "$dest/$check"
done
