#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${1:-../outputs}"
mkdir -p "$dest"
common=(-parse-as-library -O -enable-bare-slash-regex -module-cache-path "$dest/cache" Camera.swift Frames.swift Proxy.swift Group.swift)
swiftc "${common[@]}" Tests/GroupCheck.swift -o "$dest/GroupCheck"
swiftc "${common[@]}" -D MOVE_TEST Moves.swift Tests/MoveCheck.swift -o "$dest/MoveCheck"
for check in Workflow ReviewCheck; do
  swiftc "${common[@]}" Audio.swift Moves.swift Resume.swift Samples.swift Player.swift Views.swift Render.swift Review.swift ReviewKeys.swift TakeWatch.swift "Tests/$check.swift" -o "$dest/$check"
done
