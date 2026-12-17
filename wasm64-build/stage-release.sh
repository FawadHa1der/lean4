#!/usr/bin/env bash
# Stage a lean4-wasm64 release (js/formats/release.md) from kernel build
# directories, write its release.json and verify it. LOCAL only: it does not
# commit, tag, push, upload or publish — it prints those commands for the
# repository owner (RELEASE.md).
#
#   wasm64-build/stage-release.sh <tag> [options]
#
#   --runtime <dir>         build dir of the runtime to release (default: the tag's
#                           build dir). With --base: a runtime release by reference.
#   --packs-from <dir>      copy the packs whose manifests <dir> holds (with exactly
#                           the parts they name; repeatable, searched in order;
#                           clones where the filesystem can) instead of packing
#                           them. Every other pack of js/packs.json is cut by pack-set.mjs.
#   --match-runtime <file>  a runtime manifest the release must reproduce byte for
#                           byte (e.g. the one a site serves): its sourceRevision is
#                           used, and staging stops unless the staged manifest equals it
#   --revision <text>       runtime manifest sourceRevision (default: from
#                           --match-runtime, else "qed64-wasm64@<commit10> (upstream <tag>)")
#   --note <text>           a release note (repeatable)
#   --recut <n>             a tools re-cut of the same runtime: id suffix -r<n> (n ≥ 2)
#   --base <dir>            a release by reference (js/formats/release.md, "Release by reference";
#                           needs at least one --note): a mirror of its base, a first cut of <tag>
#                           (served layout, e.g. `lean4-wasm64 fetch --only all` of it, or its own
#                           staged dir) whose release.json is the record the base's tag holds. No
#                           import build dir and no Docker: every file of the base outside tools/ is
#                           cloned from the mirror and sha256-checked against that record. Then
#                             --recut <n>             a tools re-cut <base>-r<n>: the new tools are
#                                                     gated on the base's runtime + lean-lib taken
#                                                     from those clones
#                             --runtime <build dir>   a runtime release by reference lean-<tag>-<kernel7>
#                                                     of that build (its GATE-PASSED; the same Docker
#                                                     recipe, an unchanged olean format, a kernel that
#                                                     descends from the base's): its runtime/ and
#                                                     lean-lib are rebuilt over the clones
#   --stdlib-drift <note>   with --base --runtime: the stdlib's sources (src/Init, src/Std, src/Lean,
#                           src/lake, stage0) changed since the base's kernel, and <note> says why
#                           that is harmless (recorded in notes); refused when nothing changed
#   --out <dir>             parent of the release dir (default ../wasm64-lean-kernel-release)
#
# The release dir is <out>/<id>; beside it sit <id>.config.json (the release
# config), <id>.pack-set.json (where each pack came from), <id>.native64.stamp
# and <id>.verify.json — inputs and provenance, not release files. The last
# step is verify-release --deep. Re-running restages: runtime, lists and tools
# are rebuilt; the native64 tarball and packs packed by an earlier run are kept
# only if their recorded fingerprints of the inputs still match.
#
# A release by reference (--base; its node steps: stage-by-reference.mjs) runs, in
# order: the clones (each sha256-checked), then a tools re-cut: tools, the gate on the
# clones; a runtime release by reference: the pairing guards, runtime/ and the lean-lib
# pack from the build dir (its gate is the build dir's), then tools. Then release.json
# (release.mjs --base), verify-release --deep --base, and last the check that its
# SHA256SUMS differs from the base's at release.json and its own files only; for a tools
# re-cut that check then writes what its printed manual fallback reads:
# <id>.r2-objects.txt / <id>.r2-manifests.txt (its shared paths, for the R2 copy) and
# <id>.release-notes.md (the GitHub release body publish writes). A failure or an
# interrupt from release.json on removes release.json and SHA256SUMS (as one during the
# gate's fetch removes the base's record it reads there). Beside the release dir it
# leaves <id>.config.json, <id>.verify.json, <id>.tools/ (its tools tarball, extracted);
# a tools re-cut also <id>.gate/ (the artifact its gate ran on, kept for a re-run while
# <id>.gate.stamp holds), <id>.gate.log and the fallback's files; a runtime release by
# reference <id>.pack-set.json (where its lean-lib came from). A by-value staging's
# sidecars of the same id are removed. Re-running re-clones the files and repacks the
# tools.
#
# A release is immutable once its tag exists; until then a re-run replaces it.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
JS="$REPO/wasm64-build/js"
LINE=qed64-wasm64
IMG=qed64-toolchain:lean-emscripten-7.0.3
BASE_IMG=emscripten/emsdk:7.0.3
if ! git --version >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
# relative paths are the caller's (import-release.sh cd's to the repo first and passes its cwd on)
CALLER="${LEAN4_WASM64_CALLER_CWD:-$PWD}"
abs() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s' "$CALLER/$1" ;; esac; }
cd "$REPO"
say() { printf '%s\n' "$*"; }
die() { printf 'stage-release: %s\n' "$1" >&2; exit "${2:-1}"; }
size_of() { wc -c < "$1" | tr -d ' '; }
shq() { printf '%q' "$1"; }   # a path in a printed command: runnable as printed, spaces and all
# While $REL holds a release.json that is not (yet) a checked one, any exit — an interrupt included —
# removes it and SHA256SUMS, so a dir that was not staged never looks staged. The signal handlers
# exit, which runs the EXIT one.
guard_rel() { trap 'rm -f "$REL/release.json" "$REL/SHA256SUMS"' EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP; }
unguard_rel() { trap - EXIT INT TERM HUP; }

TAG="${1:-}"; [[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$REPO/wasm64-build/stage-release.sh"; exit 2; }
shift
K="$(abs "${QED64_BUILD_DIR:-$REPO/../wasm64-lean-kernel-build-$TAG}")"
R="$K"; R_GIVEN=""; OUT="$REPO/../wasm64-lean-kernel-release"; REVISION=""; RECUT=""; MATCH_RUNTIME=""; BASE_REC_DIR=""; STDLIB_DRIFT=""
PACKS_FROM=(); NOTES=(); BY_VALUE=()
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || die "$1 needs a value" 2
  case "$1" in
    --runtime) R="$(abs "$2")"; R_GIVEN=yes ;;
    --packs-from) d="$(abs "$2")"; [ -d "$d" ] || die "--packs-from $2: not a directory" 2; PACKS_FROM+=("$(cd "$d" && pwd)"); BY_VALUE+=("$1") ;;
    --match-runtime) f="$(abs "$2")"; [ -f "$f" ] || die "--match-runtime $2: not a file" 2; MATCH_RUNTIME="$(cd "$(dirname "$f")" && pwd)/$(basename "$f")"; BY_VALUE+=("$1") ;;
    --revision) REVISION="$2"; BY_VALUE+=("$1") ;;
    --note) NOTES+=("$2") ;;
    --recut) [[ "$2" =~ ^([2-9]|[1-9][0-9]+)$ ]] || die "--recut must be an integer ≥ 2 (the first cut has no suffix)" 2; RECUT="$2" ;;
    --base) [ -n "$2" ] || die "--base needs the base release's mirror dir" 2
      d="$(abs "$2")"; [ -f "$d/release.json" ] || die "--base $2: no release.json there" 2; BASE_REC_DIR="$(cd "$d" && pwd -P)" ;;
    --stdlib-drift) [ -n "$2" ] || die "--stdlib-drift needs a note" 2; STDLIB_DRIFT="$2" ;;
    --out) OUT="$(abs "$2")" ;;
    *) die "unknown option $1" 2 ;;
  esac
  shift 2
done

V="${TAG#v}"
hex40() { [[ "$(tr -d ' \n\r' < "$1" 2>/dev/null)" =~ ^[0-9a-f]{40}$ ]]; }

