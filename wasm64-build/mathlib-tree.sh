#!/usr/bin/env bash
# Build the Mathlib olean trees the apps ship, with the native64 compiler of
# this kernel commit (native64.sh's stage2: its core is the wasm runtime's own, a
# stage2 core since PATCHES 0050), and stage each selection (essential, extra,
# rest) as one flat olean tree for the release's packs (below).
#
#   wasm64-build/mathlib-tree.sh <tag>          # Mathlib at the SAME tag as Lean, e.g. v4.34.0
#
# Selection rule (unchanged since the first release, browser64
# docs/mathlib-essential.md): the import closure of MATHLIB_ROOTS, minus Init
# and Init.* (those are the lean-core pack). Modules come from Mathlib, its Lake
# dependencies and the kernel's own Std/Lean; every selected module must have
# its .olean, and ships every facet that exists (.olean.server, .olean.private,
# .ir, .ir.sig).
#
# Output (under <build dir>/mathlib):
#   mathlib4/            the checkout + .lake build
#   essential-tree/      flat tree: <Module/Path>.olean[.server|.private] + .ir[.sig]
#   essential-modules.txt, essential-selection.json
#   extra-tree/, extra-modules.txt, extra-selection.json   (only with MATHLIB_EXTRA_ROOTS: the
#                        closure of those roots MINUS essential — a second, additive pack)
#   rest-tree/, rest-modules.txt, rest-selection.json      (only with rest roots: the closure of
#                        the Mathlib umbrella MINUS essential and extra — the rest of Mathlib, a
#                        third additive pack; with lean-core the four packs are all of Mathlib)
#   lake-logs/           one log per `lake build` attempt (an OOM resume is another attempt)
# The release cuts the packs from these trees (js/pack-set.mjs per js/packs.json, run by
# stage-release.sh; RELEASE.md); apps take them from the release.
#
# No `lake exe cache get`: the community cache holds oleans written by the
# official compiler (GMP bignums, another platform target); only oleans written
# by THIS fork's native64 compiler are loadable by the wasm64 runtime.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TAG="${1:?usage: mathlib-tree.sh <tag>}"
BD="${QED64_BUILD_DIR:-$REPO/../wasm64-lean-kernel-build-$TAG}"
IMG=qed64-toolchain:lean-emscripten-7.0.3
MATHLIB_URL="${MATHLIB_URL:-https://github.com/leanprover-community/mathlib4}"
MATHLIB_REV="${MATHLIB_REV:-$TAG}"
# Before any git or python3: /usr/bin/git and /usr/bin/python3 are xcrun shims,
# which an unaccepted Xcode licence breaks; the CommandLineTools' copies work.
if ! git --version >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
# The roots of pack $1 of js/packs.json, space separated; nothing when that pack is absent and $2 is
# "optional". python3 -I: no module from the cwd, no PYTHON* variable. A root is a module name,
# dot-separated words: the list goes unquoted into the container's bash.
pack_roots() {
  python3 -I -c '
import json, re, sys
p, want, optional = sys.argv[1], sys.argv[2], sys.argv[3] == "optional"
try:
    d = [d for d in json.load(open(p, encoding="utf-8"))["packs"] if d["id"] == want]
    if not d and optional:
        sys.exit(0)
    roots = d[0]["roots"] if len(d) == 1 else None
    if not (isinstance(roots, list) and roots and all(isinstance(r, str) and re.fullmatch(r"\w+(\.\w+)*", r) for r in roots)
            and len(set(roots)) == len(roots)):
        raise ValueError("want one %s pack whose roots are a non-empty list of distinct module names" % want)
except Exception as e:
    sys.exit("mathlib-tree: cannot read the roots of %s from %s: %s: %s" % (want, p, type(e).__name__, e))
print(" ".join(roots))
' "$REPO/wasm64-build/js/packs.json" "$1" "${2:-required}"
}
# Roots whose closure is the served profile: mathlib-essential's "roots" in
# js/packs.json, the list pack-set.mjs records in the pack's manifest, read from
# there so the two cannot drift: the first three since the first release, and
# since v4.36.0 five small ones the apps' files import (tactics, norm_num's
# primality, pigeonhole, the reals' topology lemmas). Stage the tree from this
# checkout: pack-set.mjs refuses only a root the tree lacks, so a packs.json
# naming other roots would put them in the manifest of a tree not cut for them.
# For the same reason env MATHLIB_ROOTS (space separated), which overrides the
# list, is for a trial only. Extra roots (the games'; mathlib-extra-roots.txt,
# or env MATHLIB_EXTRA_ROOTS, space separated) are built in the same Lake
# workspace but staged as a separate additive tree.
if [ -z "${MATHLIB_ROOTS:-}" ]; then
  MATHLIB_ROOTS="$(pack_roots mathlib-essential)" || exit 1
