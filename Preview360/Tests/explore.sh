#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${1:-../outputs}"
mkdir -p "$dest"
common=(-parse-as-library -O -enable-bare-slash-regex -module-cache-path "$dest/cache" Camera.swift Frames.swift)
swiftc "${common[@]}" Audio.swift Moves.swift Proxy.swift Group.swift Resume.swift Samples.swift Player.swift Views.swift Render.swift Review.swift ReviewKeys.swift TakeWatch.swift Tests/TourCheck.swift -o "$dest/TourCheck"
swiftc "${common[@]}" Samples.swift Tests/SampleCheck.swift -o "$dest/SampleCheck"
swiftc "${common[@]}" Render.swift Tests/ProjectionCheck.swift -o "$dest/ProjectionCheck"
swiftc "${common[@]}" Proxy.swift Group.swift Resume.swift Tests/ResumeCheck.swift -o "$dest/ResumeCheck"
swiftc "${common[@]}" Render.swift Tests/PlanetCheck.swift -o "$dest/PlanetCheck"
for check in ViewsCheck ExportCheck; do
  swiftc "${common[@]}" Audio.swift Moves.swift Proxy.swift Group.swift Resume.swift Samples.swift Player.swift Views.swift Render.swift Review.swift ReviewKeys.swift TakeWatch.swift Export.swift "Tests/$check.swift" -o "$dest/$check"
done