# ---------- shared steps (the release by value and both kinds by reference) ----------

# the line, as for any release: kernel commit $1 is in this repository, on $LINE and in HEAD, and its
# upstream tag is $TAG; sets ON_ORIGIN
on_line() {
  git cat-file -e "$1^{commit}" 2>/dev/null || die "kernel commit $1 is not in this repository"
  git merge-base --is-ancestor "$1" "$LINE" || die "kernel commit $1 is not on $LINE"
  git merge-base --is-ancestor "$1" HEAD || die "HEAD does not contain kernel commit $1 (stage from $LINE or a descendant)"
  ON_ORIGIN=yes; git merge-base --is-ancestor "$1" "origin/$LINE" 2>/dev/null || ON_ORIGIN=no
  # the upstream release a kernel commit carries is the NEWEST stable tag it contains
  NEWEST="$(git tag --merged "$1" 'v[0-9]*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1 || true)"
  [ "$NEWEST" = "$TAG" ] || die "kernel commit ${1:0:10} carries upstream ${NEWEST:-no stable tag}, not $TAG"
}

# what is being released: the runtime build dir $R's BUILT-COMMIT (C), its lean.wasm (WASM, WASM_SHA)
# bound to it by a passing GATE-PASSED (exit 31 otherwise), and the gate's count (CHECKS)
runtime_identity() {
  hex40 "$R/BUILT-COMMIT" || die "$R/BUILT-COMMIT missing or not 40 hex"
  C="$(tr -d ' \n\r' < "$R/BUILT-COMMIT")"
  WASM="$R/build/stage1/bin/lean.wasm"; [ -s "$WASM" ] || die "$WASM missing"
  WASM_SHA="$(shasum -a 256 "$WASM" | cut -c1-64)"
  [ -f "$R/GATE-PASSED" ] && [ "$(sed -n 1p "$R/GATE-PASSED")" = "$C" ] && [ "$(sed -n 2p "$R/GATE-PASSED")" = "$WASM_SHA" ] \
    || die "$R has no passing gate for commit ${C:0:10} and this lean.wasm (GATE-PASSED; import-release.sh gate / gate-dir)" 31
  CHECKS="$(grep -c '^ ok ' "$R/gate.log" 2>/dev/null || true)"; [[ "$CHECKS" =~ ^[0-9]+$ ]] || CHECKS=""
}

# patch id (formats/README.md rule 4) of kernel commit $1, printed: the last PATCHES.md heading —
# read at HEAD, since an entry is often written after its code — whose named commit is $1 or an
# ancestor of $1
patch_id_of() {
  node --input-type=module - "$JS/artifact-id.mjs" "$1" <<'JS'
import fs from "node:fs"; import { execFileSync, spawnSync } from "node:child_process";
const [lib, C] = process.argv.slice(2);
const { patchIdOf } = await import(lib);
const { patchHeadings } = await import(lib);
const md = execFileSync("git", ["show", "HEAD:wasm64-build/PATCHES.md"], { encoding: "utf8" });
// every heading must name a commit of this line, once, in order — a typo, an amended or
// rebased hash, a feature-branch original or a copy-paste would silently record a wrong id
const isAnc = (a, b) => spawnSync("git", ["merge-base", "--is-ancestor", a, b]).status === 0;
const hs = patchHeadings(md);
const bad = [];
// a heading meant as a patch entry but not spelled "## NNNN[a-z] …" would be skipped, and so would
// an entry written before it names its commit ("## Unreleased: NNNN — …"): a build of its code
// would silently stage as the patch before it
for (const line of md.split("\n")) {
  if (/^#{1,6}\s*\d{3,}/.test(line) && !/^## \d{4}[a-z]?\b/.test(line)) bad.push(`malformed patch heading "${line.slice(0, 40)}"`);
  if (/^#{1,6}\s*Unreleased\b/i.test(line)) bad.push(`unplaced patch entry "${line.slice(0, 40)}" (name its commit: "## NNNN — … (<commit>)")`);
}
hs.forEach((h, i) => {
  if (!h.commit) return; // patchIdOf refuses those
  if (spawnSync("git", ["cat-file", "-e", `${h.commit}^{commit}`]).status !== 0) bad.push(`${h.id} names unknown commit ${h.commit}`);
  else if (!isAnc(h.commit, "HEAD")) bad.push(`${h.id} names ${h.commit}, which is not on this line`);
  else if (hs.slice(0, i).some((g) => g.commit === h.commit)) bad.push(`${h.id} repeats ${h.commit}`);
  else if (i > 0 && hs[i - 1].commit && !isAnc(hs[i - 1].commit, h.commit)) bad.push(`${h.id} (${h.commit}) does not descend from ${hs[i - 1].id} (${hs[i - 1].commit})`);
});
if (bad.length) throw new Error(`PATCHES.md: ${bad.join("; ")}`);
console.log(patchIdOf(md, (c) => spawnSync("git", ["merge-base", "--is-ancestor", c, C]).status === 0));
JS
}

# the runtime of build dir $1 into release dir $2 (sourceRevision $3): runtime/ chunked anew, then
# the build's other bin/ files under runtime/bin
stage_runtime() {
  rm -rf "$2/runtime"
  node "$JS/chunk-runtime.mjs" --bin "$1/build/stage1/bin" --out "$2/runtime" --lean-version "$V" --revision "$3" | tail -2
  mkdir -p "$2/runtime/bin"
  # lean.js.symbols (0039's --emit-symbol-map, the crash-triage map) stays in the build tree
  for f in "$1/build/stage1/bin/"*; do
    case "$(basename "$f")" in lean.js|lean.wasm|package.json|lean.js.symbols) ;; *) cp -p "$f" "$2/runtime/bin/" ;; esac
  done
}

# ---------- a release by reference (--base; js/formats/release.md, "Release by reference") ----------
# Its record names a base (a first cut of $TAG, pinned by the base's own tag) and differs from the
# base's only where its kind says. Every file of the base outside tools/ is cloned from a mirror of
# the base and checked against the base's record; what the release owns is then made anew over the
# clones. No import build dir, no Docker, and nothing from the network.
BASE_REC_FILE="$BASE_REC_DIR/release.json"
SBR="$REPO/wasm64-build/stage-by-reference.mjs"   # the node steps (unit-tested: js/test/stage-by-reference.test.mjs)

# the base: a first cut of $TAG, the record its tag holds, and HEAD descends from that tag
pin_base() {
  BASE_REC_FIELDS="$(node "$SBR" base "$BASE_REC_FILE" "$TAG")" || die "the base at $BASE_REC_DIR cannot be the base of a release by reference (reason above)"
  read -r BASE_REC_ID BASE_REC_DIGEST BASE_K BASE_WASM BASE_REC_LIB <<<"$BASE_REC_FIELDS"
  git rev-parse -q --verify "refs/tags/$BASE_REC_ID" >/dev/null \
    || die "tag $BASE_REC_ID is not in this repository (the base is pinned by its own tag): git fetch --no-tags origin refs/tags/$BASE_REC_ID:refs/tags/$BASE_REC_ID"
  git show "refs/tags/$BASE_REC_ID:wasm64-build/releases/$BASE_REC_ID.json" 2>/dev/null | cmp -s - "$BASE_REC_FILE" \
    || die "$BASE_REC_FILE is not the record tag $BASE_REC_ID holds (wasm64-build/releases/$BASE_REC_ID.json): the mirror must be that release"
  git merge-base --is-ancestor "refs/tags/$BASE_REC_ID^{commit}" HEAD \
    || die "HEAD does not descend from $BASE_REC_ID's record commit: cut the release on $LINE or on a branch off its base (publish refuses it otherwise)"
}

