#!/bin/bash
# Builds apple/LANPlayCore.xcframework: libchiaki (local and PSN play) + Opus + Mbed TLS + curl
# (chiaki-ng's copy, over Mbed TLS) + json-c + miniupnpc + libevent + the LANPlay bridge, for
# iPhone/iPad, the iOS Simulator, Apple TV and the tvOS Simulator (all arm64).
# Sources are downloaded once into vendor/ios-deps and checked against their published SHA-256.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
DEPS=$ROOT/vendor/ios-deps
OUT=$ROOT/build/ios
MIN_IOS=17.0
MIN_TVOS=17.0

fetch() { # url file sha256
  mkdir -p "$DEPS/downloads"
  [ -f "$DEPS/downloads/$2" ] || curl -fsSL -o "$DEPS/downloads/$2" "$1"
  echo "$3  $DEPS/downloads/$2" | shasum -a 256 -c --quiet
}
fetch https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.8/mbedtls-3.6.8.tar.bz2 mbedtls-3.6.8.tar.bz2 \
  bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b
fetch https://downloads.xiph.org/releases/opus/opus-1.6.1.tar.gz opus-1.6.1.tar.gz \
  6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
fetch https://github.com/json-c/json-c/releases/download/json-c-0.19-20260627/json-c-0.19-nodoc.tar.gz json-c-0.19-nodoc.tar.gz \
  704927172443309a8efeb162060bb215548e1286e5568514007dd2cc35a0a164
fetch https://github.com/miniupnp/miniupnp/releases/download/miniupnpc_2_3_5/miniupnpc-2.3.5.tar.gz miniupnpc-2.3.5.tar.gz \
  b9a1e57233216c5f62572de6d628e73e910f50cdb71e9c0eb89b169ce154d256
fetch https://github.com/libevent/libevent/releases/download/release-2.1.13-stable/libevent-2.1.13-stable.tar.gz libevent-2.1.13-stable.tar.gz \
  f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c
mkdir -p "$DEPS/src"
for t in json-c-0.19-nodoc:json-c-0.19 miniupnpc-2.3.5:miniupnpc-2.3.5 libevent-2.1.13-stable:libevent-2.1.13-stable; do
  [ -d "$DEPS/src/${t#*:}" ] || tar -xzf "$DEPS/downloads/${t%%:*}.tar.gz" -C "$DEPS/src"
done
[ -d "$DEPS/src/mbedtls-3.6.8" ] || tar -xjf "$DEPS/downloads/mbedtls-3.6.8.tar.bz2" -C "$DEPS/src"
[ -d "$DEPS/src/opus-1.6.1" ] || tar -xzf "$DEPS/downloads/opus-1.6.1.tar.gz" -C "$DEPS/src"

