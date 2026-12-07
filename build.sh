#!/bin/bash
# Build SysBar.app. `./build.sh install` chép vào ~/Applications rồi mở.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/SysBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
xcrun swiftc -O main.swift -o "$APP/Contents/MacOS/SysBar"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>SysBar</string>
    <key>CFBundleIdentifier</key><string>local.sysbar</string>
    <key>CFBundleName</key><string>SysBar</string>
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
    pkill -x SysBar || true
    rm -rf ~/Applications/SysBar.app
    cp -R "$APP" ~/Applications/
    open ~/Applications/SysBar.app
    echo "Installed to ~/Applications/SysBar.app"
fi
