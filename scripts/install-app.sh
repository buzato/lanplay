#!/bin/bash
# Builds LANPlay and installs it as /Applications/LANPlay.app (closing the running copy), so the
# app always lives at one path: macOS then finds its icon for notifications, widgets and the Dock.
# Also forgets the registrations of old test builds (dist/…), which left notifications without an icon.
set -euo pipefail
cd "$(dirname "$0")/.."
LS=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# The copy published last (scripts/publish-mac.sh), so it has a real build number and keeps
# updating itself; else a build with the current number.
BUILD=dist/install/LANPlay.app
rm -rf dist/install && mkdir -p dist/install
if [ -d dist/mac-release/LANPlay.app ]; then
  cp -R dist/mac-release/LANPlay.app "$BUILD"
else
  LANPLAY_VERSION=$(cat VERSION) LANPLAY_BUILD=$(cat BUILDNUMBER) scripts/make-app.sh "$BUILD"
fi

osascript -e 'tell application id "dev.buzato.lanplay" to quit' 2>/dev/null || true
sleep 1
rm -rf /Applications/LANPlay.app
cp -R "$BUILD" /Applications/LANPlay.app
rm -rf dist/install

# Old copies under this repository (most already deleted) stop counting as LANPlay.
"$LS" -dump 2>/dev/null | sed -n "s|^path: *\($PWD/[^ ]*LANPlay\.app\) (0x.*|\1|p" | sort -u | while read -r p; do
  "$LS" -u "$p" 2>/dev/null || true
done
"$LS" -f /Applications/LANPlay.app
open /Applications/LANPlay.app
echo "Instalado: /Applications/LANPlay.app"
