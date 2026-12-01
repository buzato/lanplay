#!/bin/bash
# Publishes LANPlay for the Mac; installed copies update themselves
# (Sources/LANPlay/Model/AppUpdater.swift), the same way LANPlay for Windows does.
# When the GitHub repository ($LANPLAY_GITHUB_REPO, buzato/lanplay) is public, the zip and the
# manifest go to a GitHub release "mac-b<n>"; otherwise the zip goes to R2. The manifest always
# goes to R2 too, where older builds look.
#   scripts/publish-mac.sh "what changed"
# Builds with the next number from BUILDNUMBER and the version in VERSION, zips the signed app,
# writes mac/latest.json, signs it with ~/.config/lanplay/update-signing-key.pem (never in git),
# checks the signature, then uploads the zip, the signature and the manifest (manifest last).
set -euo pipefail
cd "$(dirname "$0")/.."
NOTES="${1:-}"
KEY=~/.config/lanplay/update-signing-key.pem
PUB=../lanplay-windows/src/update-public-key.pem
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl
BUCKET=lanplay-updates
REPO=${LANPLAY_GITHUB_REPO:-buzato/lanplay}
GITHUB=0
[ "$(gh repo view "$REPO" --json visibility -q .visibility 2>/dev/null || true)" = PUBLIC ] && GITHUB=1
[ -f "$KEY" ] || { echo "Falta a chave de assinatura em $KEY"; exit 1; }

VERSION=$(cat VERSION)
BUILD=$(( $(cat BUILDNUMBER) + 1 ))
echo "Publicando LANPlay para Mac $VERSION (build $BUILD)"
OUT=dist/mac-release
rm -rf "$OUT" && mkdir -p "$OUT"
LANPLAY_VERSION=$VERSION LANPLAY_BUILD=$BUILD scripts/make-app.sh "$OUT/LANPlay.app"
got=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$OUT/LANPlay.app/Contents/Info.plist")
[ "$got" = "$BUILD" ] || { echo "O app saiu com o build $got, não $BUILD"; exit 1; }
codesign --verify --deep --strict "$OUT/LANPlay.app"

ditto -c -k --keepParent "$OUT/LANPlay.app" "$OUT/LANPlay.zip"
SHA=$(shasum -a 256 "$OUT/LANPlay.zip" | cut -d' ' -f1)
SIZE=$(stat -f %z "$OUT/LANPlay.zip")
URL="builds/$BUILD/LANPlay.zip"
[ $GITHUB = 1 ] && URL="https://github.com/$REPO/releases/download/mac-b$BUILD/LANPlay.zip"
python3 - "$VERSION" "$BUILD" "$NOTES" "$URL" "$SHA" "$SIZE" > "$OUT/latest.json" <<'PY'
import json, sys
v, b, notes, url, sha, size = sys.argv[1:]
print(json.dumps({"version": v, "build": int(b), "notes": notes, "url": url, "sha256": sha, "size": int(size)}, ensure_ascii=False))
PY
"$OPENSSL" dgst -sha256 -sign "$KEY" -out "$OUT/latest.sig" "$OUT/latest.json"
"$OPENSSL" dgst -sha256 -verify "$PUB" -signature "$OUT/latest.sig" "$OUT/latest.json" >/dev/null

put() { cf r2 objects put "$1" --bucket-name "$BUCKET" --content-type "$3" --file "$2" >/dev/null; }
if [ $GITHUB = 1 ]; then
  # One call: the assets go to a draft that is published at the end, so "latest" never points at
  # a release without its manifest.
  gh release create "mac-b$BUILD" --repo "$REPO" --target "$(git rev-parse HEAD)" --title "LANPlay para Mac $VERSION (build $BUILD)" \
    --notes "${NOTES:-Atualização.}" "$OUT/LANPlay.zip" "$OUT/latest.json" "$OUT/latest.sig" >/dev/null
  echo "$BUILD" > BUILDNUMBER # the tag now exists: never try this number again
else
  put "mac/builds/$BUILD/LANPlay.zip" "$OUT/LANPlay.zip" application/zip
fi
put mac/latest.sig "$OUT/latest.sig" application/octet-stream
put mac/latest.json "$OUT/latest.json" application/json
echo "$BUILD" > BUILDNUMBER
echo "Publicado: $VERSION (build $BUILD). O app pronto para instalar ficou em $OUT/LANPlay.app"
