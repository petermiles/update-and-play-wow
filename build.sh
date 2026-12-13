#!/bin/zsh
# Builds "Update & Play WoW.app" into ./build
#   ./build.sh            build only
#   ./build.sh install    build and copy to ~/Applications
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Update & Play WoW.app"
BIN="UpdatePlayWoW"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling…"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/main.swift -o "$APP/Contents/MacOS/$BIN"

echo "Rendering icon…"
ICONSET=build/AppIcon.iconset; mkdir -p "$ICONSET"
"$APP/Contents/MacOS/$BIN" --icon build/icon-1024.png >/dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Update &amp; Play WoW</string>
  <key>CFBundleDisplayName</key><string>Update &amp; Play WoW</string>
  <key>CFBundleIdentifier</key><string>io.github.update-and-play-wow</string>
  <key>CFBundleExecutable</key><string>$BIN</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

codesign --force --deep -s - "$APP" >/dev/null 2>&1
echo "Built: $APP"

if [[ "${1:-}" == "install" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Update & Play WoW.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed to ~/Applications/Update & Play WoW.app"
fi
