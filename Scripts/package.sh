#!/bin/bash
set -eu
binary=${1:?Pass the path to the built rb-sync executable}
app=".build/RB Sync.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
python3 Scripts/icons.py "" "$app/Contents/Resources/AppIcon.icns"
cp "$binary" "$app/Contents/MacOS/RBSync"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>RB Sync launch request</string>
<key>CFBundleTypeExtensions</key><array><string>rbsync</string></array>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
</dict></array>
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

for deck in RB T3 T4; do
    helper=".build/RB Sync – $deck.app/Contents"
    mkdir -p "$helper/MacOS" "$helper/Resources"
    cp "$binary" "$helper/MacOS/RBSyncLauncher"
    echo "$deck" > "$helper/Resources/Launch.rbsync"
    python3 Scripts/icons.py "$deck" "$helper/Resources/AppIcon.icns"
    suffix=$(echo "$deck" | tr '[:upper:]' '[:lower:]')
    cat > "$helper/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RB Sync – $deck</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>RBSyncLauncher</string>
<key>CFBundleIdentifier</key><string>org.rbsync.launcher.$suffix</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
    codesign --force --sign - "${helper%/Contents}"
    codesign --verify "${helper%/Contents}"
done
