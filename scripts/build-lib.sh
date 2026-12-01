#!/bin/bash
# Builds libchiaki (from vendor/chiaki-ng, with patches/) into build/chiaki.
set -euo pipefail
cd "$(dirname "$0")/.."
brew list protobuf miniupnpc libevent json-c opus openssl@3 pkgconf >/dev/null 2>&1 || brew install protobuf miniupnpc libevent json-c opus openssl@3 pkgconf
scripts/fetch-chiaki.sh
[ -d .venv ] || python3 -m venv .venv
.venv/bin/pip -q install protobuf grpcio-tools
export PATH="$PWD/.venv/bin:$PATH"
cmake -S vendor/chiaki-ng -B build/chiaki -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DCHIAKI_ENABLE_TESTS=OFF -DCHIAKI_ENABLE_CLI=OFF -DCHIAKI_ENABLE_GUI=OFF -DCHIAKI_ENABLE_SETSU=OFF \
  -DCHIAKI_ENABLE_STEAMDECK_NATIVE=OFF -DCHIAKI_ENABLE_SPEEX=OFF -DCHIAKI_ENABLE_FFMPEG_DECODER=OFF \
  -DCHIAKI_ENABLE_PI_DECODER=OFF -DCHIAKI_ENABLE_STEAM_SHORTCUT=OFF -DCHIAKI_ENABLE_RUDP=ON \
  -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DUSE_APPLE_IDN=OFF -DCURL_DISABLE_LDAP=ON \
  -DPython3_EXECUTABLE="$PWD/.venv/bin/python3" -DOPENSSL_ROOT_DIR=/opt/homebrew/opt/openssl@3 \
  -DOpus_INCLUDE_DIRS=/opt/homebrew/opt/opus/include -DOpus_LIBRARIES=/opt/homebrew/opt/opus/lib/libopus.dylib
cmake --build build/chiaki -j"$(sysctl -n hw.ncpu)" --target chiaki-lib
