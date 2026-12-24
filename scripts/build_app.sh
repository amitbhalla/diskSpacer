#!/bin/bash
# Builds dist/diskSpacer.app. With "install" it also replaces /Applications/diskSpacer.app.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build -c release --product diskSpacer
swift build -c release --product dscli
OUT="${OUT:-dist}"   # OUT=.build/stage builds elsewhere, so a running copy is left alone
APP="$OUT/diskSpacer.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT/diskSpacer.iconset"
cp .build/release/diskSpacer "$APP/Contents/MacOS/"
swift scripts/make_icon.swift "$OUT/diskSpacer.iconset"
iconutil -c icns "$OUT/diskSpacer.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.diskspacer</string>
<key>CFBundleName</key><string>diskSpacer</string>
<key>CFBundleDisplayName</key><string>diskSpacer</string>
<key>CFBundleExecutable</key><string>diskSpacer</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>diskSpacer measures the files on your Desktop.</string>
<key>NSDocumentsFolderUsageDescription</key><string>diskSpacer measures the files in Documents.</string>
<key>NSDownloadsFolderUsageDescription</key><string>diskSpacer measures the files in Downloads.</string>
<key>NSRemovableVolumesUsageDescription</key><string>diskSpacer measures the files on this disk.</string>
</dict></plist>
P
# A stable signature keeps the permissions you granted across rebuilds. Falls back to an ad hoc one.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')
codesign --force --options runtime -s "${ID:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
if [ "${1:-}" = install ]; then
  osascript -e 'if application "diskSpacer" is running then tell application "diskSpacer" to quit' 2>/dev/null || true
  sleep 1
  rm -rf /Applications/diskSpacer.app
  ditto "$APP" /Applications/diskSpacer.app
  echo "Installed /Applications/diskSpacer.app"
fi
