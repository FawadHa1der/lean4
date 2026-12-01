#!/bin/sh
# QED64 native configure (PATCHES 0050): native stage0 + stage1 of these sources, run by
# wasm64-build/native64.sh <tag> stage1 in the toolchain image from its checkout of the commit
# (source /lean-src, build /lean-native). Since 0050 stage1 compiles the wasm build's core library
# and generates its C (configure-qed64.sh STAGE1_PREV_STAGE), so these options are part of what
# lean.wasm is built from: they live here, in what build.sh's SRC_PATHS cover, as configure-qed64.sh's
# do. stage1 is an ordinary linux `lean` that describes itself as the wasm target, so the oleans it
# writes are the ones the wasm64 runtime reads (native64.sh's stage2 pass gives stage2 the same
# identity, which `make stage2` would drop):
#   STAGE1_LEAN_PLATFORM_TARGET=wasm64-unknown-emscripten   same System.Platform.target
#   USE_GMP=OFF, STAGE0_USE_GMP=OFF, USE_MIMALLOC=OFF       same bignum + object layout
#   STAGE1_USE_GITHASH=OFF, CHECK_OLEAN_VERSION=OFF         olean trust is the SHA-256 manifests
#   STAGE1_LEANC_CC=emcc                                    the shipped leanc's default
set -eu
cmake -S /lean-src -B /lean-native -G 'Unix Makefiles' \
  -DCMAKE_BUILD_TYPE=Release \
  -DSTAGE1_USE_GITHASH=OFF \
  -DCHECK_OLEAN_VERSION=OFF \
  -DSTAGE1_LEAN_PLATFORM_TARGET=wasm64-unknown-emscripten \
  -DSTAGE1_LEANC_CC=/emsdk/upstream/emscripten/emcc \
  -DUSE_GMP=OFF -DSTAGE0_USE_GMP=OFF -DUSE_MIMALLOC=OFF \
  -DCMAKE_C_COMPILER=/usr/bin/gcc -DCMAKE_CXX_COMPILER=/usr/bin/g++ \
  -DSTAGE0_CMAKE_C_COMPILER=/usr/bin/gcc -DSTAGE0_CMAKE_CXX_COMPILER=/usr/bin/g++