fi
# The extra roots are committed (mathlib-extra-roots.txt) so a version import
# carries the games' needs without anyone remembering them; the env overrides.
if [ -z "${MATHLIB_EXTRA_ROOTS+x}" ]; then
  MATHLIB_EXTRA_ROOTS="$(sed -e 's/#.*//' "$REPO/wasm64-build/mathlib-extra-roots.txt" | tr -s '[:space:]' ' ' | sed -e 's/^ //' -e 's/ $//')"
fi
# The rest roots (all of Mathlib: the umbrella `Mathlib`) are mathlib-rest's "roots" in js/packs.json,
# read from there as essential's are. Env MATHLIB_REST_ROOTS overrides them; set empty, it skips the
# whole-Mathlib build and the rest tree (a trial, or a release without mathlib-rest: then remove the
# pack from js/packs.json too, or pack-set refuses its missing tree). Built in a `lake build` of its
# own after essential and extra, so a module only the rest needs never stops those two.
if [ -z "${MATHLIB_REST_ROOTS+x}" ]; then
  MATHLIB_REST_ROOTS="$(pack_roots mathlib-rest optional)" || exit 1
fi
ROOTS="$MATHLIB_ROOTS ${MATHLIB_EXTRA_ROOTS:-}"
# Core umbrellas selected INTO essential (nothing to build: they are the
# kernel's own library). Until 4.33 they arrived through Mathlib's legacy
# `import Lean`-style headers; module-system Mathlib imports core modules one by
# one, and without these roots `import Lean` / `import Std` in a user's file
# would stop resolving (-504 Lean.*, -276 Std.* modules at v4.34.0).
CORE_ROOTS="${CORE_ROOTS-Lean Std}"
THREADS="${LEAN_NUM_THREADS:-6}"      # fd exhaustion + an 8 GiB Docker VM: keep it modest
# After an OOM kill, lake_build resumes at each of these thread counts that is below the killed
# attempt's, in turn (env MATHLIB_RESUME_THREADS; set empty, no resume): from the default 6 at 4, then
# 2; from LEAN_NUM_THREADS=4 at 2 only; from 2 not at all. At 6 threads two heavy modules side by side
# run the VM out of memory (Phase 0 and the stage2 trial: SheafCohomology.MayerVietoris and
# ProjectiveSpectrum.Functor; each builds alone), and Phase 0's resume at 4 was itself killed once,
# the same two overlapping again: hence 4, then 2.
RESUME_THREADS="${MATHLIB_RESUME_THREADS-4 2}"
NATIVE="$BD/native"
# native64's stage2 (0050): the compiler the release ships, whose core native64 checked against the
# wasm build's (bytes and C) and official's (exported names)
[ "$(cat "$NATIVE/NATIVE-STAGE" 2>/dev/null)" = stage2 ] && [ -x "$NATIVE/stage2/bin/lean" ] && [ -s "$NATIVE/STAGE2-STAMP" ] \
  || { echo "mathlib-tree: no checked native64 stage2 in $NATIVE — run native64.sh $TAG stage2" >&2; exit 1; }
# Lake keys a toolchain by its githash alone: "" for every compiler of this line (USE_GITHASH=OFF), and
# core oleans never enter a module trace, so a workspace built on another core would be REPLAYED. The
# stamp names this stage2 toolchain and its core (native64.sh): Lake's override, `lean` ignores it.
LAKE_GITHASH="$(cat "$NATIVE/STAGE2-STAMP")"
# One recipe per import: Lake, git and ProofWidgets' Node build run in HEAD's $IMG, which must be the
# recipe native64 was built with (native64.sh's rule; the image's Node builds ProofWidgets' JS)
NC="$(cat "$NATIVE/NATIVE-COMMIT" 2>/dev/null || true)"
[ -n "$NC" ] && git -C "$REPO" diff --quiet "$NC" HEAD -- docker-wasm64 \
  || { echo "mathlib-tree: docker-wasm64 at HEAD is not native64's recipe (${NC:-no $NATIVE/NATIVE-COMMIT}; $IMG): run this from a checkout of that recipe" >&2; exit 1; }
