#!/bin/bash
# Build Vitals.app. `./build.sh install` chép vào ~/Applications rồi mở.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Vitals.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/"
xcrun swiftc -O main.swift Dashboard.swift -o "$APP/Contents/MacOS/Vitals"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Vitals</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>local.vitals</string>
    <key>CFBundleName</key><string>Vitals</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
    mkdir -p ~/Applications
    pkill -x Vitals || true
    rm -rf ~/Applications/Vitals.app
    cp -R "$APP" ~/Applications/
    open ~/Applications/Vitals.app
    echo "Installed to ~/Applications/Vitals.app"
fi
