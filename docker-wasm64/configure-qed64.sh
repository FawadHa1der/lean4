#!/bin/sh
# QED64 clean-room configure: the spike's configure.sh (in git at eaf94493ba) except
#  * EMSCRIPTEN_MAXIMUM_MEMORY=17179869184 (16 GiB) — the certified runtime's
#    declared maximum; an embedder may import any memory whose maximum is <=
#    this, so 16 GiB keeps every worker configuration type-compatible;
#  * CHECK_OLEAN_VERSION=OFF — this build embeds its real githash while the
#    certified profile packs carry the original producer's; the patch series
#    changes no serialization, and artifact trust lives in the SHA-256
#    manifest layer, so the strict-equality githash gate must stay off;
#  * STAGE1_PREV_STAGE=/lean-native/stage1 (PATCHES 0050) — the core library
#    (Init, Std, Lean, Lake) is compiled, and its C generated, by native64's
#    stage1 of the same sources (wasm64-build/native64.sh <tag> stage1; build.sh
#    mounts it read-only at /lean-native), not by stage0: a stage2 core, which
#    upstream ships since v4.36.0 (lean4 6216cc198b, #15637). No stage0 is built
#    here. STAGE0_CMAKE_EXECUTABLE_SUFFIX stays: the top-level CMakeLists passes
#    it to stage1 as PREV_STAGE_CMAKE_EXECUTABLE_SUFFIX, and Emscripten's own
#    suffix (.js) would name /lean-native/stage1/bin/lean.js.
set -eu
[ -x /lean-native/stage1/bin/lean ] || {
  echo "configure-qed64: /lean-native/stage1/bin/lean is missing: mount native64's stage1 there (wasm64-build/build.sh does)" >&2
  exit 1
}
cmake /lean4 --preset release -B /build \
  -DCMAKE_C_COMPILER_WORKS=1 \
  -DCMAKE_TOOLCHAIN_FILE=/emsdk/upstream/emscripten/cmake/Modules/Platform/Emscripten.cmake \
  -DCMAKE_C_FLAGS=-m64 \
  -DCMAKE_CXX_FLAGS=-m64 \
  -DCMAKE_AR=/emsdk/upstream/emscripten/emar \
  -DSTAGE1_PREV_STAGE=/lean-native/stage1 \
  -DSTAGE0_CMAKE_EXECUTABLE_SUFFIX= \
  -DUSE_GMP=OFF \
  -DMMAP=OFF \
  -DUSE_MIMALLOC=OFF \
  -DCHECK_OLEAN_VERSION=OFF \
  -DLEAN_INSTALL_SUFFIX=-linux_wasm64 \
  -DSTAGE1_LEAN_PLATFORM_TARGET=wasm64-unknown-emscripten \
  -DEMSCRIPTEN_INITIAL_MEMORY=134217728 \
  -DEMSCRIPTEN_MAXIMUM_MEMORY=17179869184