W="$BD/mathlib"; ML="$W/mathlib4"; mkdir -p "$W"
LOGS="$W/lake-logs"; mkdir -p "$LOGS"
# MATHLIB-COMMIT marks finished trees (stage-release.sh, pack-set.mjs): it goes before anything can
# rewrite them and is written again only after the trees guard below passes, so a run that stops (a
# failed guard included) never leaves an earlier run's marker beside trees it rewrote
rm -f "$W/MATHLIB-COMMIT"

echo "=== [1/5] Mathlib $MATHLIB_REV ==="
if [ ! -d "$ML/.git" ]; then
  git clone --quiet --depth 1 --branch "$MATHLIB_REV" "$MATHLIB_URL" "$ML"
fi
WANT="leanprover/lean4:$TAG"; HAVE="$(tr -d '[:space:]' < "$ML/lean-toolchain")"
[ "$HAVE" = "$WANT" ] || { echo "mathlib-tree: Mathlib $MATHLIB_REV wants $HAVE, the kernel is $WANT" >&2; exit 1; }
# Mathlib refuses to BUILD ProofWidgets' JavaScript (it expects the release
# download, which is keyed to the official toolchain). Allow the source build.
python3 - "$ML/lakefile.lean" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
t = re.sub(r'(require "leanprover-community" / "proofwidgets"[^\n]*\n)(?:  with NameMap\.empty\.insert `errorOnBuild\n(?:    [^\n]*\n)+)', r'\1', s)
if t != s: open(p, "w").write(t); print("lakefile: ProofWidgets errorOnBuild guard removed")
PY

# Only native/stage2 is mounted: native/stage1 beside it is the core's bootstrap compiler, whose own
# core stage0 compiled, and no check below can tell which compiler built Mathlib (Mathlib oleans of
# either say Lean $TAG). A run that named /native/stage1 finds no `lean` and fails loudly.
# $1 runs in the container; LAKE_THREADS (default THREADS) is its LEAN_NUM_THREADS, which bounds both
# lean's own threads and Lake's concurrent jobs.
DOCKER_USER_ARGS=()
if [ "$(uname -s)" = "Linux" ]; then
  DOCKER_USER_ARGS=(-u "$(id -u):$(id -g)" -e HOME=/tmp/qed64-home)
fi
if [ -n "${SSL_CERT_FILE:-}" ] && [ -r "${SSL_CERT_FILE}" ]; then
  DOCKER_USER_ARGS+=(-v "${SSL_CERT_FILE}:/etc/ssl/certs/ca-certificates.crt:ro"
    -e SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
    -e CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
    -e GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt
    -e NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt)