# the id is free (else $2, a hint), the tools come from a clean HEAD, and their version is $1
check_release_id() {
  ! git rev-parse -q --verify "refs/tags/$ID" >/dev/null || die "tag $ID exists: that release is cut and immutable${2:+ ($2)}"
  [ -z "$(git status --porcelain -- wasm64-build/js wasm64-build/PATCHES.md)" ] || die "wasm64-build/js or PATCHES.md has uncommitted changes: the tools tarball comes from HEAD — commit them first"
  TOOLS_COMMIT="$(git rev-parse HEAD)"
  PKG_VERSION="$(node -p 'require(process.argv[1]).version' "$JS/package.json")"
  [ "$PKG_VERSION" = "$1" ] || die "wasm64-build/js/package.json version is $PKG_VERSION, the release needs $1 (bump and commit it first)"
  command -v npm >/dev/null || die "npm is not on PATH (the tools tarball is npm pack's)"
}

# the mirror (every file of the base outside tools/, and nothing staging replaces), then the release
# dir: every one of those files, a clone of the mirror's, hashed against the base's record
clone_base() {
  # (the dirs staging replaces are compared by identity, not spelling: on a case-insensitive APFS
  # another case of --out names the mirror too)
  node "$SBR" mirror "$BASE_REC_FILE" "$BASE_REC_DIR" "$OUT" "$ID" || die "cannot stage from the mirror $BASE_REC_DIR (reason above)"
  mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"; REL="$OUT/$ID"   # only now: every refusal comes first
  # what an earlier staging of this id left that no longer holds: a by-value one's pack provenance,
  # an earlier run's fallback files (a tools re-cut writes them again once this run's release is checked)
  rm -f "$OUT/$ID.pack-set.json" "$OUT/$ID.packed.json" "$OUT/$ID.copied.json" "$OUT/$ID.fingerprints.json" "$OUT/$ID.native64.stamp" \
    "$OUT/$ID.r2-objects.txt" "$OUT/$ID.r2-manifests.txt" "$OUT/$ID.release-notes.md"
  say "== clones"
  rm -rf "$REL"
  # (clones where the filesystem can, never hard links; only the record's paths; each sha256-checked)
  node "$SBR" clone "$BASE_REC_FILE" "$BASE_REC_DIR" "$REL" || die "cloning from $BASE_REC_DIR failed (reason above); $REL removed"
}

# tools (always from the committed tree at HEAD), and the tarball extracted beside the release dir:
# its own tools ($P) verify the release
pack_tools() {
  say "== tools"
  rm -rf "$REL/tools"; mkdir -p "$REL/tools"
  TGZ="lean4-wasm64-$PKG_VERSION.tgz"
  (cd "$JS" && npm pack --silent --pack-destination "$REL/tools" >/dev/null)
  [ -s "$REL/tools/$TGZ" ] || die "npm pack did not produce tools/$TGZ"
  T="$OUT/$ID.tools"; rm -rf "$T"; mkdir -p "$T"
  tar -xzf "$REL/tools/$TGZ" -C "$T" || die "cannot extract tools/$TGZ into $T"; P="$T/package"
}

# release.json: every field but the release's own ($1: a re-cut number, or <C>:<patch>:<wasm sha256>)
# from the base's record, then verify, then the check that only release.json and its own files differ
write_and_verify() {
  say "== release.json"
  CONFIG="$OUT/$ID.config.json"
  node "$SBR" config "$BASE_REC_FILE" "$CONFIG" "$ID" "$1" "$CHECKS" "$PKG_VERSION" "$TGZ" "$TOOLS_COMMIT" ${NOTES[@]+"${NOTES[@]}"} \
    || die "cannot write $CONFIG from $BASE_REC_FILE (reason above)"
  # from here until only its own files are shown to differ, any exit removes release.json and SHA256SUMS
  guard_rel
  node "$JS/release.mjs" --release "$REL" --config "$CONFIG" --base "$BASE_REC_FILE" || die "release.mjs refused (above): no release.json written"
  if ! node "$P/verify-release.mjs" --release "$REL" --deep --base "$BASE_REC_FILE" --json "$OUT/$ID.verify.json" > "$OUT/$ID.verify.log"; then
    grep -E "^FAIL" "$OUT/$ID.verify.log" | head -20 >&2 || true
    rm -f "$REL/release.json" "$REL/SHA256SUMS"
    die "verify-release failed ($OUT/$ID.verify.log); release.json removed — fix and re-run"
  fi
  tail -1 "$OUT/$ID.verify.log"
  # only release.json and its own files differ from the base (RELEASE.md); a tools re-cut's fallback files
  node "$SBR" final "$BASE_REC_FILE" "$REL" "$OUT/$ID" \
    || { rm -f "$REL/release.json" "$REL/SHA256SUMS"; die "$REL is not a release by reference of $BASE_REC_ID (reason above); release.json removed"; }
  unguard_rel
  DIGEST="$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).digest' "$REL/release.json")"
}

