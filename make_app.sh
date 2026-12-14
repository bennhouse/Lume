#!/bin/bash
# Compila Lume in release e crea Lume.app (con il permesso microfono nel Info.plist).
# Uso:  ./make_app.sh        → crea ./Lume.app
#       ./make_app.sh install → crea ./Lume.app e la copia in /Applications
# Icona (proiezione granulare TouchDesigner): Selfmade Utilities/IconKit/Reeder/make-icon-lume.swift out.png
#   poi make-icns.sh out.png Resources/AppIcon.icns
set -e
cd "$(dirname "$0")"

swift build -c release

APP="Lume.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/Lume" "$APP/Contents/MacOS/Lume"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Lume</string>
    <key>CFBundleDisplayName</key><string>Lume</string>
    <key>CFBundleIdentifier</key><string>local.lume.Lume</string>
    <key>CFBundleExecutable</key><string>Lume</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDevelopmentRegion</key><string>it</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 bennhouse.</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Lume ascolta l'ingresso audio per sincronizzare i visual con la musica.</string>
</dict>
</plist>
PLIST

# Firma locale (ad-hoc): basta per usarla sul tuo Mac.
codesign --force --sign - --identifier "local.lume.Lume" "$APP"
codesign --verify --strict "$APP"

if [ "$1" = "install" ]; then
    rm -rf "/Applications/$APP"
    cp -R "$APP" "/Applications/$APP"
    echo "Installata: /Applications/$APP"
fi

echo "Fatto: $(pwd)/$APP"