# The patched libchiaki (UDP buffer) is shared with the Mac build.
for p in patches/*.patch; do
  git -C vendor/chiaki-ng apply --check "../../$p" 2>/dev/null && git -C vendor/chiaki-ng apply "../../$p" && echo "aplicado: $p"
done

build() { # name system sysroot min
  local name=$1 system=$2 sysroot=$3 min=$4 prefix=$OUT/$1/prefix
  local common=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME="$system" -DCMAKE_OSX_SYSROOT="$sysroot"
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$min" -DCMAKE_INSTALL_PREFIX="$prefix"
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5)
  echo "== $name"
  cmake -S "$DEPS/src/opus-1.6.1" -B "$OUT/$name/opus" "${common[@]}" -DOPUS_BUILD_SHARED_LIBRARY=OFF \
    -DOPUS_BUILD_TESTING=OFF -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF >/dev/null
  cmake --build "$OUT/$name/opus" --target install >/dev/null
  cmake -S "$DEPS/src/mbedtls-3.6.8" -B "$OUT/$name/mbedtls" "${common[@]}" -DENABLE_TESTING=OFF \
    -DENABLE_PROGRAMS=OFF -DUSE_SHARED_MBEDTLS_LIBRARY=OFF -DUSE_STATIC_MBEDTLS_LIBRARY=ON \
    -DCMAKE_C_FLAGS=-DMBEDTLS_ECP_RESTARTABLE >/dev/null  # same ECDH layout libchiaki expects (mbedtls_compat.h)
  cmake --build "$OUT/$name/mbedtls" --target install >/dev/null
  # PSN play: json-c, miniupnpc, libevent, and curl with WebSocket over Mbed TLS.
  cmake -S "$DEPS/src/json-c-0.19" -B "$OUT/$name/json-c" "${common[@]}" -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
    -DBUILD_TESTING=OFF -DBUILD_APPS=OFF -DDISABLE_EXTRA_LIBS=ON >/dev/null
  cmake --build "$OUT/$name/json-c" --target install >/dev/null
  cmake -S "$DEPS/src/miniupnpc-2.3.5" -B "$OUT/$name/miniupnpc" "${common[@]}" -DUPNPC_BUILD_STATIC=ON \
    -DUPNPC_BUILD_SHARED=OFF -DUPNPC_BUILD_TESTS=OFF -DUPNPC_BUILD_SAMPLE=OFF >/dev/null
  cmake --build "$OUT/$name/miniupnpc" --target install >/dev/null
  cmake -S "$DEPS/src/libevent-2.1.13-stable" -B "$OUT/$name/libevent" "${common[@]}" -DEVENT__LIBRARY_TYPE=STATIC -DEVENT__HAVE_PIPE2= -DEVENT__HAVE_ARC4RANDOM_ADDRANDOM= -DEVENT__HAVE_ACCEPT4= \
    -DEVENT__DISABLE_OPENSSL=ON -DEVENT__DISABLE_MBEDTLS=ON -DEVENT__DISABLE_TESTS=ON -DEVENT__DISABLE_SAMPLES=ON \
    -DEVENT__DISABLE_BENCHMARK=ON -DEVENT__DISABLE_REGRESS=ON >/dev/null
  cmake --build "$OUT/$name/libevent" --target install >/dev/null
  cmake -S vendor/chiaki-ng/third-party/curl -B "$OUT/$name/curl" "${common[@]}" -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_STATIC_LIBS=ON -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF \
    -DENABLE_CURL_MANUAL=OFF -DCURL_USE_OPENSSL=OFF -DCURL_USE_MBEDTLS=ON -DMBEDTLS_INCLUDE_DIR="$prefix/include" \
    -DMBEDTLS_LIBRARY="$prefix/lib/libmbedtls.a" -DMBEDX509_LIBRARY="$prefix/lib/libmbedx509.a" \
    -DMBEDCRYPTO_LIBRARY="$prefix/lib/libmbedcrypto.a" -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DUSE_NGHTTP2=OFF \
    -DUSE_LIBIDN2=OFF -DUSE_APPLE_IDN=OFF -DCURL_DISABLE_LDAP=ON -DCURL_ZLIB=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF \
    -DCURL_DISABLE_WEBSOCKETS=OFF -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none >/dev/null
  cmake --build "$OUT/$name/curl" --target install >/dev/null
  cmake -S apple/core -B "$OUT/$name/core" "${common[@]}" -DDEPS="$prefix" >/dev/null
  cmake --build "$OUT/$name/core" -j"$(sysctl -n hw.ncpu)"
  libtool -static -o "$OUT/$name/libLANPlayCore.a" "$OUT/$name/core/liblanplaycore.a" \
    "$prefix/lib/libopus.a" "$prefix/lib/libmbedcrypto.a" "$prefix/lib/libmbedx509.a" "$prefix/lib/libmbedtls.a" \
    "$prefix/lib/libcurl.a" "$prefix/lib/libjson-c.a" "$prefix/lib/libminiupnpc.a" \
    "$prefix/lib/libevent_core.a" "$prefix/lib/libevent_extra.a" 2>/dev/null
}

build ios iOS iphoneos $MIN_IOS
build ios-sim iOS iphonesimulator $MIN_IOS
build tvos tvOS appletvos $MIN_TVOS
build tvos-sim tvOS appletvsimulator $MIN_TVOS

# Headers: just the bridge, as the CChiaki module (the same name the Mac app imports).
HDR=$OUT/headers
rm -rf "$HDR" && mkdir -p "$HDR"
cp Sources/CChiaki/include/lanplay_bridge.h "$HDR/"
printf 'module CChiaki {\n  header "lanplay_bridge.h"\n  export *\n}\n' > "$HDR/module.modulemap"

rm -rf apple/LANPlayCore.xcframework
xcodebuild -create-xcframework \
  -library "$OUT/ios/libLANPlayCore.a" -headers "$HDR" \
  -library "$OUT/ios-sim/libLANPlayCore.a" -headers "$HDR" \
  -library "$OUT/tvos/libLANPlayCore.a" -headers "$HDR" \
  -library "$OUT/tvos-sim/libLANPlayCore.a" -headers "$HDR" \
  -output apple/LANPlayCore.xcframework
# curl over Mbed TLS cannot read Apple's trust store: the app carries the root certificates this
# Mac trusts (taken from the system keychain) and hands their path to the bridge.
security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain > apple/Resources/cacert.pem
echo "Pronto: apple/LANPlayCore.xcframework"
