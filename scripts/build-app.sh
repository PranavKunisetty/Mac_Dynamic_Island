#!/usr/bin/env bash
# Builds "Spotify Island.app" into ./build.
#   ./scripts/build-app.sh            build only
#   ./scripts/build-app.sh --install  build, copy to ~/Applications and launch
#
# Signing: ad-hoc by default. macOS remembers the Automation ("control Spotify") permission
# per signature, so with ad-hoc signing every rebuild asks again. To avoid that, sign with a
# stable identity, e.g.  SIGN_IDENTITY="Apple Development: you@example.com" ./scripts/build-app.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Spotify Island"
EXECUTABLE="SpotifyIsland"
APP="$ROOT/build/$APP_NAME.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

cd "$ROOT"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
echo "Built: $APP"

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
  pkill -x "$EXECUTABLE" 2>/dev/null || true
  rm -rf "$DEST/$APP_NAME.app"
  cp -R "$APP" "$DEST/"
  open "$DEST/$APP_NAME.app"
  echo "Installed and launched: $DEST/$APP_NAME.app"
fi
