#!/bin/bash
# Builds LANPlay.app with Xcode (icon, Shortcuts actions, widgets) into dist/.
# Usage: scripts/make-app.sh [output path]   (another path lets you build while the app is open)
#
# Signing: with a local, untracked .signing file (SIGN_IDENTITY=…, TEAM_ID=…) the app is signed
# with that Apple Development certificate, so its signature stays the same between builds and
# the Keychain asks for the PSN tokens only once. Without it the app is signed ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f build/chiaki/lib/libchiaki.a ] || scripts/build-lib.sh
# The team from .signing goes into the project, so Xcode itself can sign (and register capabilities).
export LANPLAY_TEAM="$(sed -n 's/^TEAM_ID=//p' .signing 2>/dev/null || true)"
(cd apple && xcodegen generate >/dev/null)

APP="${1:-dist/LANPlay.app}"
SIGN=(CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual)
if [ -f .signing ]; then
  SIGN=(CODE_SIGN_IDENTITY="$(sed -n 's/^SIGN_IDENTITY=//p' .signing)" DEVELOPMENT_TEAM="$(sed -n 's/^TEAM_ID=//p' .signing)")
fi
# Version and build number for auto-update (scripts/publish-mac.sh sets them).
if [ -n "${LANPLAY_VERSION:-}" ]; then SIGN+=(MARKETING_VERSION="$LANPLAY_VERSION"); fi
if [ -n "${LANPLAY_BUILD:-}" ]; then SIGN+=(CURRENT_PROJECT_VERSION="$LANPLAY_BUILD"); fi

LOG=apple/build/xcodebuild-mac.log
mkdir -p apple/build
if ! xcodebuild -project apple/LANPlay.xcodeproj -scheme LANPlay-macOS -configuration Release \
     -derivedDataPath apple/build/dd "${SIGN[@]}" build >"$LOG" 2>&1; then
  grep -E "error:" "$LOG" | grep -v "exit code 0" | head -20
  echo "Falhou; log completo em $LOG"
  exit 1
fi

rm -rf "$APP"
mkdir -p "$(dirname "$APP")"
cp -R apple/build/dd/Build/Products/Release/LANPlay.app "$APP"
echo "Pronto: $APP"
