#!/bin/bash
# Builds the iPhone/iPad and Apple TV apps.
#   scripts/build-ios-app.sh           for the simulators (no signing needed)
#   scripts/build-ios-app.sh device    for real devices, signed with the team in .signing
#                                      (TEAM_ID=…); install with:
#                                      xcrun devicectl device install app --device <name or id> <app>
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d apple/LANPlayCore.xcframework ] || scripts/build-ios-core.sh
# The team from .signing goes into the project, so Xcode itself can sign (and register capabilities).
export LANPLAY_TEAM="$(sed -n 's/^TEAM_ID=//p' .signing 2>/dev/null || true)"
(cd apple && xcodegen generate >/dev/null)

if [ "${1:-}" = device ]; then
  TEAM="$(sed -n 's/^TEAM_ID=//p' .signing 2>/dev/null || true)"
  [ -n "$TEAM" ] || { echo "Falta TEAM_ID no arquivo .signing"; exit 1; }
  for target in "LANPlay-iOS iOS iphoneos" "LANPlay-tvOS tvOS appletvos"; do
    set -- $target
    LOG=apple/build/xcodebuild-$1-device.log
    mkdir -p apple/build
    run() { xcodebuild -project apple/LANPlay.xcodeproj -scheme "$1" -configuration Release -destination "generic/platform=$2" \
         -derivedDataPath apple/build/dd -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic "${@:3}" build >"$LOG" 2>&1; }
    if ! run "$1" "$2"; then
      if grep -q "application-groups" "$LOG"; then
        # The App Group (widget data) has to be enabled once in Xcode: target LANPlay-iOS → Signing &
        # Capabilities → + App Groups → group.dev.buzato.lanplay. Until then, sign without it.
        echo "Aviso: App Group ainda não ligado na conta; assinando sem ele (o widget fica sem dados)."
        run "$1" "$2" CODE_SIGN_ENTITLEMENTS= || { grep -E "error:" "$LOG" | head -10; echo "Falhou: $1 (log em $LOG)"; continue; }
      else
        grep -E "error:" "$LOG" | grep -v "exit code 0" | head -10
        echo "Falhou: $1 (log em $LOG)"
        continue
      fi
    fi
    echo "Pronto: apple/build/dd/Build/Products/Release-$3/LANPlay.app"
  done
  exit 0
fi

for target in "LANPlay-iOS iphonesimulator iOS" "LANPlay-tvOS appletvsimulator tvOS"; do
  set -- $target
  xcodebuild -project apple/LANPlay.xcodeproj -scheme "$1" -sdk "$2" -destination "generic/platform=$3 Simulator" \
    -derivedDataPath apple/build/dd CODE_SIGNING_ALLOWED=NO build -quiet
  echo "Pronto: $1"
done
echo "Apps em apple/build/dd/Build/Products/Debug-iphonesimulator e Debug-appletvsimulator"
