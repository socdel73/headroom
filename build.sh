#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# ./build.sh            compila a dist/Headroom.app
# ./build.sh --install  compila i substitueix /Applications/Headroom.app
# ./build.sh --dmg      crea dist/Headroom.dmg, amb signatura anònima
MODE="${1:-}"
case "$MODE" in ""|--install|--dmg) ;; *) echo "Opció desconeguda: $MODE" >&2; exit 1 ;; esac
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
A="$W/Headroom.app"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$W/icon.iconset"
swiftc icon.swift -o "$W/icon" && "$W/icon" "$W/icon.iconset"
iconutil -c icns "$W/icon.iconset" -o "$A/Contents/Resources/Headroom.icns"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" main.swift ui.swift explorer.swift -o "$W/$arch"
done
lipo -create "$W/arm64" "$W/x86_64" -output "$A/Contents/MacOS/Headroom"
cat > "$A/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Headroom</string>
<key>CFBundleIconFile</key><string>Headroom</string>
<key>CFBundleIdentifier</key><string>studio.local.headroom</string>
<key>CFBundleName</key><string>Headroom</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.3.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSAppleEventsUsageDescription</key><string>Headroom demana al Finder que buidi la Paperera.</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
find "$A" -name '._*' -delete
xattr -cr "$A"
# El certificat personal només es fa servir en instal·lar: conté dades del titular.
ID=-
if [ "$MODE" = --install ]; then
  FOUND=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/{print $2; exit}')
  ID="${FOUND:--}"
fi
codesign --force --sign "$ID" "$A"
codesign --verify --strict "$A"
"$A/Contents/MacOS/Headroom" --test

case "$MODE" in
--install)
  rm -rf /Applications/Headroom.app
  ditto "$A" /Applications/Headroom.app
  echo "Instal·lada a /Applications/Headroom.app" ;;
--dmg)
  D="$W/dmg"; mkdir -p "$D" dist
  ditto "$A" "$D/Headroom.app"
  ln -s /Applications "$D/Applications"
cat > "$D/Llegeix-me.txt" <<'T'
HEADROOM: INSTAL·LACIÓ

Cal macOS 14 o posterior (Apple Silicon o Intel).

1. Arrossega Headroom a Applications i obre-la des d'allà.
2. Si macOS la bloqueja, ves a Configuració del Sistema > Privadesa i
   seguretat i prem «Obre igualment».
3. A Headroom, prem «Obre la configuració…», activa l'accés complet
   al disc i torna a obrir l'app.

El que s'esborra amb Headroom no es pot recuperar.
T
  hdiutil create -quiet -ov -volname Headroom -srcfolder "$D" -format UDZO dist/Headroom.dmg
  echo "Creat dist/Headroom.dmg" ;;
*)
  mkdir -p dist; rm -rf dist/Headroom.app
  ditto "$A" dist/Headroom.app
  echo "Compilada a dist/Headroom.app" ;;
esac
