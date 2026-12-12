#!/bin/sh
# Builds ShellDock.app (release, ad-hoc signed) and installs it into /Applications.
set -eu
cd "$(dirname "$0")"
swift build -c release
APP="build/ShellDock.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/ShellDock "$APP/Contents/MacOS/ShellDock"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>ShellDock</string>
  <key>CFBundleIdentifier</key><string>io.github.syarifat.shelldock</string>
  <key>CFBundleExecutable</key><string>ShellDock</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force -s - "$APP"
# Install into /Applications (replaces the previous copy).
rm -rf "/Applications/ShellDock.app"
ditto "$APP" "/Applications/ShellDock.app"
echo "OK: /Applications/ShellDock.app"
