#!/usr/bin/env bash
# Builds "Spotify Island.app" into ./build.
#   ./scripts/build-app.sh            build only
#   ./scripts/build-app.sh --install  build, copy to ~/Applications and launch
#
# Signing: macOS remembers the Automation ("control Spotify") permission per signature.
# If you have an "Apple Development" certificate (free: Xcode > Settings > Accounts >
# Manage Certificates > + > Apple Development), it is used automatically, so the permission
# survives updates. Otherwise the app is signed ad-hoc and macOS asks again after each rebuild.
# To pick a specific identity: SIGN_IDENTITY="<name or SHA-1>" ./scripts/build-app.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Spotify Island"
EXECUTABLE="SpotifyIsland"
APP="$ROOT/build/$APP_NAME.app"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  # SHA-1 of the first valid Apple Development identity, if any.
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"Apple Development/ { print $2; exit }' || true)"
fi
if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
  SIGN_NOTE="signed with $SIGN_IDENTITY (Automation permission will persist across updates)"
else
  SIGN_IDENTITY="-"
  SIGN_NOTE="signed ad-hoc (no Apple Development certificate found; macOS will ask to control Spotify again)"
fi

cd "$ROOT"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
echo "Built: $APP"
echo "Signing: $SIGN_NOTE"

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
  pkill -x "$EXECUTABLE" 2>/dev/null || true
  rm -rf "$DEST/$APP_NAME.app"
  cp -R "$APP" "$DEST/"
  open "$DEST/$APP_NAME.app"
  echo "Installed and launched: $DEST/$APP_NAME.app"
fi