# A tools re-cut: its record differs from its base's only in id, base, gate.checks,
# tools, notes and its tools/ file; the new tools are packed and gated, as the tarball ships them,
# on the base's runtime and lean-lib taken from the clones. No build dir and no GATE-PASSED.
stage_tools_by_reference() {
  pin_base
  C="$BASE_K"; WASM_SHA="$BASE_WASM"
  on_line "$C"
  K7="${C:0:7}"; ID="$BASE_REC_ID-r$RECUT"
  check_release_id "$V-$K7-r$RECUT" "re-cut with another --recut <n>"
  say "tools re-cut $ID of $BASE_REC_ID (${BASE_REC_DIGEST:0:23}…): kernel ${C:0:10}, tools $PKG_VERSION at ${TOOLS_COMMIT:0:10}, mirror $BASE_REC_DIR"
  clone_base
  pack_tools

  # ---------- the gate: the tarball's own tools, on the base's runtime and lean-lib from the clones ----------
  say "== gate"
  GD="$OUT/$ID.gate"
  # what the gate's artifact is made of (the base's bytes) and by (the tools that fetch and unpack it)
  GSTAMP="$BASE_REC_DIGEST lean-lib:$BASE_REC_LIB tools:$(shasum -a 256 "$REL/tools/$TGZ" | cut -c1-64)"
  if [ -d "$GD" ] && [ "$(cat "$OUT/$ID.gate.stamp" 2>/dev/null)" = "$GSTAMP" ]; then
    say "$GD kept (same base, lean-lib and tools: $ID.gate.stamp)"
  else
    rm -rf "$GD" "$OUT/$ID.gate.stamp"   # fresh: unpack adds files and never deletes any
    # fetch reads release.json at --from's root: the base's record, there only for this read
    # (release.mjs writes the re-cut's below; guard_rel removes it on any exit before then, an
    # interrupt included). Every chunk is checked against it and the build id recomputed from the
    # rebuilt lean.wasm.
    guard_rel
    cp "$BASE_REC_FILE" "$REL/release.json"
    FETCHED=yes
    node "$P/fetch-release.mjs" --from "$REL" --layout served --only runtime --out "$GD" --id "$BASE_REC_ID" --digest "$BASE_REC_DIGEST" | tail -3 || FETCHED=no
    rm -f "$REL/release.json"
    unguard_rel
    [ "$FETCHED" = yes ] || die "fetching $BASE_REC_ID's runtime from the clones into $GD failed (above)"
    # the full tree, not --slim: lean-lib is the tree the base's gate ran on (RELEASE.md)
    node "$P/unpack.mjs" --manifest "$REL/profiles/lean-lib.manifest.json" --out "$GD/lib/lean" | tail -1 \
      || die "unpacking $BASE_REC_ID's lean-lib from the clones into $GD failed (above)"
    printf '%s\n' "$GSTAMP" > "$OUT/$ID.gate.stamp"
  fi
  [ "$(shasum -a 256 "$GD/bin/lean.wasm" | cut -c1-64)" = "$WASM_SHA" ] \
    || die "$GD/bin/lean.wasm is not the binary $BASE_REC_ID's gate passed on (gate.wasmSha256): rm -rf $(shq "$GD") and re-run"
  # ~35-45 min (import-release.sh gate): judged by its log, as there
  if node --stack-size=8192 "$P/gate.mjs" --artifact "$GD" > "$OUT/$ID.gate.log" 2>&1 && grep -q "GATE PASSED" "$OUT/$ID.gate.log"; then
    grep -E "^(FAIL| ok)" "$OUT/$ID.gate.log" || true
  else
    grep -E "^(FAIL| ok)" "$OUT/$ID.gate.log" || tail -20 "$OUT/$ID.gate.log"
    die "gate failed — $OUT/$ID.gate.log (the artifact it ran on: $GD)" 31
  fi
  CHECKS="$(grep -c '^ ok ' "$OUT/$ID.gate.log" || true)"
  say "GATE PASSED ($CHECKS checks): the tools of $TGZ on $BASE_REC_ID's runtime and lean-lib"

  write_and_verify "$RECUT"
  R2="qed64-r2:qed64-artifacts/lean4-wasm64"
  # the paths of the printed commands, shell-quoted: each line runs as printed
  QREPO="$(shq "$REPO")"; QREL="$(shq "$REL")"; QSIDE="$(shq "$OUT/$ID")"

  cat <<EOF

Staged and verified: $REL   (digest $DIGEST)
A tools re-cut of $BASE_REC_ID ($BASE_REC_DIGEST): its own files are tools/$TGZ, release.json and
SHA256SUMS; every other file release.json lists is $BASE_REC_ID's (a GitHub asset of that release).
$( [ "$ON_ORIGIN" = no ] && echo "NOTE: $C is not on origin/$LINE yet — push the line before publishing." )
Next (RELEASE.md): the owner publishes — record + tag, push, GitHub (the own files; the base's release holds the rest),
R2 (the shared files copied server-side from the base's prefix), each verified, resumable:
  $QREPO/wasm64-build/import-release.sh publish $ID --release-dir $QREL --dry-run     # then without --dry-run
The manual fallback (none of publish's checks: no resume, no check of the base's assets, no SHA-256 or R2 verification):
  mkdir -p $QREPO/wasm64-build/releases && cp $QREL/release.json $QREPO/wasm64-build/releases/$ID.json
  git -C $QREPO add wasm64-build/releases/$ID.json && git -C $QREPO commit -m "release $ID"
  git -C $QREPO tag -a $ID -m "lean4-wasm64 $ID ($DIGEST)"
  # repository owner — the line and the tag first, then the bytes:
  $( [ "$(git -C "$REPO" symbolic-ref -q HEAD)" != "refs/heads/$LINE" ] && echo "git -C $QREPO push origin refs/tags/$ID      # a re-cut staged on a branch off its base: the tag alone" || echo "git -C $QREPO push --atomic origin $LINE $ID" )
  gh release create $ID --repo FawadHa1der/lean4 --draft --verify-tag --title "lean4-wasm64 $ID" --notes-file $QSIDE.release-notes.md   # the body publish writes
  gh release upload $ID --repo FawadHa1der/lean4 $QREL/tools/$TGZ $QREL/release.json $QREL/SHA256SUMS   # flat, by basename: the own files only
  gh release edit $ID --repo FawadHa1der/lean4 --tag $ID --verify-tag --draft=false
  # R2 (served layout, complete): the shared files copied server-side from the base's prefix (each keeps its
  # content type), then the own files, release.json last (js/formats/HOSTING.md):
  rclone copy $R2/$BASE_REC_ID/ $R2/$ID/ --files-from-raw $QSIDE.r2-objects.txt --immutable --s3-no-check-bucket --checksum --transfers 8
  rclone copy $R2/$BASE_REC_ID/ $R2/$ID/ --files-from-raw $QSIDE.r2-manifests.txt --immutable --s3-no-check-bucket --checksum
  rclone copy $QREL $R2/$ID/ --immutable --s3-no-check-bucket --checksum --filter '+ /tools/**' --filter '- *' --header-upload "Content-Type: application/octet-stream"
  rclone copy $QREL $R2/$ID/ --immutable --s3-no-check-bucket --checksum --filter '+ /SHA256SUMS' --filter '- *' --header-upload "Content-Type: application/json"
  rclone copy $QREL $R2/$ID/ --immutable --s3-no-check-bucket --checksum --filter '+ /release.json' --filter '- *' --header-upload "Content-Type: application/json"   # copy, not copyto: copyto ignores --immutable
EOF
}

# A runtime release by reference lean-<tag>-<kernel7>: its own runtime (the build dir --runtime names,
# gated there: GATE-PASSED), its own lean-lib (that build's lib/lean) and tools; every other file —
# the import-built packs, native64, the lists — is its base's. The guards refuse the known ways in
# which the shared packs would stop pairing with this runtime; they prove nothing more (RELEASE.md).
stage_runtime_by_reference() {
  pin_base
  [ -d "$R" ] || die "runtime build dir $R missing"
  R="$(cd "$R" && pwd)"
  runtime_identity
  on_line "$C"
  # ---------- the guards: this runtime may share the base's packs, native64 and lists ----------
  [ "$C" != "$BASE_K" ] \
    || die "$R is a build of the base's kernel ${BASE_K:0:10}: a tools re-cut keeps the runtime (--recut <n> without --runtime)"
  [ "${C:0:7}" != "${BASE_K:0:7}" ] \
    || die "kernel commit ${C:0:10} has the base's 7-hex prefix (${BASE_K:0:10}): its release id would be the base's, lean-$TAG-${C:0:7}"
  # the guards publish runs again on the record: ancestry, the Docker recipe, the olean format; then the drift
  DRIFT="$(node "$SBR" pairing "$BASE_REC_FILE" "$C")" \
    || die "the runtime at ${C:0:10} cannot share $BASE_REC_ID's packs, native64 and lists (reason above)"
  if [ -n "$DRIFT" ] && [ -z "$STDLIB_DRIFT" ]; then
    die "the stdlib's sources changed since the base's kernel ${BASE_K:0:10} ($(printf '%s\n' "$DRIFT" | wc -l | tr -d ' ') files, e.g. $(printf '%s\n' "$DRIFT" | head -3 | paste -sd ' ' -)): the shared packs' oleans of those modules would lag this runtime's library further than the base's notes record, and since PATCHES 0050 these sources also build the core's compiler (native stage1), so the shared core oleans and IR may not describe this runtime's compiled code in any core module, changed or not (a release by value compares the core's bytes; RELEASE.md: by value only). If that is harmless, say why: --stdlib-drift <note>, which is recorded in notes"
  elif [ -n "$DRIFT" ]; then
    NOTES+=("$STDLIB_DRIFT")
  elif [ -n "$STDLIB_DRIFT" ]; then
    die "none of the stdlib's sources changed since the base's kernel ${BASE_K:0:10}: drop --stdlib-drift" 2
  fi
  PATCH="$(patch_id_of "$C")" || die "the patch id of $C cannot be placed from PATCHES.md at HEAD (reason above)"
  K7="${C:0:7}"; ID="lean-$TAG-$K7"
  check_release_id "$V-$K7"
  say "runtime release by reference $ID of $BASE_REC_ID (${BASE_REC_DIGEST:0:23}…): kernel ${C:0:10} (patch $PATCH), runtime $R (gate ${CHECKS:-?} checks), tools $PKG_VERSION at ${TOOLS_COMMIT:0:10}, mirror $BASE_REC_DIR"
  clone_base
  # ---------- its own files, over the clones ----------
  say "== runtime"
  stage_runtime "$R" "$REL" "qed64-wasm64@${C:0:10} (upstream $TAG)"
  say "== lean-lib"
  # pack-set removes the cloned lean-lib manifest and parts first; lean-lib is the build's own
  # lib/lean (compiler wasm, no module list, closed over nothing): nothing outside $R is read
  node "$JS/pack-set.mjs" --build-dir "$R" --runtime-dir "$R" --out "$REL/profiles" --lean-version "$V" --only lean-lib --record "$OUT/$ID.pack-set.json" \
    || die "packing lean-lib from $R failed (above)"
  pack_tools
  say "gate: $R/GATE-PASSED (${C:0:10}, lean.wasm ${WASM_SHA:0:16}…), ${CHECKS:-?} checks — the build dir's gate, as for a release by value"

  write_and_verify "$C:$PATCH:$WASM_SHA"
  QREPO="$(shq "$REPO")"; QREL="$(shq "$REL")"

  cat <<EOF

Staged and verified: $REL   (digest $DIGEST)
A runtime release by reference of $BASE_REC_ID ($BASE_REC_DIGEST): its own files are runtime/, the lean-lib pack
(profiles/lean-lib.*), tools/$TGZ, release.json and SHA256SUMS; every other file release.json lists is $BASE_REC_ID's
(a GitHub asset of that release).
$( [ "$ON_ORIGIN" = no ] && echo "NOTE: $C is not on origin/$LINE yet — push the line before publishing." )
Next (RELEASE.md): the owner publishes — record + tag, push, GitHub (the own files; the base's release holds the rest),
R2 (the shared files copied server-side from the base's prefix, then the own files), each verified, resumable:
  $QREPO/wasm64-build/import-release.sh publish $ID --release-dir $QREL --dry-run     # then without --dry-run
EOF
}

[ -z "$STDLIB_DRIFT" ] || { [ -n "$BASE_REC_DIR" ] && [ -z "$RECUT" ]; } \
  || die "--stdlib-drift goes with --runtime <build dir> --base <mirror> (a runtime release by reference)" 2
if [ -n "$BASE_REC_DIR" ]; then
  [ -z "$RECUT" ] || [ -z "$R_GIVEN" ] \
    || die "--base with --runtime is a runtime release by reference, the first cut of its kernel commit: drop --recut (a tools re-cut keeps the base's runtime: --recut without --runtime)" 2
  [ -n "$RECUT" ] || [ -n "$R_GIVEN" ] || die "--base needs --recut <n> (a tools re-cut) or --runtime <build dir> (a runtime release by reference)" 2
  [ ${#BY_VALUE[@]} -eq 0 ] || die "--base excludes ${BY_VALUE[0]}: a release by reference takes every file and field it does not own from its base" 2
  [ ${#NOTES[@]} -gt 0 ] || die "--base needs at least one --note: what this release changes (the base's notes follow)" 2
  for n in "${NOTES[@]}"; do [ -n "$n" ] || die "--note needs a text" 2; done
  # QED64_BUILD_DIR, the import build dir and Docker are not read
  if [ -n "$RECUT" ]; then stage_tools_by_reference; else stage_runtime_by_reference; fi
  exit 0
fi

[ -d "$K" ] || die "import build dir $K missing"; [ -d "$R" ] || die "runtime build dir $R missing"
K="$(cd "$K" && pwd)"; R="$(cd "$R" && pwd)"
# a re-cut by value must reproduce the base release's runtime manifest byte for byte
[ -z "$RECUT" ] || [ -n "$MATCH_RUNTIME" ] || die "--recut needs --match-runtime <the base release's runtime/runtime-manifest.json>: a re-cut keeps the runtime" 2

# ---------- what is being released ----------
runtime_identity
on_line "$C"
PATCH="$(patch_id_of "$C")" || die "the patch id of $C cannot be placed from PATCHES.md at HEAD (reason above)"
K7="${C:0:7}"; ID="lean-$TAG-$K7${RECUT:+-r$RECUT}"
! git rev-parse -q --verify "refs/tags/$ID" >/dev/null || die "tag $ID exists: that release is cut and immutable (re-cut with --recut <n>)"
for f in native/NATIVE-COMMIT mathlib/MATHLIB-COMMIT; do hex40 "$K/$f" || die "$K/$f missing or not 40 hex"; done
NATIVE="$(tr -d ' \n\r' < "$K/native/NATIVE-COMMIT")"; MATHLIB="$(tr -d ' \n\r' < "$K/mathlib/MATHLIB-COMMIT")"
# which native compiler the import build dir ships: stage2 since 0050 (native64.sh writes NATIVE-STAGE),
# stage1 in an import build dir from before it. That core is stage0's, so it pairs (the core pairing,
# below) only with a runtime whose core stage0 compiled too, and from this line that is an unreleased
# build from before 0050 (0049 alone, K8 row 18): the docker guard below refuses every runtime built
# before 0049, e4ef493 included (an older release is re-cut from a branch off its record commit, RELEASE.md)
NS="$(tr -d ' \n\r' 2>/dev/null < "$K/native/NATIVE-STAGE" || echo stage1)"
case "$NS" in stage1|stage2) ;; *) die "$K/native/NATIVE-STAGE says '$NS'" ;; esac
[ -x "$K/native/$NS/bin/lean" ] || die "$K/native/$NS/bin/lean missing ($([ "$NS" = stage2 ] && echo "native64.sh $TAG stage2" || echo "an import build dir from before 0050: native64.sh $TAG from a checkout of ${NATIVE:0:10}"))"
git cat-file -e "$NATIVE^{commit}" 2>/dev/null || die "native commit $NATIVE is not in this repository"
[ -z "$(git status --porcelain -- wasm64-build/js wasm64-build/PATCHES.md)" ] || die "wasm64-build/js or PATCHES.md has uncommitted changes: the tools tarball and the patch id come from HEAD — commit them first"
TOOLS_COMMIT="$(git rev-parse HEAD)"
PKG_VERSION="$(node -p 'require(process.argv[1]).version' "$JS/package.json")"
[ "$PKG_VERSION" = "$V-$K7${RECUT:+-r$RECUT}" ] || die "wasm64-build/js/package.json version is $PKG_VERSION, the release needs $V-$K7${RECUT:+-r$RECUT} (bump and commit it first)"
# The docker block describes ONE image (js/formats/release.md): IMG and BASE_IMG are this script's
# own (the running file's), RECIPE the recipe the runtime was built from. Unchecked, a by-value
# staging of a runtime built on another base (a re-cut of a release built before an emsdk move,
# staged after it) would record this script's image beside that recipe. Git only: before Docker and
# before the first write. An empty RECIPE must stop here, or the read below would take the index's.
# The base alone no longer names the image: since 0049 two recipes share emscripten/emsdk:7.0.0 under
# two tags (qed64-toolchain:emsdk-7.0.0 for lean-v4.36.0-e4ef493, -0049 after it). So the recipe's
# Dockerfile, the image's only input (it has no COPY or ADD), must be HEAD's, the one IMG names. The
# Dockerfile, not all of docker-wasm64: configure-qed64.sh runs in the container, it is not baked in.
RECIPE="$(git log -1 --format=%H "$C" -- docker-wasm64)"
[ -n "$RECIPE" ] || die "no commit in ${C:0:10}'s history touches docker-wasm64: no toolchain recipe to record"
FROM_AT_RECIPE="$(git show "$RECIPE:docker-wasm64/Dockerfile" | awk '$1 == "FROM" && !n++ { print $2 }')" \
  || die "cannot read docker-wasm64/Dockerfile at ${RECIPE:0:10}"
[ "${FROM_AT_RECIPE%@*}" = "$BASE_IMG" ] \
  || die "kernel ${C:0:10} was built from the docker-wasm64 recipe at ${RECIPE:0:10} (FROM ${FROM_AT_RECIPE:-nothing}), but this script records $IMG on $BASE_IMG: stage it from a commit whose stage-release.sh names that recipe's image (an older release's re-cut: a branch off its record commit, RELEASE.md)"
git diff --quiet "$RECIPE" HEAD -- docker-wasm64/Dockerfile \
  || die "kernel ${C:0:10} was built from the docker-wasm64 recipe at ${RECIPE:0:10}, whose Dockerfile is not HEAD's, but this script records $IMG, the image of HEAD's Dockerfile: stage it from a commit whose stage-release.sh names that recipe's image (an older release's re-cut: a branch off its record commit, RELEASE.md)"
# native64, and the packs it compiles, come from the import build dir $K (native commit $NATIVE). When
# its recipe is not the runtime's (a runtime-only cut across an emsdk move), the record says so: the
# docker block is the runtime's. (By reference such a cut is refused: stage-by-reference.mjs.)
if ! git diff --quiet "$NATIVE" "$C" -- docker-wasm64; then
  NATIVE_RECIPE="$(git log -1 --format=%H "$NATIVE" -- docker-wasm64)"
  NATIVE_FROM=""
  [ -z "$NATIVE_RECIPE" ] || NATIVE_FROM="$(git show "$NATIVE_RECIPE:docker-wasm64/Dockerfile" | awk '$1 == "FROM" && !n++ { print $2 }')" || NATIVE_FROM=""
  NOTES+=("native64 (${NATIVE:0:10}) and the packs it compiled were built with the docker-wasm64 recipe at ${NATIVE_RECIPE:0:10} (FROM ${NATIVE_FROM:-unknown}), not the runtime's at ${RECIPE:0:10} (FROM $FROM_AT_RECIPE), which the docker block records")
  say "note: ${NOTES[${#NOTES[@]}-1]}"
fi
IMAGE_ID="$(docker image inspect "$IMG" --format '{{.Id}}' 2>/dev/null)" || die "toolchain image $IMG is not local (docker build docker-wasm64)"
BASE_DIGEST="$(docker image inspect "$BASE_IMG" --format '{{index .RepoDigests 0}}' 2>/dev/null)" || die "base image $BASE_IMG is not local: its digest is part of the release's identity"
BASE="$BASE_IMG@${BASE_DIGEST#*@}"
say "release $ID: kernel $C (patch $PATCH, gate ${CHECKS:-?} checks), runtime $R, packs/native64/lists $K"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"; REL="$OUT/$ID"   # only now: every refusal comes first
mkdir -p "$REL"
rm -f "$REL/release.json" "$REL/SHA256SUMS"   # derived; written again below

# ---------- runtime ----------
say "== runtime"
REV="$REVISION"
[ -n "$REV" ] || [ -z "$MATCH_RUNTIME" ] || REV="$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).sourceRevision' "$MATCH_RUNTIME")"
[ -n "$REV" ] || REV="qed64-wasm64@${C:0:10} (upstream $TAG)"
stage_runtime "$R" "$REL" "$REV"
if [ -n "$MATCH_RUNTIME" ]; then
  cmp -s "$REL/runtime/runtime-manifest.json" "$MATCH_RUNTIME" \
    || die "the staged runtime manifest differs from $MATCH_RUNTIME (sourceRevision, chunking or the binary): the per-build manifest name would get a second content"
  say "runtime manifest byte-identical to $MATCH_RUNTIME"
fi

# ---------- packs ----------
say "== packs"
mkdir -p "$REL/profiles"
# Each pack of js/packs.json is COPIED when a --packs-from dir holds its manifest (a served
# pack keeps its transport bytes, so caches and R2 objects stay valid) and PACKED otherwise.
# A pack packed by an earlier run is kept only if its fingerprint (definition, tools, build
# binary, source tree, Mathlib, module list, dependencies' fingerprints) is unchanged and every
# part is present. Either way it must come from the build packs.json names.
TO_PACK="$(node --input-type=module - "$JS" "$REL/profiles" "$OUT/$ID" "$K" "$R" "$V" "$NATIVE" "$MATHLIB" ${PACKS_FROM[@]+"${PACKS_FROM[@]}"} <<'JS'
import fs from "node:fs"; import path from "node:path"; import { createHash } from "node:crypto";
const [js, dest, base, K, R, V, NATIVE, MATHLIB, ...dirs] = process.argv.slice(2);
const defsPath = path.join(js, "packs.json");
const defs = JSON.parse(fs.readFileSync(defsPath, "utf8")).packs;
const commitOf = (dir) => fs.readFileSync(path.join(dir, "BUILT-COMMIT"), "utf8").trim();
const partsOf = (c) => c.pack.transport.parts.map((p) => path.posix.basename(new URL(p.url, "https://x/").pathname));
let packed = fs.existsSync(`${base}.packed.json`) ? JSON.parse(fs.readFileSync(`${base}.packed.json`, "utf8")).packs : [];
// a --packs-from dir must hold some pack of packs.json (checked before anything is copied)
const useless = dirs.filter((x) => !defs.some((d) => fs.existsSync(path.join(x, `${d.id}.manifest.json`))));
if (useless.length) throw new Error(`--packs-from ${useless.join(", ")}: holds no manifest of js/packs.json`);
const ids = new Set(defs.map((d) => d.id));
// nothing in profiles/ that no pack of packs.json owns
for (const f of fs.readdirSync(dest)) if (!ids.has(f.split(".")[0])) fs.rmSync(path.join(dest, f), { recursive: true, force: true });
// what a packed pack is made of: a pack from an earlier run is kept only if all of it is unchanged
const sha = (b) => createHash("sha256").update(b).digest("hex");
// all of the tools (any of them can change what a pack holds) …
const tools = sha(fs.readdirSync(js).filter((f) => f.endsWith(".mjs") || f === "packs.json").sort().map((f) => `${f}\0${sha(fs.readFileSync(path.join(js, f)))}`).join("\n"));
// … each build's binary, and the source tree's paths, sizes and mtimes
const tree = (root) => { const h = createHash("sha256");
  (function walk(d) { for (const e of fs.readdirSync(d, { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : 1))) {
    const q = path.join(d, e.name); if (e.isDirectory()) walk(q); else { const st = fs.lstatSync(q); h.update(`${path.relative(root, q)}\0${st.size}\0${st.mtimeMs}\n`); } } })(root);
  return h.digest("hex"); };
const wasmOf = (B) => sha(fs.readFileSync(path.join(B, "build", "stage1", "bin", "lean.wasm")));
const fingerprints = {};
const fingerprint = (d, B) => sha(JSON.stringify({ def: d, tools, build: commitOf(B), wasm: wasmOf(B), tree: tree(path.join(B, d.from)),
  native: NATIVE, mathlib: MATHLIB, V, list: d.modulesList ? sha(fs.readFileSync(path.join(K, d.modulesList))) : null,
  deps: (d.closedOver ?? []).map((id) => fingerprints[id] ?? null) }));
const copied = [], toPack = [];
for (const d of defs) {
  const B = d.build === "runtime" ? R : K;
  const compiler = d.compiler === "wasm" ? commitOf(B) : NATIVE;
  fingerprints[d.id] = fingerprint(d, B);
  const dir = dirs.find((x) => fs.existsSync(path.join(x, `${d.id}.manifest.json`)));
  if (!dir) {
    const prev = packed.find((p) => p.id === d.id);
    const mf = path.join(dest, `${d.id}.manifest.json`);
    const done = prev && prev.fingerprint === fingerprints[d.id] && prev.buildDir === B && fs.existsSync(mf)
      && partsOf(JSON.parse(fs.readFileSync(mf, "utf8")).content).every((f) => fs.existsSync(path.join(dest, f)));
    if (done) console.error(`${d.id}: kept from an earlier run (same definition, tools, build binary, source tree, Mathlib, module list and dependencies)`); else toPack.push(d.id);
    continue;
  }
  const mf = path.join(dir, `${d.id}.manifest.json`);
  const c = JSON.parse(fs.readFileSync(mf, "utf8")).content;
  const bc = commitOf(B);
  if (c.lean.version !== V) throw new Error(`${mf}: Lean ${c.lean.version}, releasing ${V}`);
  if (c.lean.gitRevision !== bc.slice(0, 12)) throw new Error(`${mf}: gitRevision ${c.lean.gitRevision}, but packs.json cuts ${d.id} from ${B} (${bc.slice(0, 12)})`);
  for (const f of fs.readdirSync(dest)) if (f.startsWith(`${d.id}.`)) fs.rmSync(path.join(dest, f)); // nothing stale
  const files = [`${d.id}.manifest.json`, ...partsOf(c)];
  // a clone where the filesystem can (APFS, btrfs, XFS), a copy elsewhere
  for (const f of files) fs.copyFileSync(path.join(dir, f), path.join(dest, f), fs.constants.COPYFILE_FICLONE);
  packed = packed.filter((p) => p.id !== d.id); // copied now: no packed record may claim these bytes
  copied.push({ id: d.id, build: d.build, buildDir: B, compiler,
    ...(d.compiler === "native64" ? { mathlib: { commit: MATHLIB } } : {}),
    release: c.release, modules: Object.keys(c.modules).length, rawSha256: c.pack.digest.replace(/^sha256:/, ""), copiedFrom: dir });
  console.error(`${d.id}: manifest + ${files.length - 1} parts copied from ${dir}`);
}
for (const x of dirs.filter((x) => !copied.some((c) => c.copiedFrom === x))) console.error(`note: every manifest in --packs-from ${x} was taken from an earlier --packs-from`);
// packs about to be packed lose their old records first (a failed pack-set must not leave them claimable)
packed = packed.filter((p) => !toPack.includes(p.id));
fs.writeFileSync(`${base}.packed.json`, JSON.stringify({ packs: packed }, null, 2) + "\n");
fs.writeFileSync(`${base}.copied.json`, JSON.stringify({ packs: copied }, null, 2) + "\n");
fs.writeFileSync(`${base}.fingerprints.json`, JSON.stringify(fingerprints, null, 2) + "\n");
console.log(toPack.join(","));
JS
)"
if [ -n "$TO_PACK" ]; then
  node "$JS/pack-set.mjs" --build-dir "$K" --runtime-dir "$R" --out "$REL/profiles" --lean-version "$V" \
    --only "$TO_PACK" --record "$OUT/$ID.packed.json.new"
  # merge with the packs an earlier run kept
  node -e '
    const fs = require("fs"); const [prev, next, fps] = process.argv.slice(1);
    const old = fs.existsSync(prev) ? JSON.parse(fs.readFileSync(prev, "utf8")).packs : [];
    const fingerprints = JSON.parse(fs.readFileSync(fps, "utf8"));
    const fresh = JSON.parse(fs.readFileSync(next, "utf8")).packs.map((p) => ({ ...p, fingerprint: fingerprints[p.id] }));
    const ids = new Set(fresh.map((p) => p.id));
    fs.writeFileSync(prev, JSON.stringify({ packs: [...old.filter((p) => !ids.has(p.id)), ...fresh] }, null, 2) + "\n");
    fs.rmSync(next);' "$OUT/$ID.packed.json" "$OUT/$ID.packed.json.new" "$OUT/$ID.fingerprints.json"
fi
# one record, in packs.json order
node -e '
  const fs = require("fs"); const [defs, base] = process.argv.slice(1);
  const all = ["copied", "packed"].flatMap((k) => fs.existsSync(`${base}.${k}.json`) ? JSON.parse(fs.readFileSync(`${base}.${k}.json`, "utf8")).packs : []);
  const order = JSON.parse(fs.readFileSync(defs, "utf8")).packs.map((d) => d.id);
  const packs = order.map((id) => { const p = all.find((x) => x.id === id); if (!p) throw new Error(`no record for ${id}`); return p; });
  fs.writeFileSync(`${base}.pack-set.json`, JSON.stringify({ packs }, null, 2) + "\n");' "$JS/packs.json" "$OUT/$ID"

# ---------- the core's pairing (0050) ----------
# lean.wasm runs compiled code for every core module (Init, Std, Lean, Lake): C its build generated with
# its core. Every core file a pack ships, and native64's core and generated C, must be that build's own
# (sha256), or the browser binds IR to code it does not describe, and Mathlib is compiled against another
# core: never stage2 oleans beside a stage0-compiled lean.wasm, or the reverse. Strict, no override: a
# runtime whose core is not the packs' ships its own native64 and Mathlib. Before native64's tarball.
say "== core pairing"
python3 -I "$REPO/wasm64-build/core-pairing.py" release --runtime "$R/build/stage1" --native "$K/native/$NS" --profiles "$REL/profiles" \
  || die "the packs or native64 do not pair with $R's lean.wasm (above): a runtime whose core differs from theirs (its stdlib sources, or the native stage1 that compiled it, changed) needs its own native64 stage2 and Mathlib (RELEASE-PIPELINE.md, \"A kernel-only fix\")"

# ---------- native64 ----------
say "== native64"
mkdir -p "$REL/native64"
MTIME="$(git show -s --format=%ct "$NATIVE")"
# the tree's fingerprint: every file's path, size and mtime (a rebuild at the same commit changes it)
TREE="$(node -e '
  const fs = require("fs"), path = require("path"), h = require("crypto").createHash("sha256");
  const root = process.argv[1];
  (function walk(d) { for (const e of fs.readdirSync(d, { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : 1))) {
    const p = path.join(d, e.name); const st = fs.lstatSync(p);
    if (e.isDirectory()) walk(p); else h.update(`${path.relative(root, p)}\0${st.size}\0${st.mtimeMs}\n`);
  } })(root);
  console.log(h.digest("hex"));' "$K/native/$NS")"
STAMP="native=$NATIVE tree=$TREE mtime=$MTIME image=$IMAGE_ID"
if [ ! -s "$REL/native64/native64.tar.gz" ] || [ "$(cat "$OUT/$ID.native64.stamp" 2>/dev/null)" != "$STAMP" ]; then
  rm -f "$REL/native64/native64.tar.gz" "$OUT/$ID.native64.stamp"
  # GNU tar in the toolchain image: sorted names, one mtime (the native commit's), numeric
  # root ownership, gzip -n — the tarball depends on the tree's bytes only. bin, include,
  # share and all of lib/lean (the static archives are native aarch64; the shipped leanc
  # defaults to emcc, so a native link needs LEAN_CC=gcc). Then a smoke, one command per
  # line so set -e sees each: unpack fresh, run lean, elaborate a file against its own Init.
  DOCKER_USER_ARGS=()
  if [ "$(uname -s)" = "Linux" ]; then
    DOCKER_USER_ARGS=(-u "$(id -u):$(id -g)" -e HOME=/tmp/qed64-home)
  fi
  docker run --rm "${DOCKER_USER_ARGS[@]}" -e PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    -v "$K/native/$NS":/n:ro -v "$REL/native64":/o "$IMG" bash -c "
      set -euo pipefail; export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
      cd /n && tar --sort=name --mtime=@$MTIME --owner=0 --group=0 --numeric-owner --format=gnu \
        -cf - bin include share lib/lean | gzip -n -9 > /o/native64.tar.gz.partial
      mkdir -p /tmp/t && tar -xzf /o/native64.tar.gz.partial -C /tmp/t
      printf 'theorem two : 1 + 1 = 2 := rfl\n#eval Lean.versionString\n' > /tmp/x.lean
      /tmp/t/bin/lean --version
      /tmp/t/bin/lean /tmp/x.lean
      mv /o/native64.tar.gz.partial /o/native64.tar.gz"
  printf '%s' "$STAMP" > "$OUT/$ID.native64.stamp"
else
  say "native64.tar.gz kept (same native commit, tree contents and image)"
fi
NBYTES="$(size_of "$REL/native64/native64.tar.gz")"
[ "$NBYTES" -lt 2000000000 ] || die "native64.tar.gz is $NBYTES bytes: a GitHub release asset must stay under 2 GiB"
say "native64.tar.gz: $NBYTES bytes"
IMG_ARCH="$(docker image inspect "$IMG" --format '{{.Architecture}}' 2>/dev/null || uname -m)"
case "$IMG_ARCH" in
  arm64|aarch64) NATIVE_ARCH="aarch64" ;;
  amd64|x86_64) NATIVE_ARCH="x86_64" ;;
  *) NATIVE_ARCH="$IMG_ARCH" ;;
esac

# ---------- lists ----------
rm -rf "$REL/lists"; mkdir -p "$REL/lists"
for f in essential-modules.txt extra-modules.txt rest-modules.txt essential-selection.json extra-selection.json rest-selection.json; do
  if [ -f "$K/mathlib/$f" ]; then cp -p "$K/mathlib/$f" "$REL/lists/"; fi
done

# ---------- tools (always from the committed tree at HEAD) ----------
say "== tools"
rm -rf "$REL/tools"; mkdir -p "$REL/tools"
TGZ="lean4-wasm64-$PKG_VERSION.tgz"
(cd "$JS" && npm pack --silent --pack-destination "$REL/tools" >/dev/null)
[ -s "$REL/tools/$TGZ" ] || die "npm pack did not produce tools/$TGZ"

# ---------- release.json ----------
say "== release.json"
CONFIG="$OUT/$ID.config.json"
node --input-type=module - "$CONFIG" "$OUT/$ID.pack-set.json" "$REL/lists" ${NOTES[@]+"${NOTES[@]}"} <<EOF
import fs from "node:fs";
const [config, packSet, listsDir, ...notes] = process.argv.slice(2);
const lists = fs.readdirSync(listsDir);
const modules = Object.fromEntries(lists.filter((f) => f.endsWith("-modules.txt")).map((f) => [f.replace(/-modules\.txt$/, ""), "lists/" + f]));
fs.writeFileSync(config, JSON.stringify({
  upstreamTag: "$TAG", kernelCommit: "$C", kernelPatch: "$PATCH", ${RECUT:+recut: $RECUT,}
  leanVersion: "$V",
  gate: { commit: "$C", wasmSha256: "$WASM_SHA", checks: ${CHECKS:-null} },
  packs: JSON.parse(fs.readFileSync(packSet, "utf8")).packs.map(({ id, compiler, mathlib, copiedFrom }) => ({ id, compiler,
    ...(mathlib ? { mathlib: { ...mathlib, tag: "$TAG" } } : {}),
    ...(copiedFrom ? { note: "transport copied from served bytes, not re-packed" } : {}) })),
  native64: { commit: "$NATIVE", os: "linux", arch: "$NATIVE_ARCH", tar: "native64/native64.tar.gz" },
  docker: { tag: "$IMG", recipeCommit: "$RECIPE", imageId: "$IMAGE_ID", base: "$BASE" },
  mathlib: { commit: "$MATHLIB", tag: "$TAG" },
  modules,
  hosting: {
    layout: "served",
    mount: { "/runtime/": "runtime/", "/profiles/": "profiles/" },
    siteOwned: ["/profiles/index.json", "/snapshots/"],
    crossOriginIsolation: { coop: "same-origin", coep: "require-corp", corp: "same-origin" },
    contentEncoding: "identity on *.part-NNN",
    spec: "wasm64-build/js/formats/HOSTING.md",
  },
  tools: { package: "lean4-wasm64", version: "$PKG_VERSION", tgz: "tools/$TGZ", commit: "$TOOLS_COMMIT" },
  notes,
}, null, 2) + "\n");
EOF
node "$JS/release.mjs" --release "$REL" --config "$CONFIG"
if ! node "$JS/verify-release.mjs" --release "$REL" --deep --json "$OUT/$ID.verify.json" > "$OUT/$ID.verify.log"; then
  grep -E "^FAIL" "$OUT/$ID.verify.log" | head -20 >&2 || true
  rm -f "$REL/release.json" "$REL/SHA256SUMS"
  die "verify-release failed ($OUT/$ID.verify.log); release.json removed — fix and re-run"
fi
tail -1 "$OUT/$ID.verify.log"
DIGEST="$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).digest' "$REL/release.json")"
# the paths of the printed commands, shell-quoted: each line runs as printed
QREPO="$(shq "$REPO")"; QREL="$(shq "$REL")"

cat <<EOF

Staged and verified: $REL   (digest $DIGEST)
$( [ "$ON_ORIGIN" = no ] && echo "NOTE: $C is not on origin/$LINE yet — push the line before publishing." )
Next (RELEASE.md): the owner publishes — record + tag, push, GitHub, R2, each verified, resumable:
  $QREPO/wasm64-build/import-release.sh publish $ID --release-dir $QREL --dry-run     # then without --dry-run
The manual fallback (none of publish's checks: no resume, no SHA-256 or R2 verification):
  mkdir -p $QREPO/wasm64-build/releases && cp $QREL/release.json $QREPO/wasm64-build/releases/$ID.json
  git -C $QREPO add wasm64-build/releases/$ID.json && git -C $QREPO commit -m "release $ID"
  git -C $QREPO tag -a $ID -m "lean4-wasm64 $ID ($DIGEST)"
  # repository owner — the line and the tag first, then the bytes:
  $( [ -n "$RECUT" ] && [ "$(git -C "$REPO" symbolic-ref -q HEAD)" != "refs/heads/$LINE" ] && echo "git -C $QREPO push origin refs/tags/$ID      # a re-cut staged on a branch off its base: the tag alone" || echo "git -C $QREPO push --atomic origin $LINE $ID" )
  gh release create $ID --repo FawadHa1der/lean4 --draft --verify-tag --title "lean4-wasm64 $ID" --notes "Toolchain release $ID. Pin: --id $ID --digest $DIGEST. Contents and digests: release.json"
  (cd $QREL && find . -type f | sed 's|^\./||' | xargs -n 25 gh release upload $ID --repo FawadHa1der/lean4)   # flat, by basename
  gh release edit $ID --repo FawadHa1der/lean4 --tag $ID --verify-tag --draft=false
  # R2 (served layout; objects, then manifests, then release.json — js/formats/HOSTING.md):
  rclone copy $QREL qed64-r2:qed64-artifacts/lean4-wasm64/$ID/ --immutable --s3-no-check-bucket --checksum --filter '- *.json' --filter '- SHA256SUMS' --header-upload "Content-Type: application/octet-stream" --transfers 4 --s3-chunk-size 64M
  rclone copy $QREL qed64-r2:qed64-artifacts/lean4-wasm64/$ID/ --immutable --s3-no-check-bucket --checksum --filter '- /release.json' --filter '+ *.json' --filter '+ /SHA256SUMS' --filter '- *' --header-upload "Content-Type: application/json"
  rclone copy $QREL qed64-r2:qed64-artifacts/lean4-wasm64/$ID/ --immutable --s3-no-check-bucket --checksum --filter '+ /release.json' --filter '- *' --header-upload "Content-Type: application/json"   # copy, not copyto: copyto ignores --immutable
EOF
