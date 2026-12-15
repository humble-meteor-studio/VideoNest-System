#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="$1"
[[ "$app" == *.app && ! -e "$app" && ! -L "$app" ]]
id=app.humblemeteor.videonest.preview360
if [[ "$#" == 2 && "$2" == --test ]]; then
    set -- -D PREVIEW_TEST Tests/Window.swift
    id="$id.test"
else
    set --
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -target arm64-apple-macosx27.0 -parse-as-library -O -enable-bare-slash-regex -module-cache-path "$(dirname "$app")/cache" *.swift "$@" -o "$app/Contents/MacOS/Preview360"
cp Sphere.metal "$app/Contents/Resources/"
cp ../Brand/AppIcon.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleName</key><string>VideoNest 360° Preview</string>
<key>CFBundleExecutable</key><string>Preview360</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleVersion</key><string>6</string>
<key>CFBundleShortVersionString</key><string>3.0.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
