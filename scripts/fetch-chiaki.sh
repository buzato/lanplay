#!/bin/bash
# Fetches chiaki-ng at the exact commit LANPlay is built and tested with into vendor/chiaki-ng and
# applies patches/. Used by build-lib.sh (Mac/iPhone/Apple TV) and by LANPlay for Windows.
set -euo pipefail
cd "$(dirname "$0")/.."
# The published builds use exactly this commit (AGPL: it is part of their source).
CHIAKI_COMMIT=43728af2e639fecb8a7af1cd68c29820a40de973
if [ ! -d vendor/chiaki-ng ]; then
  git init -q vendor/chiaki-ng
  git -C vendor/chiaki-ng remote add origin https://github.com/streetpea/chiaki-ng.git
  git -C vendor/chiaki-ng fetch -q --depth 1 origin "$CHIAKI_COMMIT"
  git -C vendor/chiaki-ng checkout -q FETCH_HEAD
  git -C vendor/chiaki-ng submodule update -q --init --recursive --depth 1
fi
[ "$(git -C vendor/chiaki-ng rev-parse HEAD)" = "$CHIAKI_COMMIT" ] \
  || { echo "vendor/chiaki-ng não está em $CHIAKI_COMMIT: apague a pasta e rode de novo"; exit 1; }
for p in patches/*.patch; do
  git -C vendor/chiaki-ng apply --check "../../$p" 2>/dev/null && git -C vendor/chiaki-ng apply "../../$p" && echo "aplicado: $p"
done
exit 0
