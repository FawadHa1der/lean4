#!/usr/bin/env bash
# Native 64-bit builds of the SAME kernel sources the wasm64 runtime is built from, in
# two passes around build.sh (PATCHES 0050):
#
#   wasm64-build/native64.sh <tag> stage1   # FIRST: stage0 + stage1 of HEAD's commit (clean sources).
#                                           # stage1 is the core library's compiler: build.sh's wasm
#                                           # build compiles its core with it (configure-qed64.sh
#                                           # STAGE1_PREV_STAGE), and so does the stage2 pass
#   wasm64-build/native64.sh <tag> stage2   # after build.sh: stage2, those sources' core compiled by that
#                                           # stage1. It writes every olean the browser runtime loads
#                                           # (Mathlib, games) and the release ships it as native64
# The two commits (native/STAGE1-COMMIT, the wasm build's BUILT-COMMIT) may differ only outside
# SRC_PATHS: docs or tools committed between the builds (build.sh's rule).
#
# Upstream ships stage2 since v4.36.0 (lean4 6216cc198b, #15637, "we no longer ship oleans built by
# stage0"): a core compiled by stage0, a snapshot of master, can differ from stock (v4.36.0's stage0
# has #15559 without its revert #15655, so realized constants were private-only in ~450 core modules).
# Every compiler here is an ordinary linux `lean` that describes itself as the wasm target, so the
# oleans it writes are the ones the wasm64 runtime reads:
#   LEAN_PLATFORM_TARGET=wasm64-unknown-emscripten   same System.Platform.target
#   USE_GMP=OFF, USE_MIMALLOC=OFF                    same bignum + object layout
#   USE_GITHASH=OFF, CHECK_OLEAN_VERSION=OFF         olean trust is the SHA-256 manifests
#   LEANC_CC=emcc                                    the shipped leanc's default (a native link needs LEAN_CC=gcc)
# stage1 gets them in their STAGE1_* spelling from docker-wasm64/configure-native64.sh, run from
# native-src: it configures lean.wasm's core compiler, so it sits in SRC_PATHS, as configure-qed64.sh does.
# CMake hands the STAGE1_* spelling to stage1 only, and `make stage2` would drop it (its stage2 would
# describe itself as aarch64-linux, embed a githash, default leanc to gcc). So the stage2 pass
# configures stage2 itself: the outer build's own stage2 command (stage2-prefix/tmp/stage2-cfgcmd.txt,
# its shape checked) plus these options, as the 2026-11-30 experiment did (work/stage2-core-2026-11-30).
#
# Output: <build dir>/native/stage1 and native/stage2 ({bin,lib/lean}); native/STAGE1-COMMIT (stage1
# pass); native/NATIVE-COMMIT (the wasm build's BUILT-COMMIT), native/NATIVE-STAGE ("stage2"),
# native/STAGE2-PREV (the toolchain-id of the stage1 that built native/stage2) and native/STAGE2-STAMP
# (stage2 pass; the stamp's text keys Lake's traces in mathlib-tree.sh, LEAN_GITHASH, and its mtime is
# the freshness guard's line; it is rewritten only when its text changes: the stage2 toolchain, its
# core or BUILT-COMMIT). The source is a detached git worktree at the stage1 pass's commit (<build
# dir>/native-src): CMake writes src/lakefile.toml into its source tree, and the wasm and native
# configurations must not overwrite each other's.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
USAGE="usage: native64.sh <tag> stage1|stage2"
TAG="${1:?$USAGE}"; PASS="${2:?$USAGE}"
case "$PASS" in stage1|stage2) ;; *) echo "native64: $USAGE" >&2; exit 2;; esac
BD="${QED64_BUILD_DIR:-$REPO/../wasm64-lean-kernel-build-$TAG}"
IMG=qed64-toolchain:lean-emscripten-7.0.3
JOBS="${JOBS:-10}"
V="${TAG#v}"
die() { echo "native64: $*" >&2; exit 1; }
if ! git --version >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
# what the binaries are built from (build.sh and import-release.sh hold the same list)
SRC_PATHS=(src stage0 docker-wasm64 CMakeLists.txt CMakePresets.json wasm64-build/gen-exports.py)
SRC="$BD/native-src"; OUT="$BD/native"
PAIR=(python3 -I "$REPO/wasm64-build/core-pairing.py")
IDENTITY=(-DLEAN_PLATFORM_TARGET=wasm64-unknown-emscripten -DUSE_GITHASH=OFF -DLEANC_CC=/opt/lean-emscripten/bin/emcc)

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
    -e LEAN_CC=/usr/bin/gcc \
    -e PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    -v "$SRC":/lean-src -v "$OUT":/lean-native -v "$BD/ccache-native":/ccache -v "$BD/ccache-native":/root/.ccache \
    "$IMG" bash -c "mkdir -p \"\${HOME:-/tmp}\"; export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; $1"
}

