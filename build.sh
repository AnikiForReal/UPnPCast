#!/bin/bash
# build.sh — compile UPnPCast et crée dist/UPnPCast.app (binaire universel).
# Usage : ./build.sh [--quiet] [--run]
set -euo pipefail

APP_NAME="UPnPCast"
VERSION="1.0.0"
BUNDLE_ID="com.walidlahiani.upnpcast"
ROOT="$(cd "$(dirname "$0")" && pwd)"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"

QUIET=0
RUN=0
for arg in "$@"; do
  case "$arg" in
    --quiet|-q) QUIET=1 ;;
    --run) RUN=1 ;;
  esac
done

STEP=0
TOTAL=6
STEP_START=0
BUILD_START=$SECONDS

step() {
  STEP=$((STEP + 1))
  STEP_START=$SECONDS
  printf '\n[%d/%d] %s\n' "$STEP" "$TOTAL" "$1"
}
done_step() {
  printf '       ✓ %s (%ds)\n' "$1" "$((SECONDS - STEP_START))"
}
trap 'printf "\n✗ Échec à l’étape %d/%d.\n" "$STEP" "$TOTAL" >&2' ERR

step "Chaîne Swift"
if ! command -v swift >/dev/null 2>&1; then
  echo "  ✗ Swift introuvable. Installez Xcode ou les Command Line Tools :" >&2
  echo "      xcode-select --install" >&2
  exit 1
fi
done_step "$(swift --version 2>/dev/null | head -1)"

# --arch multiple passe par xcbuild, livré uniquement avec Xcode complet.
DEVDIR="$(xcode-select -p 2>/dev/null || true)"
if [[ "$DEVDIR" == *".app/Contents/Developer"* ]]; then
  step "Compilation universelle (arm64 + x86_64)"
  BUILD_ARGS=(-c release --package-path "$ROOT" --arch arm64 --arch x86_64)
else
  step "Compilation native ($(uname -m))"
  BUILD_ARGS=(-c release --package-path "$ROOT")
  echo "       ! Xcode complet absent : binaire natif seulement."
  echo "         Universel : sudo xcode-select -s /Applications/Xcode.app"
fi
if (( QUIET )); then
  swift build "${BUILD_ARGS[@]}" >/dev/null
else
  swift build "${BUILD_ARGS[@]}"
fi
BINARY="$ROOT/.build/apple/Products/Release/$APP_NAME"
[[ -x "$BINARY" ]] || BINARY="$ROOT/.build/release/$APP_NAME"
done_step "binaire produit"

step "Assemblage du .app"
rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$APP_NAME"
chmod +x "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/install.sh" "$APP/Contents/Resources/install.sh"
chmod +x "$APP/Contents/Resources/install.sh"
if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>UPnPCast recherche les téléviseurs sur votre réseau local et leur envoie la vidéo.</string>
</dict>
</plist>
PLIST
done_step "dist/UPnPCast.app"

step "Signature ad-hoc"
if codesign --force --deep --sign - "$APP" 2>/dev/null; then
  done_step "signé"
else
  echo "       ! signature ad-hoc ignorée"
fi

step "Vérification"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
echo "       lipo : $ARCHS"
if codesign --verify --deep "$APP" 2>/dev/null; then
  echo "       codesign : OK"
else
  echo "       codesign : non vérifié"
fi
done_step "vérifié"

step "Résumé"
printf '       %s — %s — %ds\n' "$APP" "$(du -sh "$APP" | cut -f1)" "$((SECONDS - BUILD_START))"

if (( RUN )); then
  open "$APP"
fi
