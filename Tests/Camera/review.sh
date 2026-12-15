#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../Sources/Nest360"
dest="${1:-../../outputs}"
mkdir -p "$dest"
common=(-parse-as-library -O -swift-version 6 -module-cache-path "$dest/cache" Camera.swift Frames.swift Proxy.swift Group.swift)
swiftc "${common[@]}" ../../Tests/Camera/GroupCheck.swift -o "$dest/GroupCheck"
swiftc "${common[@]}" -D MOVE_TEST Moves.swift ../../Tests/Camera/MoveCheck.swift -o "$dest/MoveCheck"
for check in Workflow ReviewCheck; do
  swiftc -parse-as-library -O -swift-version 6 -module-cache-path "$dest/cache" *.swift ../VideoNest/Camera/*.swift "../../Tests/Camera/$check.swift" -o "$dest/$check"
done