fi
run() {
  docker run --rm \
    "${DOCKER_USER_ARGS[@]}" \
    -e LEAN_CC=/usr/bin/gcc -e "LEAN_NUM_THREADS=${LAKE_THREADS:-$THREADS}" -e "LEAN_GITHASH=$LAKE_GITHASH" \
    -e "PATH=/native/stage2/bin:/emsdk/node/current/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    -v "$NATIVE/stage2":/native/stage2:ro -v "$W":/work -w /work/mathlib4 \
    "$IMG" bash -lc "mkdir -p \"\${HOME:-/tmp}\"; export PATH=/native/stage2/bin:\$PATH; git config --global --add safe.directory '*'; $1"
}
# `lake build $2` at THREADS threads, its output also in a log per attempt under lake-logs/ (label $1).
# The Docker VM kills a lean compile that runs it out of memory: Lake prints "Lean exited with code 137"
# and exits 1, or the whole container is killed (rc 137). Only then the build resumes, at each of
# RESUME_THREADS below the killed attempt's count in turn (Lake rebuilds only what is missing); never on
# another failure, a `docker stop` (143) or Ctrl-C (130). The count only falls, so no two attempts of one
# build share a log name.
lake_build() {
  local label="$1" targets="$2" t="$THREADS" rc log
  set -- $RESUME_THREADS
  while :; do
    log="$LOGS/$label-t$t-$(date '+%Y%m%d-%H%M%S').log"
    set +e
    LAKE_THREADS="$t" run "lean --version && lake build $targets -q --log-level=info" 2>&1 | tee "$log"
    rc="${PIPESTATUS[0]}"
    set -e
    [ "$rc" != 0 ] || return 0
    # a count at or above the killed one runs the same risk again, or a greater one
    while [ $# -gt 0 ] && [ "$1" -ge "$t" ]; do shift; done
    if [ $# -gt 0 ] && { [ "$rc" = 137 ] || { [ "$rc" = 1 ] && grep -q -F 'Lean exited with code 137' "$log"; }; }; then
      t="$1"; shift
      echo "mathlib-tree: $label: a lean compile ran out of memory ($log): resuming at $t threads"
      continue
    fi
    echo "mathlib-tree: $label: lake build failed (rc $rc): $log" >&2
    return "$rc"
  done
}
echo "=== [2/5] lake build ($ROOTS) — hours ==="
# SELECT_ONLY=1 re-runs just the selection over an existing build
[ -n "${SELECT_ONLY:-}" ] || lake_build essential-extra "$ROOTS"

echo "=== [3/5] lake build ${MATHLIB_REST_ROOTS:-(no rest roots)} — the rest of Mathlib, ~1.5 h ==="
if [ -n "${MATHLIB_REST_ROOTS// /}" ] && [ -z "${SELECT_ONLY:-}" ]; then
  lake_build rest "$MATHLIB_REST_ROOTS" \
    || { echo "mathlib-tree: the whole-Mathlib build failed; essential and extra are built. Fix it, or drop mathlib-rest (js/packs.json, a release note) and re-run with MATHLIB_REST_ROOTS=" >&2; exit 1; }
fi

echo "=== [4/5] native smoke ==="
cat > "$W/mathlib4/.qed64-smoke.lean" <<'LEAN'
import Mathlib.Geometry.Manifold.Instances.Sphere
import Mathlib.Analysis.SpecialFunctions.Complex.Circle
example : (2 : ℝ) + 2 = 4 := by norm_num
example (a b : ℕ) : a + b = b + a := by omega
LEAN
[ -n "${SELECT_ONLY:-}" ] || run "lake env lean .qed64-smoke.lean"
# all of Mathlib imports natively (the umbrella: every module); only with the rest roots
if [ -n "${MATHLIB_REST_ROOTS// /}" ] && [ -z "${SELECT_ONLY:-}" ]; then
  { for r in $MATHLIB_REST_ROOTS; do printf 'import %s\n' "$r"; done
    printf 'example : (2 : ℝ) + 2 = 4 := by norm_num\n'; } > "$W/mathlib4/.qed64-smoke-rest.lean"
  run "lake env lean .qed64-smoke-rest.lean"
fi

SELECT=(python3 "$REPO/wasm64-build/mathlib-select.py")
ARGS=("$ML" "$NATIVE/stage2/lib/lean" "$REPO/src" "$W" "$MATHLIB_ROOTS $CORE_ROOTS" "${MATHLIB_EXTRA_ROOTS:-}" "${MATHLIB_REST_ROOTS:-}")
echo "=== [5a/5] deprecated-module shims ==="
# Old module names survive a Mathlib move only as `deprecated_module` shims that
# nothing imports, so no root pulls them in: build the ones whose target is
# already selected (mathlib-select.py explains the rule). Incremental, minutes.
SHIMS="$("${SELECT[@]}" shims "${ARGS[@]}" | awk '{print $2}' | tr '\n' ' ')"
if [ -n "${SHIMS// /}" ]; then
  run "lake build $SHIMS -q --log-level=warning" || { echo "mathlib-tree: shim build failed" >&2; exit 1; }
fi
echo "=== [5b/5] selection ==="
"${SELECT[@]}" select "${ARGS[@]}"
# Freshness (0050): a selected file of a core module must be the wasm build's own bytes (the core
# lean.wasm's C came from; native64 checked native/stage2's against it), and every other olean must
# be newer than the stage2 stamp: nothing replayed from a build on another core. (The core's own
# oleans are older than stage2/bin/lean by construction: compared by content, never by time.) Every
# <tier>-tree there is checked, whichever tiers the selection wrote: each is a pack's source.
TREES=(); for t in "$W"/*-tree; do [ ! -d "$t" ] || TREES+=("$t"); done
[ ${#TREES[@]} -gt 0 ] || { echo "mathlib-tree: the selection wrote no tree in $W" >&2; exit 1; }
python3 -I "$REPO/wasm64-build/core-pairing.py" trees "${TREES[@]}" --core "$BD/build/stage1/lib/lean" --after "$NATIVE/STAGE2-STAMP" \
  || { echo "mathlib-tree: the selected trees are not this build's core plus oleans compiled on it (above)" >&2; exit 1; }
git -C "$ML" rev-parse HEAD > "$W/MATHLIB-COMMIT"
echo "MATHLIB TREE COMPLETE — ${TREES[*]} ($(cut -c1-10 "$W/MATHLIB-COMMIT"))"