checkout() {
  if [ -d "$SRC" ]; then
    git -C "$SRC" checkout --quiet --detach "$1"
  else
    git -C "$REPO" worktree add --detach "$SRC" "$1" >/dev/null
  fi
}
# native-src holds its commit's sources and nothing else (CMake's src/lakefile.toml is gitignored)
src_clean() {
  local st
  st="$(git -C "$SRC" status --porcelain -- "${SRC_PATHS[@]}")" || die "git status in $SRC failed"
  [ -z "$st" ] || die "$SRC has local changes in ${SRC_PATHS[*]} (git -C $SRC status): reset them; they would be compiled into the core's compiler"
}

# the identity every pass checks: Lean <V> for the wasm target, no githash, 64-bit
identity() {   # $1 = stage1|stage2
  local VER GH SMOKE
  VER="$(run "/lean-native/$1/bin/lean --version")"; echo "$1: $VER"
  case "$VER" in *"version $V, wasm64-unknown-emscripten"*) ;; *) die "$1 lean is not Lean $V for the wasm64 target: $VER" ;; esac
  GH="$(run "/lean-native/$1/bin/lean --githash")"
  [ -z "$GH" ] || die "$1 lean embeds githash '$GH' (USE_GITHASH must be OFF: every olean header carries it)"
  printf '#eval System.Platform.numBits\n#eval System.Platform.target\nexample : 2 + 2 = 4 := rfl\n' > "$OUT/abi-smoke.lean"
  SMOKE="$(run "/lean-native/$1/bin/lean /lean-native/abi-smoke.lean")"; echo "$SMOKE"
  [ "$(echo "$SMOKE" | head -1)" = "64" ] || die "$1: numBits is not 64"
}

stage1_pass() {
  [ -z "$(git -C "$REPO" status --porcelain -- "${SRC_PATHS[@]}")" ] \
    || die "uncommitted changes in what the build reads (${SRC_PATHS[*]}): commit first (build.sh builds HEAD's commit with this stage1)"
  COMMIT="$(git -C "$REPO" rev-parse HEAD)"
  # Never rebuild a finished native64 of another commit in place: a tag's default build dir may hold a
  # published release's build (v4.36.0's does), and its Mathlib was compiled by that native64. (Before
  # the stage2 pass, a fix commit on an import branch rebuilds stage1 here, as it always rebuilt the wasm.)
  [ ! -f "$OUT/NATIVE-COMMIT" ] || [ "$(tr -d ' \n\r' < "$OUT/NATIVE-COMMIT")" = "$COMMIT" ] \
    || die "$OUT/NATIVE-COMMIT names $(cut -c1-10 "$OUT/NATIVE-COMMIT"), not HEAD ${COMMIT:0:10}: $BD holds a finished build of another commit; use a fresh QED64_BUILD_DIR (or remove that file, knowing its Mathlib must be rebuilt)"
  docker info >/dev/null 2>&1 || die "Docker is not running (open -a Docker)"
  # One recipe: $IMG is the image of HEAD's docker-wasm64, built here (the first step of a build since
  # 0050; build.sh builds it again, a cache hit) from sources that are COMMIT's
  DOCKER_BUILD_ARGS=()
  if [ -n "${SSL_CERT_FILE:-}" ] && [ -r "${SSL_CERT_FILE}" ]; then
    DOCKER_BUILD_ARGS+=(--secret "id=extra_ca,src=${SSL_CERT_FILE}")
  fi
  docker build "${DOCKER_BUILD_ARGS[@]}" -t "$IMG" "$REPO/docker-wasm64"
  mkdir -p "$OUT" "$BD/ccache-native"
  # a stage1 rebuild unpairs whatever the stage2 pass checked
  rm -f "$OUT/STAGE1-COMMIT" "$OUT/NATIVE-COMMIT" "$OUT/NATIVE-STAGE"
  checkout "$COMMIT"
  # native-src is what lean.wasm's core compiler is built from: a local edit there survives the checkout,
  # and the stage2 pass's premise cannot see it (that compiler compiles both cores)
  src_clean
  echo "=== native64 stage1: $COMMIT -> $OUT ==="
  echo "=== [1/3] configure (docker-wasm64/configure-native64.sh, from native-src) ==="
  run "/lean-src/docker-wasm64/configure-native64.sh"
  echo "=== [2/3] build (stage0 + stage1; stage2 is EXCLUDE_FROM_ALL) ==="
  run "make -C /lean-native -j$JOBS"
  echo "=== [3/3] identity ==="
  identity stage1
  echo "$COMMIT" > "$OUT/STAGE1-COMMIT"
  echo "NATIVE64 STAGE1 COMPLETE — $OUT/stage1 (${COMMIT:0:10}); next: build.sh, then native64.sh $TAG stage2"
}

