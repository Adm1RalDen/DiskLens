#!/bin/bash
# Збирає DiskLens.app поруч із цим скриптом.
set -euo pipefail
cd "$(dirname "$0")"
# Номер версії: з файлу VERSION або зі змінної середовища (для перевірки оновлень).
VERSION="${VERSION:-$(cat VERSION)}"
APP="DiskLens.app"
TMP="$(mktemp -d)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Sources/*.swift -o "$APP/Contents/MacOS/DiskLens"

# Іконка: готовий AppIcon.icns лежить у репозиторії (перемалювати — ./make-icon.sh).
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DiskLens</string>
  <key>CFBundleDisplayName</key><string>DiskLens</string>
  <key>CFBundleIdentifier</key><string>local.disklens.app</string>
  <key>CFBundleExecutable</key><string>DiskLens</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>DiskLens просить Finder спорожнити Кошик або перемістити в нього програму.</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
</dict>
</plist>
EOF

# Постійний сертифікат (якщо є) зберігає дозволи macOS між збірками; інакше тимчасовий підпис.
IDENTITY="$(security find-identity -v -p codesigning | awk '/^ *1\)/{print $2}')"
codesign --force -s "${IDENTITY:--}" "$APP"
rm -rf "$TMP"
echo "Готово: $(pwd)/$APP"
