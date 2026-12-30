#!/bin/bash
# Створює установники DiskLens у папці dist/: образ .dmg і пакет .pkg.
# Збірка універсальна: працює на Mac з Apple Silicon та з Intel.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="$(cat VERSION)"
DIST="dist"
STAGE="$(mktemp -d)"
APP="$STAGE/DiskLens.app"
rm -rf "$DIST"; mkdir -p "$DIST"

# 1. Звичайна збірка дає готовий пакет програми (іконка, Info.plist).
./build.sh >/dev/null
ditto DiskLens.app "$APP"

# 2. Замінюємо виконуваний файл на універсальний.
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target "$ARCH-apple-macos14.0" \
    Sources/*.swift -o "$STAGE/DiskLens-$ARCH" 2>/dev/null
done
lipo -create "$STAGE/DiskLens-arm64" "$STAGE/DiskLens-x86_64" -output "$APP/Contents/MacOS/DiskLens"

# 3. Підпис: постійний сертифікат, якщо є, інакше тимчасовий.
IDENTITY="$(security find-identity -v -p codesigning | awk '/^ *1\)/{print $2}')"
codesign --force -s "${IDENTITY:--}" "$APP"

# 4. Образ диска: програма і ярлик на «Програми», щоб перетягнути мишкою.
DMGROOT="$STAGE/dmg"; mkdir "$DMGROOT"
ditto "$APP" "$DMGROOT/DiskLens.app"
ln -s /Applications "$DMGROOT/Applications"
hdiutil create -volname "DiskLens" -srcfolder "$DMGROOT" -ov -format UDZO "$DIST/DiskLens-$VERSION.dmg" >/dev/null

# 5. Пакет-установник: покроковий майстер, ставить у /Applications.
PKGROOT="$STAGE/pkg"; mkdir "$PKGROOT"
ditto "$APP" "$PKGROOT/DiskLens.app"
pkgbuild --analyze --root "$PKGROOT" "$STAGE/component.plist" >/dev/null
# Без цього установник може «оновити» копію програми в іншій папці замість /Applications.
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$STAGE/component.plist"
pkgbuild --root "$PKGROOT" --component-plist "$STAGE/component.plist" --identifier local.disklens.app \
  --version "$VERSION" --install-location /Applications "$DIST/DiskLens-$VERSION.pkg" >/dev/null

rm -rf "$STAGE"
echo "Готово:"; ls -lh "$DIST" | awk 'NR>1{print "  " $9 "  " $5}'
