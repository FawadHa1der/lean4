# wasm64 kernel build (branch `qed64-wasm64`)

This branch is Lean 4 (base: cauli/lean4 `reinstate-wasm` @ 5732b84 — the
original Emscripten/Memory64 enablement; upstream stable releases are merged
in, v4.36.0 the latest) plus the QED64 patch series that
makes the compiler + language server run **inside a browser tab**: the
resident language server over a shared-memory stdin ring,
compacted-environment snapshot save/load, covering-environment header
resolution, legacy-olean tolerance for the lean4game ecosystem, and the
Emscripten survival fixes underneath them (`EMBED-RUNTIME.md` is the
embedding contract).
`PATCHES.md` documents every patch; the git history of this branch IS the
series (the former mail-patch files are retired).

## Build

Requires Docker (image builds from `../docker-wasm64`, emsdk 7.0.0) and
at least 10 GB of memory in the Docker VM. Since patch 0039 the host writes into the build tree
the container made (the native-symbol table, `lib/temp`): Docker Desktop and
rootless Docker map it to the host user; under rootful Docker on Linux it is
root's, and `build.sh` stops before writing, saying so.

    wasm64-build/native64.sh <tag> stage1              # first, with the same QED64_BUILD_DIR: the core's compiler
    wasm64-build/build.sh                              # full build (QED64_BUILD_DIR, default a sibling dir)
    wasm64-build/import-release.sh gate-dir <build dir> # the release gate; writes GATE-PASSED

The gate must pass before any artifact is used: numBits=64, proof smoke,
error smoke, module-semantics probes, the task storm, and THE PARSE GATE
(garbage input must diagnose, not succeed). Since patch 0039 it also checks the
runtime's files against the JavaScript export contract and the glue internals
hosts reach into, and the native-symbol table at work.

The link writes `build/stage1/bin/lean.js.symbols` (`index:name` of every wasm
function), which stays in the build tree: since 0039 the module exports only the
JavaScript contract and its raw export names are minified, so a
`wasm-function[N]` in a trace or a profile is named from this map (with
`EMSCRIPTEN_DEBUG=ON`'s `--profiling-funcs` the binary carries the names
itself). `LEAN_WASM_SYMTAB_TRACE` (EMBED-RUNTIME.md §3.1) prints the IR
interpreter's native-symbol lookups, e.g. `LEAN_WASM_SYMTAB_TRACE=miss:
lean4-wasm64 run …` for every name it did not find natively.
`stack-margin.mjs`, which measured the stack margins `PATCHES.md` records, left
the repository on 2026-11-01 (its last version is in git at `66e4f0c431`).

Outputs: `build/stage1/bin/lean.{js,wasm}` (the browser runtime) and its
`lib/lean`. `native64.sh` builds the same sources as a native linux compiler,
in two passes (PATCHES 0050): `stage1` before `build.sh` (the compiler of the
runtime's core library, a stage2 core as upstream ships), `stage2` after it
(`native/stage2`, whose core must be the runtime's byte for byte) — the
compiler that writes every Mathlib olean the runtime loads; `mathlib-tree.sh`
builds Mathlib with it. An upstream release goes through all of it:
`RELEASE-PIPELINE.md`.

## Releases

Gated builds are published as versioned, checksummed releases
(`lean-v4.36.0-8143729`): runtime, library packs, the native compiler, module
lists and the `lean4-wasm64` tools, as a GitHub Release and an R2 prefix.
Apps pin a release instead of a build directory. `RELEASE.md` is the process;
`js/formats/` the specification; `EMBED-RUNTIME.md` the runtime's embedding
ABI; `js/` the tools (installed from a release's `tools/` tarball: `npx lean4-wasm64 fetch|verify|run|…`).

## Consumers

- **QED64 / Lean playground** (`wasm64-lean-fable/qed64`): serves the runtime
  and environment snapshots it bakes from the lean-core + mathlib-essential
  packs (binary-paired to the exact runtime — rebake after every runtime
  change). Its pages read no pack since 2026-11.
- **wasm64-lean4game**: game snapshots on the line's runtime (the release it
  pins: its `wasm/lean4-wasm64-release.json`), compiled and baked against the
  packs, mathlib-game-extra included.
- **widgets showcase**: QED64's runtime and packs under its own origin.

One branch serves every app deliberately: app-specific behavior is gated at
runtime (e.g. the legacy-olean tolerance is wasm-target/env-var scoped), never
by kernel forks.
