#!/bin/bash
set -eu
swift build --product BirdDemo
bin=$(swift build --show-bin-path)
app=Build/RenBird.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/BirdDemo" "$app/Contents/MacOS/"
ditto "$bin/RenBird_RenBird.bundle" "$app/Contents/Resources/RenBird_RenBird.bundle"
cat > "$app/Contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.ren.BirdDemo</string>
<key>CFBundleName</key><string>RenBird</string>
<key>CFBundleExecutable</key><string>BirdDemo</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
xattr -cr "$app"
codesign --force --sign - "$app"
open "$app"