stage2_pass() {
  [ -f "$BD/BUILT-COMMIT" ] || die "$BD/BUILT-COMMIT missing: build.sh first (its core is what stage2 must reproduce)"
  # the exported-names reference [5/5] reads, checked before any work (generated once per import, by path:
  # core-exports.py official $TAG, then reviewed with core-exports/allow.txt and committed)
  [ -f "$REPO/wasm64-build/core-exports/official-$TAG.tsv" ] \
    || die "wasm64-build/core-exports/official-$TAG.tsv missing: generate it from the official toolchain (core-exports.py official $TAG) and commit it"
  COMMIT="$(tr -d ' \n\r' < "$BD/BUILT-COMMIT")"
  local s1c s1id
  s1c="$(tr -d ' \n\r' 2>/dev/null < "$OUT/STAGE1-COMMIT" || true)"
  # stage1 is of the wasm build's sources: the two commits' SRC_PATHS are one (build.sh compares them so too)
  [[ "$s1c" =~ ^[0-9a-f]{40}$ ]] && git -C "$REPO" diff --quiet "$s1c" "$COMMIT" -- "${SRC_PATHS[@]}" 2>/dev/null \
    || die "$OUT/STAGE1-COMMIT (${s1c:-missing}) is not of ${COMMIT:0:10}'s sources (${SRC_PATHS[*]}), the wasm build's: run native64.sh $TAG stage1 and build.sh again"
  # One recipe (as import-release.sh's gate): HEAD's docker-wasm64 is the image's, and it is COMMIT's
  git -C "$REPO" diff --quiet "$COMMIT" HEAD -- docker-wasm64 \
    || die "docker-wasm64 at HEAD is not ${COMMIT:0:10}'s recipe ($IMG would not be the image it was built with): run this from a checkout of ${COMMIT:0:10}'s recipe"
  # the wasm build compiled its core with THIS stage1 (build.sh wrote its id)
  s1id="$("${PAIR[@]}" toolchain-id "$OUT/stage1")"
  [ "$(sed -n 2p "$BD/PREV-STAGE" 2>/dev/null)" = "$s1id" ] \
    || die "native stage1 changed since build.sh compiled the wasm core with it ($BD/PREV-STAGE): rebuild the wasm build first"
  # the sources stage2 is configured from: the stage1 pass's checkout
  [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" = "$s1c" ] || die "$SRC is not at ${s1c:0:10}, the stage1 pass's commit"
  src_clean
  rm -f "$OUT/NATIVE-COMMIT" "$OUT/NATIVE-STAGE"
  # Lake keys the core build by LEAN_GITHASH (stdlib.make: the stage0 tree hash, or "" where git cannot
  # run in the container), the same for every compiler of a commit, and the compiler's own oleans never
  # enter a trace: a native/stage2 that another stage1 compiled would be REPLAYED, not rebuilt, and the
  # premise below would judge that stage1's core. It goes first. (The stage1 pass's outer configure
  # leaves native/stage2 as an empty directory: no build, removed without a word.)
  if [ -e "$OUT/stage2" ] && [ "$(cat "$OUT/STAGE2-PREV" 2>/dev/null)" != "$s1id" ]; then
    [ -z "$(ls -A "$OUT/stage2" 2>/dev/null)" ] || echo "native64: $OUT/stage2 was built by another stage1 (STAGE2-PREV): removing it"
    rm -rf "$OUT/stage2"
  fi
  echo "$s1id" > "$OUT/STAGE2-PREV"
  echo "=== native64 stage2: $COMMIT (sources at ${s1c:0:10}) -> $OUT/stage2 ==="
  echo "=== [1/5] configure stage2 (the outer build's stage2 command + the identity options) ==="
  local cfg="$OUT/stage2-prefix/tmp/stage2-cfgcmd.txt" want
  [ -f "$cfg" ] || die "$cfg missing (the stage1 pass's configure writes it)"
  want="$(grep -o -- '-D[A-Z_0-9]*=[^;]*' "$cfg" | tr '\n' ' ')"
  case "$want" in *"-DSTAGE=2 "*"-DPREV_STAGE=/lean-native/stage1 "*) ;; *) die "unexpected stage2 command in $cfg: $want" ;; esac
  case "$want" in *LEAN_PLATFORM_TARGET*|*USE_GITHASH*|*LEANC_CC*) die "$cfg already sets an identity option (the recipe changed: review): $want" ;; esac
  run "cmake -S /lean-src/src -B /lean-native/stage2 -G 'Unix Makefiles' $want ${IDENTITY[*]}"
  echo "=== [2/5] build stage2 (the core compiled by stage1; ~10 min warm) ==="
  run "make -C /lean-native/stage2 -j$JOBS"
  echo "=== [3/5] identity ==="
  identity stage2
  echo "=== [4/5] the wasm build's core is this core (bytes, generated C, header versions) ==="
  # The premise of the whole lane: the core whose C lean.wasm was linked from is the core every shipped
  # olean is compiled against. One stage1 compiled both, so no byte may differ (headers included), and
  # every core olean must name Lean $V: '$V-pre' (stage0's identity at v4.36.0) means stage0 wrote it.
  "${PAIR[@]}" premise --wasm "$BD/build/stage1" --native "$OUT/stage2" --version "$V" \
    --stamp "$OUT/STAGE2-STAMP" --label "qed64-${COMMIT:0:12}-stage2" \
    || die "the native core is NOT the wasm64 build's core (above): do not build Mathlib or packs with it"
  echo "=== [5/5] exported core names against official $TAG ==="
  # Every core module's exported constant names, against the official toolchain's (a reference generated
  # once per import: core-exports.py official $TAG; checked at the top). Only the fork-patched modules of
  # core-exports/allow.txt may differ, each one patched in the sources stage2 compiled (--rev: the stage1
  # pass's commit, whose SRC_PATHS are BUILT-COMMIT's), whatever HEAD's src holds.
  rm -f "$OUT/core-exports.tsv"
  # HEAD's Dump.lean, as the reference was written with it and core-exports.py is HEAD's (native-src is
  # the stage1 pass's commit)
  cp "$REPO/wasm64-build/core-exports/Dump.lean" "$OUT/core-exports-Dump.lean"
  run "LIBROOT=/lean-native/stage2/lib/lean OUT=/lean-native/core-exports.tsv /lean-native/stage2/bin/lean /lean-native/core-exports-Dump.lean"
  python3 -I "$REPO/wasm64-build/core-exports.py" compare "$OUT/core-exports.tsv" "$TAG" --rev "$s1c" \
    || die "the stage2 core's exported names differ from official $TAG outside the allowlist (above)"
  echo stage2 > "$OUT/NATIVE-STAGE"
  echo "$COMMIT" > "$OUT/NATIVE-COMMIT"
  echo "NATIVE64 COMPLETE — $OUT/stage2 ($(cat "$OUT/STAGE2-STAMP"))"
}

case "$PASS" in
  stage1) stage1_pass ;;
  stage2) stage2_pass ;;
esac
