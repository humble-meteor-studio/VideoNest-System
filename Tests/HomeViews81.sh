#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# zsh Tests/HomeViews81.sh NEW_REPORT [VideoNest.app/Contents/Resources]
set -euo pipefail
umask 077
cd "${0:A:h:h}"
(( $# == 1 || $# == 2 )) || exit 2
report=${1:A}
resources=${2:-Brand}
[[ ! -e "$report" && -d "$resources/Home" && -f "$resources/cinema-skargard.jpg" ]] || exit 2
scratch=$(mktemp -d /tmp/vn-home81.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
contents="$scratch/HomeViews81.app/Contents"
mkdir -p "$report" "$scratch/home" "$scratch/tmp" "$scratch/profile" "$contents/MacOS" "$contents/Resources"
cp -R "$resources/Home" "$resources/cinema-skargard.jpg" "$contents/Resources/"
cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HomeViews81</string>
<key>CFBundleIdentifier</key><string>app.humblemeteor.videonest.tests.homeviews81</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST
# Compile the production UI directly. Only the time utility, not the document engine,
# is referenced by the shared theme. No decoding or file-opening actions are run.
src=Sources/VideoNest
sed -n '/^enum NLETime {$/,/^}$/p' "$src/NLEModel.swift" > "$scratch/Time.swift"
sources=("$src"/{GraphiteHome,GraphiteModel,EditSurfaceStyle}.swift "$src"/Home*81.swift(N) "$src"/Home*82.swift(N) "$src"/Home*83.swift(N)
    "$src"/StudioLanding81.swift(N) Tests/HomeViews81.swift)
shasum -a 256 "${sources[@]}" "$scratch/Time.swift" "$contents/Resources/Home/"*.jpg "$contents/Resources/cinema-skargard.jpg" > "$report/inputs.sha256"
xcrun swiftc -j 4 -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$PWD/modules" "$scratch/Time.swift" "${sources[@]}" -o "$contents/MacOS/HomeViews81"
cd "$scratch"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/profile" NSUnbufferedIO=YES
"$contents/MacOS/HomeViews81" "$report" 2>&1 | tee "$report/run.log"
grep -q '^PASS HomeViews81$' "$report/run.log"
