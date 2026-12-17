#!/bin/bash
# Compila 7unpack.app (app + extensión de Finder) sin necesidad de Xcode.
#   ./build.sh            -> compila en build/7unpack.app
#   ./build.sh install    -> además la instala en /Applications y activa la extensión de Finder
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.0.0"
BUILD_NUM="$(date +%Y%m%d%H%M)"
MIN_OS="14.0"
APP="build/7unpack.app"
EXT="$APP/Contents/PlugIns/FinderExt.appex"
ARCHS=(arm64 x86_64)
SWIFTFLAGS=(-O -swift-version 5 -parse-as-library)

rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$EXT/Contents/MacOS" build/obj

echo "▸ Icono"
if [[ ! -f Resources/AppIcon.icns ]]; then
  swift scripts/make_icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

echo "▸ App"
for a in "${ARCHS[@]}"; do
  swiftc "${SWIFTFLAGS[@]/-parse-as-library/}" -target "$a-apple-macos$MIN_OS" -module-name SevenUnpack \
    -o "build/obj/7unpack-$a" Sources/App/*.swift
done
lipo -create build/obj/7unpack-* -output "$APP/Contents/MacOS/7unpack"

echo "▸ Extensión de Finder"
for a in "${ARCHS[@]}"; do
  swiftc "${SWIFTFLAGS[@]}" -target "$a-apple-macos$MIN_OS" -module-name FinderExt -application-extension \
    -Xlinker -e -Xlinker _NSExtensionMain -framework FinderSync \
    -o "build/obj/FinderExt-$a" Sources/FinderExt/*.swift
done
lipo -create build/obj/FinderExt-* -output "$EXT/Contents/MacOS/FinderExt"

sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUM/" Resources/Info.plist > "$APP/Contents/Info.plist"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUM/" Resources/FinderExt-Info.plist > "$EXT/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▸ Firma (ad-hoc)"
SIGN_ID="${SIGN_ID:--}"
codesign --force --sign "$SIGN_ID" --options runtime --entitlements Resources/FinderExt.entitlements "$EXT"
codesign --force --sign "$SIGN_ID" --options runtime "$APP"
codesign --verify --deep --strict "$APP"
echo "✔ Compilado: $APP"

if [[ "${1:-}" == "install" ]]; then
  DEST="/Applications"
  [[ -w "$DEST" ]] || DEST="$HOME/Applications"
  echo "▸ Instalando en $DEST"
  pkill -x 7unpack 2>/dev/null || true
  pluginkit -r "$DEST/7unpack.app/Contents/PlugIns/FinderExt.appex" 2>/dev/null || true
  rm -rf "$DEST/7unpack.app"
  ditto "$APP" "$DEST/7unpack.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST/7unpack.app"
  pluginkit -a "$DEST/7unpack.app/Contents/PlugIns/FinderExt.appex"
  pluginkit -e use -i com.sevenunpack.app.FinderExt
  /System/Library/CoreServices/pbs -update 2>/dev/null || true
  killall Finder 2>/dev/null || true
  echo "✔ Instalado. Haz clic derecho sobre un .zip/.rar/.7z → 7unpack → Descomprimir"
fi
