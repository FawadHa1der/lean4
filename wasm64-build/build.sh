#!/bin/bash
# Clean-room wasm64 (Memory64) toolchain build for this branch.
# Expected wall-clock on a 14-core M-series: ~15-30 min cold (the first emsdk 7.0.0
# build, 2026-11-17, with the toolchain image, ccache and build dir new: ~15 min; the
# v4.36.0 import on emsdk 6.0.5, 2026-11-19: ~22 min for the libraries, in a run that
# stopped before the link, and ~5 min more for steps 4b-5b, the export list, the link
# and the funclet guard), less warm. Since PATCHES 0050 no native stage0 is built here
# (about 5 of those minutes): the previous stage is native64's stage1.
# Build tree and ccache live OUTSIDE the repo (BUILD_DIR, default sibling
# <repo>-build) so the checkout stays clean.
#
# The core library (Init, Std, Lean, Lake) is compiled, and its C generated, by
# native64's stage1 of THESE sources (configure-qed64.sh STAGE1_PREV_STAGE): a stage2
# core, as upstream ships since v4.36.0. Run `native64.sh <tag> stage1` into the same
# BUILD_DIR first (import-release.sh build does); it is mounted read-only at
# /lean-native. native64's stage2 pass then compiles the same core with the same
# stage1 and must reproduce this build's lib/lean and lib/temp/*.c byte for byte.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${QED64_BUILD_DIR:-$REPO/../wasm64-lean-kernel-build}"
IMG=qed64-toolchain:lean-emscripten-7.0.3
JOBS="${JOBS:-12}"
NATIVE_DIR="$BUILD_DIR/native"
# what this build is of: written at the end only if the sources were clean at the
# start and the end, unchanged between the two commits, and the binary embeds that
# commit (a gate and a release name the commit, so a dirty build has none)
if ! git --version >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
# what the binary is built from (import-release.sh holds the same list)
SRC_PATHS=(src stage0 docker-wasm64 CMakeLists.txt CMakePresets.json wasm64-build/gen-exports.py)
clean_sources() { [ -z "$(git -C "$REPO" status --porcelain -- "${SRC_PATHS[@]}")" ]; }
START_COMMIT=""; clean_sources && START_COMMIT="$(git -C "$REPO" rev-parse HEAD)"
docker info >/dev/null 2>&1 || { echo "build.sh: Docker is not running (open -a Docker); nothing touched" >&2; exit 30; }
# The previous stage: native64's stage1 of these sources (nothing is touched before these checks). Its
# commit need not be this one: as at the end, docs or tools may be committed between the two builds, so
# the two commits' SRC_PATHS are compared (native64.sh's stage2 pass compares them so too).
[ -x "$NATIVE_DIR/stage1/bin/lean" ] \
  || { echo "build.sh: no native stage1 in $NATIVE_DIR: run QED64_BUILD_DIR=$BUILD_DIR wasm64-build/native64.sh <tag> stage1 first (the core's compiler since 0050); nothing touched" >&2; exit 1; }
NS1_COMMIT="$(tr -d ' \n\r' 2>/dev/null < "$NATIVE_DIR/STAGE1-COMMIT" || true)"
if [ -n "$START_COMMIT" ] && ! { [[ "$NS1_COMMIT" =~ ^[0-9a-f]{40}$ ]] \
     && git -C "$REPO" diff --quiet "$NS1_COMMIT" "$START_COMMIT" -- "${SRC_PATHS[@]}" 2>/dev/null; }; then
  echo "build.sh: native stage1 in $NATIVE_DIR was built from ${NS1_COMMIT:-an unrecorded commit}, whose sources (${SRC_PATHS[*]}) are not ${START_COMMIT:0:10}'s: run native64.sh <tag> stage1 at this commit; nothing touched" >&2; exit 1
