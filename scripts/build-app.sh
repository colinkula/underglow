#!/usr/bin/env bash
# Builds and signs .build/Underglow.app. With --install, also puts it in ~/Applications and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/env.sh
DIR="$HOME/Library/Application Support/Underglow/signing"
[ -f "$DIR/signing.keychain-db" ] || { echo "Run scripts/setup-signing.sh first."; exit 1; }

swift build -c release --product Underglow
APP=.build/Underglow.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Underglow" "$APP/Contents/MacOS/"
cp Packaging/Info.plist "$APP/Contents/"
echo "macOS will ask to use \"Underglow signing\". Enter your Mac password and click Allow (not Always Allow)."
trap 'security lock-keychain "$DIR/signing.keychain-db"' EXIT
PASS="$(security find-generic-password -a underglow -s "Underglow signing" -w)"
security unlock-keychain -p "$PASS" "$DIR/signing.keychain-db"
unset PASS
HASH="$(security find-certificate -c 'Underglow Local Signing' -Z "$DIR/signing.keychain-db" | awk '/SHA-1/{print $NF}')"
codesign --force --options runtime --timestamp=none --keychain "$DIR/signing.keychain-db" --sign "$HASH" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  DEST="$HOME/Applications/Underglow.app"
  if pgrep -qf "$DEST/Contents/MacOS/Underglow"; then
    pkill -f "$DEST/Contents/MacOS/Underglow" || true
    for _ in $(seq 20); do pgrep -qf "$DEST/Contents/MacOS/Underglow" || break; sleep 0.1; done
  fi
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  open "$DEST"
  echo "Installed and opened $DEST"
fi
