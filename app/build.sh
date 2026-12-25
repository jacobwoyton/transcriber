#!/bin/zsh
# Builds Transcriber.app and installs it to ~/Applications.
set -euo pipefail
ROOT="${0:A:h:h}"
APP="$ROOT/build/Transcriber.app"
ICONS="$ROOT/build/AppIcon.iconset"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ICONS"
swift "$ROOT/app/icon.swift" "$ICONS"
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/AppIcon.icns"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
  "$ROOT/app/Transcriber.swift" -o "$APP/Contents/MacOS/Transcriber"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.transcriber</string>
<key>CFBundleName</key><string>Transcriber</string>
<key>CFBundleExecutable</key><string>Transcriber</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>de</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>ToolDirectory</key><string>$ROOT</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Audio or video</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.audiovisual-content</string></array>
</dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
mkdir -p "$HOME/Applications"
ditto "$APP" "$HOME/Applications/Transcriber.app"
echo "Installed: $HOME/Applications/Transcriber.app"
