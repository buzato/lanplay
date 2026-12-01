# libchiaki for iOS and tvOS (local play only): one static library with the LANPlay bridge.
cmake_minimum_required(VERSION 3.20)
project(lanplay_core C)

set(CHIAKI ${CMAKE_CURRENT_SOURCE_DIR}/../../vendor/chiaki-ng)
set(TP ${CHIAKI}/third-party)
set(DEPS "" CACHE PATH "Prefix with Opus and Mbed TLS for this platform")

file(GLOB CHIAKI_SOURCES ${CHIAKI}/lib/src/*.c)
list(FILTER CHIAKI_SOURCES EXCLUDE REGEX "/(aia_openssl|ffmpegdecoder|pidecoder)\\.c$")
set(REMOTE_SOURCES ${CHIAKI}/lib/src/remote/holepunch.c ${CHIAKI}/lib/src/remote/rudp.c
  ${CHIAKI}/lib/src/remote/rudpsendbuffer.c)
# Every curl handle libchiaki opens gets the app's CA bundle (see lp_curl_easy_init in bridge.c).
set_source_files_properties(${REMOTE_SOURCES} ${CHIAKI}/lib/src/aia.c PROPERTIES
  COMPILE_OPTIONS "-include;${CMAKE_CURRENT_SOURCE_DIR}/curl_ca_shim.h")

add_library(lanplaycore STATIC
  ${CHIAKI_SOURCES}
  ${CMAKE_CURRENT_SOURCE_DIR}/generated/takion.pb.c
  ${REMOTE_SOURCES}
  ${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/CChiaki/bridge.c
  ${TP}/nanopb/pb_common.c ${TP}/nanopb/pb_decode.c ${TP}/nanopb/pb_encode.c
  ${TP}/jerasure/src/cauchy.c ${TP}/jerasure/src/galois.c ${TP}/jerasure/src/jerasure.c
  ${TP}/jerasure/src/liberation.c ${TP}/jerasure/src/reed_sol.c
  ${TP}/gf-complete/src/gf.c ${TP}/gf-complete/src/gf_cpu.c ${TP}/gf-complete/src/gf_general.c
  ${TP}/gf-complete/src/gf_method.c ${TP}/gf-complete/src/gf_rand.c ${TP}/gf-complete/src/gf_w4.c
  ${TP}/gf-complete/src/gf_w8.c ${TP}/gf-complete/src/gf_w16.c ${TP}/gf-complete/src/gf_w32.c
  ${TP}/gf-complete/src/gf_w64.c ${TP}/gf-complete/src/gf_w128.c ${TP}/gf-complete/src/gf_wgen.c)

target_include_directories(lanplaycore PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/generated          # config.h (as chiaki/config.h) and takion.pb.h
  ${CMAKE_CURRENT_SOURCE_DIR}/generated/include
  ${CHIAKI}/lib/include ${CHIAKI}/lib/src
  ${CMAKE_CURRENT_SOURCE_DIR}/../../Sources/CChiaki/include
  ${TP}/nanopb ${TP}/jerasure/include ${TP}/gf-complete/include
  ${DEPS}/include ${DEPS}/include/opus)

target_compile_definitions(lanplaycore PRIVATE CHIAKI_LIB_ENABLE_MBEDTLS LP_NO_UDPSTAT LP_CURL_CA CURL_STATICLIB)
target_compile_options(lanplaycore PRIVATE -w -include ${CMAKE_CURRENT_SOURCE_DIR}/mbedtls_compat.h)
