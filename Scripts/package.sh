#!/bin/bash
set -eu
binary=${1:?Pass the path to the built rb-sync executable}
app=".build/RB Sync.app"
mkdir -p "$app/Contents/MacOS"
cp "$binary" "$app/Contents/MacOS/RBSync"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RB Sync</string>
<key>CFBundleExecutable</key><string>RBSync</string>
<key>CFBundleIdentifier</key><string>org.rbsync.desktop</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify "$app"