fi
[ -n "$START_COMMIT" ] || echo "build.sh: note: dirty sources; the core is compiled by native stage1 ${NS1_COMMIT:-unrecorded}"
NS1_ID="$(python3 -I "$REPO/wasm64-build/core-pairing.py" toolchain-id "$NATIVE_DIR/stage1")"
# Lake keys the core build by LEAN_GITHASH (stdlib.make: the stage0 tree hash, or "" where git
# cannot run in the container), the same for every compiler of a commit, and the compiler's own
# oleans never enter a trace: a core compiled by another native stage1 (or, in a build dir from
# before 0050, by stage0) would be REPLAYED, not rebuilt
if [ -d "$BUILD_DIR/build/stage1/lib/lean" ] && [ "$(sed -n 2p "$BUILD_DIR/PREV-STAGE" 2>/dev/null)" != "$NS1_ID" ]; then
  echo "build.sh: $BUILD_DIR/build/stage1's core was compiled by $( [ -f "$BUILD_DIR/PREV-STAGE" ] && echo "another native stage1 ($(sed -n 1p "$BUILD_DIR/PREV-STAGE" | cut -c1-10))" || echo "stage0 (a build dir from before 0050)"), and Lake would replay it: use a fresh QED64_BUILD_DIR (or remove build/stage1/lib there: Lake's outputs and traces live under it); nothing touched" >&2; exit 1
fi
mkdir -p "$BUILD_DIR/build" "$BUILD_DIR/ccache" "$BUILD_DIR/em-cache"
printf '%s\n%s\n' "${NS1_COMMIT:-unrecorded}" "$NS1_ID" > "$BUILD_DIR/PREV-STAGE"
echo "=== [1/5] docker image ==="
DOCKER_BUILD_ARGS=()
if [ -n "${SSL_CERT_FILE:-}" ] && [ -r "${SSL_CERT_FILE}" ]; then
  DOCKER_BUILD_ARGS+=(--secret "id=extra_ca,src=${SSL_CERT_FILE}")
fi
docker build "${DOCKER_BUILD_ARGS[@]}" -t "$IMG" "$REPO/docker-wasm64"
DOCKER_USER_ARGS=()
if [ "$(uname -s)" = "Linux" ]; then
  DOCKER_USER_ARGS=(-u "$(id -u):$(id -g)" -e HOME=/tmp/qed64-home -e CCACHE_DIR=/ccache)
fi
if [ -n "${SSL_CERT_FILE:-}" ] && [ -r "${SSL_CERT_FILE}" ]; then
  DOCKER_USER_ARGS+=(-v "${SSL_CERT_FILE}:/etc/ssl/certs/ca-certificates.crt:ro"
    -e SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
    -e CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
    -e GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt)
fi
run() {
  docker run --rm \
    "${DOCKER_USER_ARGS[@]}" \
    -v "$REPO":/lean4 \
    -v "$BUILD_DIR/build":/build \
    -v "$BUILD_DIR/ccache":/ccache \
    -v "$BUILD_DIR/ccache":/root/.ccache \
    -v "$BUILD_DIR/em-cache":/em-cache \
    -v "$NATIVE_DIR":/lean-native:ro \
    -e EM_CACHE=/em-cache \
    -e EM_COMPILER_WRAPPER=ccache \
    -e EMCC_CORES="$JOBS" \
    -e JOBS="$JOBS" \
    "$IMG" bash -lc "mkdir -p \"\${HOME:-/tmp}\" && git config --global --add safe.directory /lean4 && $1"
}
echo "=== [2/5] configure (outer) ==="
run "/lean4/docker-wasm64/configure-qed64.sh"
echo "=== [3/5] stage1-configure (its previous stage: native64's stage1, /lean-native/stage1) ==="
run "make -C /build stage1-configure -j$JOBS"
echo "=== [4/5] stage1 libraries ==="
# the first step that rewrites the artifact (lib/lean, then bin): its old identity and gate
# stop describing it here — not before, so a failed configure keeps a good build's records
rm -f "$BUILD_DIR/GATE-PASSED" "$BUILD_DIR/BUILT-COMMIT"
run "make -C /build/stage1 libuv leanrt leanrt_initial-exec leancpp leanshell kernel library -j$JOBS"
# The stdlib compile (.lean -> lib/temp/*.c and the archives) must precede the
# table and export scan (4b): without it the generator reads the PREVIOUS
# build's C and archives.
run "make -C /build/stage1 make_stdlib -j$JOBS"
echo "=== [4b/5] the native-symbol table and the export list, from the compiled C ==="
# Patch 0039. lib/temp/lean_wasm_symtab.c: every name the IR interpreter may resolve, linked into
# `lean` (its manifest beside it), selected from the archives the link uses and cross-checked
# against the C (B1). gen-exports.py fails closed: an nm that cannot read the wasm archives stops
# the build (QED64_NM names one; default llvm-nm on PATH, else nm — Apple's is LLVM's).
# src/emscripten-exports.txt (gitignored): the JavaScript contract, src/emscripten-exports.seed.txt.
# Each is rewritten only when it changes, so the link depends on it truly (the link still runs on
# every build: the dummy libleanshared targets touch their files each time). See gen-exports.py.
STAGE1_TEMP="$BUILD_DIR/build/stage1/lib/temp"; STAGE1_LIBS="$BUILD_DIR/build/stage1/lib/lean"
# The generator runs here, on the host, and writes into lib/temp, which make created in the
# container: Docker Desktop maps the bind mount to this user; rootful Docker on Linux leaves it root's.
[ -w "$STAGE1_TEMP" ] || { echo "build.sh: $STAGE1_TEMP is not writable by $(id -un) (made in the container as another user, e.g. root under rootful Docker on Linux): the table cannot be written there. Use Docker Desktop or rootless Docker, or chown the build tree to $(id -un)" >&2; exit 1; }
python3 "$REPO/wasm64-build/gen-exports.py" "$STAGE1_TEMP" "$REPO/src" \
  --symtab "$STAGE1_TEMP/lean_wasm_symtab.c" --symtab-manifest "$STAGE1_TEMP/lean_wasm_symtab.json" \
  --archives "$STAGE1_LIBS/libInit.a" "$STAGE1_LIBS/libStd.a" "$STAGE1_LIBS/libLean.a" --nm "${QED64_NM:-auto}"
