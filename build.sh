#!/bin/sh
# Compila TV Remote.app (barra dei menu) e la installa in ~/Applications.
set -eu
cd "$(dirname "$0")"
APP="$HOME/Applications/TV Remote.app"
# Si compila fuori da Documents (iCloud): gli attributi estesi che aggiunge
# bloccano codesign.
B=$(mktemp -d)
trap 'rm -rf "$B"' EXIT
mkdir -p "$B/TV Remote.app/Contents/MacOS"
swiftc -O -swift-version 5 -o "$B/TV Remote.app/Contents/MacOS/TVRemote" SamsungRemote.swift 2>&1 | grep -v "^$" || true
test -x "$B/TV Remote.app/Contents/MacOS/TVRemote"
cat > "$B/TV Remote.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>TVRemote</string>
<key>CFBundleIdentifier</key><string>io.github.lorenzocanalelc.tvremote</string>
<key>CFBundleName</key><string>TV Remote</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSLocalNetworkUsageDescription</key><string>Invia i tasti del telecomando alla TV Samsung sulla rete locale.</string>
</dict></plist>
PLIST
codesign -s - --force "$B/TV Remote.app"
mkdir -p "$HOME/Applications"
rm -rf "$APP" && cp -R "$B/TV Remote.app" "$APP"
echo "installata: $APP"