echo "=== [5/5] final lean link ==="
# the make output is kept: the link check (B3) reads it
run "make -C /build/stage1 leaninitialize lean -j$JOBS" 2>&1 | tee "$BUILD_DIR/make-lean.log"
ls -la "$BUILD_DIR/build/stage1/bin/" | grep -E "lean\.(js|wasm)"
# B3 (patch 0039): no table entry may be bound to wasm-ld's signature-mismatch stub or left
# undefined, and the link's other undefined symbols are compared with the allowlist. The symbol
# map it reads, bin/lean.js.symbols, stays in the build tree (the crash-triage map; not released).
python3 "$REPO/wasm64-build/check-link.py" "$BUILD_DIR/make-lean.log" "$BUILD_DIR/build/stage1/bin" \
  "$STAGE1_TEMP/lean_wasm_symtab.c" "$REPO/wasm64-build/link-undefined-allowlist.txt"
echo "=== [5b/5] native-EH funclet guard ==="
# Patch 0040: no catch-handler call may have become `unreachable` (open LLVM bugs #226286, #229448):
# every C++ translation unit and the EH-mode system libraries, compiled again with the rewrite off,
# must be identical. Fails the build otherwise; skips itself on a JS-EH build.
run "/lean4/wasm64-build/check-eh-funclets.sh /build/stage1 /build/eh-funclet-check" 2>&1 | tee "$BUILD_DIR/eh-funclet-check.log"
# docs or tools may be committed during a long build; the sources may not move
EMBEDDED="$(sed -n 's/^#define LEAN_GITHASH "\([0-9a-f]*\)".*/\1/p' "$BUILD_DIR/build/stage1/githash.h" 2>/dev/null || true)"
if [ -n "$START_COMMIT" ] && clean_sources && git -C "$REPO" diff --quiet "$START_COMMIT" HEAD -- "${SRC_PATHS[@]}" \
   && { [ -z "$EMBEDDED" ] || [ "$EMBEDDED" = "$START_COMMIT" ]; }; then
  # the core this binary's C came from was native stage1's (configure-qed64.sh): say so, or record nothing
  grep -q '^PREV_STAGE:[A-Z]*=/lean-native/stage1$' "$BUILD_DIR/build/stage1/CMakeCache.txt" \
    || { echo "build.sh: build/stage1 was not configured with native64's stage1 as its previous stage: no BUILT-COMMIT" >&2; exit 1; }
  echo "$START_COMMIT" > "$BUILD_DIR/BUILT-COMMIT"
  echo "BUILD COMPLETE (${START_COMMIT:0:10}) — gate it: wasm64-build/import-release.sh gate-dir $BUILD_DIR"
else
  echo "BUILD COMPLETE from a dirty or moving tree (or the binary embeds ${EMBEDDED:-?}, not ${START_COMMIT:-?}): no BUILT-COMMIT, so it cannot be gated for a release"
  echo "  (try it anyway: node --stack-size=8192 wasm64-build/js/gate.mjs --artifact $BUILD_DIR/build/stage1)"
fi
