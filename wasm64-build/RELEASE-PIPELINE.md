# Importing an upstream Lean release, end to end

What happens between "leanprover/lean4 tagged vX.Y.Z" and "both apps serve it".
The kernel line (`qed64-wasm64`) is the root of the dependency chain; each app
owns the lanes inside its own repository. This file is the map and the order.

```
 upstream tag vX.Y.Z ─┐
 Mathlib   tag vX.Y.Z ─┤   (watch: both must exist)
                       ▼
 [K1] import   merge the tag on import/vX.Y.Z            import-release.sh import   ── judgment: conflicts
 [K2] drift    review files both sides changed           import-release.sh drift    ── judgment: review
      delta    merge = the tag + the line's own edits?   import-release.sh delta    ── judgment: account for each; again before accept
 [K3] build    native64 pass 1 (native stage0 + stage1), import-release.sh build    ~20 min + ~15–30 min cold
               then wasm64 in Docker, its core compiled  (native64.sh <tag> stage1 + build.sh; less warm)
               by that stage1 (no stage0 there)
 [K4] gate     numBits / proof / error / PARSE / resident import-release.sh gate     ~35–45 min
 [K5] native64 pass 2: stage2, the core again by [K3]'s  native64.sh <tag> stage2   ~12 min
               stage1; = the wasm core (bytes, C)?
               exports = official's?                     ── judgment: a new allowlist entry
 [K6] mathlib  Mathlib@vX.Y.Z with [K5]'s stage2 (only)  mathlib-tree.sh            ~2.5–3 h (all of Mathlib)
 [K7] release  stage + record + verify lean-vX.Y.Z-<k7>  import-release.sh release  ~20 min (RELEASE.md)
                       ▼
 [Q]  QED64        adopt-release.sh: fetch → umbrella → both bakes → promote (isolated tree) → test pyramid
 [G]  lean4game    re-pin → build-from-source.sh (preflight,release,trees,games,bake,bundle) → cypress
                       ▼
 [S]  SHIP GATE — run by the repository owner, never by the pipeline:
        import-release.sh publish <id> (record + tag, atomic push, GitHub, R2, each verified),
        then per app: upload-artifacts.sh, git push (the push is the deploy)
```

Everything up to [S] is local and reversible. Nothing before [S] pushes, uploads
or deploys; in [S] the owner does: `publish`, then each app's upload and push.

## Why a merge, and why a tag

The line is real git history on top of upstream, so an import is
`git merge vX.Y.Z` on a branch `import/vX.Y.Z` cut from `qed64-wasm64`.
Merging (not rebasing) keeps every published commit id valid — both apps pin
the kernel by commit and refuse a pin that is not on `origin/qed64-wasm64`.
Stable tags live on upstream's `releases/vX.Y.0` branches, not on `master`,
and the merge base is on master. Merging the next tag therefore re-merges the
previous tag's release branch. A backport that master still holds unchanged
resolves as identical changes. A backport that master reworked, and
release-only commits (version lines, checker pins, CI), either conflict or are
kept silently where master's side looks unchanged (see the Delta check below).
`rerere` is switched on so a resolution is remembered.
Only stable tags are imported: Mathlib and Batteries tag each stable Lean
release, and the apps need all three at the same version.

`stage0/` is upstream's bootstrap compiler and is never merged: the import
takes the tag's `stage0/` whole, files it dropped included. The line keeps no
edits there. Its stage0 is built natively (64-bit), and v4.36.0's build
confirmed that upstream's stage0 builds the line as it is. The two
pointer-width gates the line used to re-apply (`stage0-line-edits.patch`)
changed only a native 32-bit build.

## Judgment points (where automation stops)

1. **Conflicts** — `import` exits 20 and leaves the merge in the tree. v4.34.0
   had five single-hunk conflicts; see that merge commit's message for the
   reasoning pattern (take upstream's structure, keep the port's behaviour
   under `LEAN_EMSCRIPTEN`). Once the merge is committed, `drift` and `delta`
   come before the first build. After a clean merge `run` stops for them
   (exit 21, both lists printed). On conflicts it stops with 20 and prints
   neither: commit the merge, run both by hand (the CONFLICTS message names
   them), then `run` again, which prints `delta`, not `drift`, and goes on to
   build and gate.
2. **Drift review** — `drift` lists files changed on both sides. A clean
   textual merge proves nothing: upstream may have added a second code path
   that bypasses a wasm guard, renamed something a patch calls, or moved the
   logic a hook sat in. Review at least `Lean/Server/FileWorker.lean`
   (`setupImports`, the resident resolver), `Lean/Language/Lean.lean`,
   `Lean/Environment.lean` + `Lean/Elab/Import.lean` (legacy-import tolerance,
   `irPhases`), `library/module.cpp` (non-mmap read path), `runtime/io.cpp`
   (stdin ring), `util/shell.cpp` (no second thread under Emscripten).
   **Delta check** — content that merges cleanly can also be stale. Stable
   tags sit on release branches and the merge base is on master, so git's
   merge keeps the previous tag's release-branch copies wherever master's
   side looks unchanged. At v4.36.0, git's merge (before resolution) kept
   `src/LeanExport/Json.lean`, which #15577 (v4.35.0's backport of #15542)
   added. A clean hunk of the conflicted `Parse.lean` still imported it, and
   the conflict resolution removed it. The merge also kept v4.35.0's three
   checker pins in clean hunks of the conflicted `src/CMakeLists.txt`, which
   the drift review found. The build and the gate cannot see the pins
   (`if(NOT Emscripten)`, `EXCLUDE_FROM_ALL`), and neither ever ran on the
   stale module. `delta <tag> [<rev>]` redoes the merge with the previous tag
   as its base, so a release-branch copy cannot win: `git merge-tree` of the
   tag and the line before the merge, path by path, in a throwaway object
   store (it adds no object to the repository; git may refresh the timestamps
   of objects or packs the merge recomputes). It lists every path outside
   stage0 where `<rev>` (default `import/<tag>`) differs from that result,
   mode and type included: `CONFLICT` where that merge conflicts (always
   listed: review the resolution), `DEVIATES` where the line had changed the
   path since the previous tag, `NOT-TAG` where it had not (the tag's file
   was due). A path neither tag has is the line's own: what commits after the
   merge do to it is not delta's business, but a path the merge commit itself
   added or dropped is (`LINE-ONLY`: git moves a line-only file into a
   directory upstream renamed, or a conflict's side file was committed). Run
   it as soon as the merge is committed, before the first build: an entry in
   what the build reads (`SRC_PATHS` in `import-release.sh`) fixed after a
   build costs a rebuild (since 0050 of the whole core: point 3) and a re-gate
   (`run` stops there after the merge, clean or not). Run it again before
   `accept`, when every remaining entry needs a reason, in the merge message
   or a fix commit. On v4.36.0's merge
   commit (84d5308b24) it lists the two CI workflows (`CONFLICT`, resolved in
   the merge) and `src/CMakeLists.txt` (`DEVIATES`: the pins, fixed in
   eb79d44655); at the import branch's tip `src/Lean/Shell.lean` (`DEVIATES`:
   the post-merge fix ec93e29a6a) takes the pins' place. On git's unresolved
   merge it also lists the three LeanExport files (`NOT-TAG`).
3. **Build breaks / gate failures** — fix on the import branch as ordinary
   commits on top of the merge. Never amend the merge once anyone has seen it.
   Since 0050 a fix under `src` or `stage0` changes native stage1, the core's
   compiler: `build` rebuilds it, and `build.sh` then refuses the build dir's
   core, which Lake would replay (`PREV-STAGE`; its message is in the build
   log). Remove `<build dir>/build/stage1/lib` (Lake's outputs and traces live
   under it) before running `build` again: the core is compiled whole (~15–20 min more).
4. **Exports** — what the IR interpreter resolves by name (every boxed wrapper,
   all-object function without one, `@[export]` function, module initializer
   and constant cell; `gen-exports.py` says why each is there) is not exported
   since patch 0039: it is a table generated from the build's own C and the
   archives the link uses, cross-checked against each other (the build fails if
   they disagree, if a category falls below its floor, or if the link binds a
   table entry to a signature-mismatch stub or leaves it undefined —
   `check-link.py`). New upstream modules are covered without anyone
   remembering to. What needs a human is the *JavaScript contract*,
   `src/emscripten-exports.seed.txt`: the names hosts call, one per line with
   its callers. When upstream removes an `@[export lean_*]` the generator drops
   the name loudly instead of failing the link — confirm no JS/worker caller
   used it, then delete it from the seed; adding a name means a host calls it.
   Before a release that changes the seed or the glue, run
   `node wasm64-build/js/exports-audit.mjs --glue <the new lean.js> <consumer
   trees>` over QED64, lean4game, the widgets showcase and the proof sheets. It
   fails on an UNKNOWN export (neither in the contract nor a glue built-in S6
   guards), an UNGUARDED glue global (reached by name, declared by the glue,
   not guarded by S6) and a BARE read of a name that exists on `Module` only
   (since emsdk 7: `getValue`, `setValue`, `ccall`, `stringToNewUTF8` and every
   export but four). A BARE read is one in code, comments and strings left out:
   such a name read off the global scope (`self.X`, `globalThis["X"]`) or in
   `typeof X`, an export named bare (`_free(p)`), or one of the four methods
   named bare in a file whose code names `Module`, `importScripts` or `FS`. It
   must report every name covered, but for one known and dead reach-in,
   `globalThis.Module.HEAPU8` in QED64's resident probe and the proof sheets'
   browser check (PATCHES.md, 0039). It never fails on a `PThread`, `TTY` or
   `FS` member, but marks each one the new glue's text never names
   "(not in --glue)" (`FS.filesystems` on emsdk 7): a human judges every mark.
   Some are noise: `PT.` also matches minified third-party code such as
   Monaco's, and `PThread.runningWorkers` and `PThread.finishedThreads` are
   absent from emsdk 6.0.5's glue too. `link-undefined-allowlist.txt` is
   calibrated (from the first 0039 link: empty): a link that leaves a symbol
   undefined fails until the name is reviewed and added there.
5. **Library ports** — game patches in lean4game were validated against one
   Mathlib commit; expect a re-port pass per bump. Moved modules are the usual
   churn: rewrite imports to the new names rather than rely on shims (the
   deprecation warning renders to players).

## Kernel side

```sh
wasm64-build/import-release.sh watch            # 0 up to date · 10 ready · 11 waiting for Mathlib/Batteries
wasm64-build/import-release.sh import v4.34.0   # exit 20 on conflicts: resolve them, then commit the merge
wasm64-build/import-release.sh drift v4.34.0    # review each file both sides changed
wasm64-build/import-release.sh delta v4.34.0    # before the first build: each listed path needs a reason or a fix
wasm64-build/import-release.sh build v4.34.0    # native64.sh v4.34.0 stage1, then build.sh (~35–50 min cold)
wasm64-build/import-release.sh gate v4.34.0     # ~35–45 min
wasm64-build/import-release.sh run v4.34.0      # or in two goes: import, then stop before the build (exit 20 on
                                                #   conflicts; 21 after a clean merge, with drift's and delta's
                                                #   lists). Merge committed, lists accounted for: run again,
                                                #   delta (prints) → build → gate; stops on a build break or a
                                                #   gate failure
python3 wasm64-build/core-exports.py official v4.34.0  # once per import, before stage2: the official toolchain (elan's,
                                                #   run by path), then review core-exports/allow.txt; commit the TSV
wasm64-build/native64.sh v4.34.0 stage2         # after build: the compiler that writes every shipped olean
wasm64-build/mathlib-tree.sh v4.34.0            # Mathlib@v4.34.0 → <build dir>/mathlib/{essential,extra,rest}-tree
wasm64-build/import-release.sh delta v4.34.0    # again before accept: every remaining entry needs its reason
wasm64-build/import-release.sh accept v4.34.0   # LOCAL fast-forward of qed64-wasm64; prints the push command
wasm64-build/import-release.sh release v4.34.0  # stage + verify the release; prints record/tag/publish commands
```

The release (`RELEASE.md`) is what the apps consume: runtime chunks, the
five packs of `js/packs.json` (`lean-core`, `mathlib-essential` and
`mathlib-game-extra`, whose cut moved here from QED64's `import-packs.sh` with
the same mounts, roots and release strings, `mathlib-essential` gaining five
roots at v4.36.0; `mathlib-rest`, the rest of Mathlib, since PATCHES 0050; and
`lean-lib`, the runtime build's own `lib/lean`, for Node), the native compiler,
module lists and the `lean4-wasm64` tools, each byte under a digest in
`release.json`.

`mathlib-tree.sh` builds one Lake workspace and stages three trees:
`essential-tree` = import closure of the profile roots (`mathlib-essential`'s
`roots` in `js/packs.json`: three, and since v4.36.0 eight) + `CORE_ROOTS`
(`Lean Std` — module-system Mathlib no longer pulls the core umbrellas in, and
`import Lean` must keep resolving) minus `Init.*`; `extra-tree` = closure of
the games' roots (`mathlib-extra-roots.txt`: since v4.36.0 lean4game's
generated `wasm/mathlib-roots.txt`, copied byte for byte, with who imports
each; see below) minus essential, an additive pack the games mount
(`mathlib-game-extra`); `rest-tree` = closure of `mathlib-rest`'s roots (the
`Mathlib` umbrella) minus essential and extra: the rest of Mathlib
(`mathlib-rest`), built by a `lake build` of its own after the other two.
`lean-core` and the three Mathlib packs hold all of Mathlib: at v4.36.0, 668 +
4,526 + 746 + 5,605 = 11,545 modules, of which `import Mathlib` loads 11,125
(its closure, Init included); the other 420 are in essential: `Lean` and 416
`Lean.*` modules that only its `Lean` root brings in (for `import Lean`), and 3
`ImportGraph` shims. Essential and extra get the `deprecated_module` shims
whose target is already inside them (`mathlib-select.py`): Mathlib moves
modules and leaves the old name as a shim nothing imports, so a closure never
contains one, and without them every file written against a pre-move name is
refused where stock Lean only warns (v4.34.0: 80 + 4 shims added, 72 skipped,
listed in `shims-skipped.txt`; `*-selection.json` carries `deprecatedShims`).
`Mathlib.lean` imports every Mathlib shim, so the rest tree holds the others
(v4.36.0: none skipped). Essential and extra, shims included, are selected
exactly as without the rest roots, so their module lists do not change with it;
and every `.lean` under `Mathlib/` must be in a tier, or the selection is
refused (a stale `Mathlib.lean`). Names whose shim upstream already deleted
stay gone. `SELECT_ONLY=1` re-runs the selection over an existing build in
seconds; `MATHLIB_REST_ROOTS=` (empty) skips the whole-Mathlib build and the
rest tree, for a trial or a release without `mathlib-rest` (then remove it from
`js/packs.json`). `pack-set.mjs` records
`js/packs.json`'s roots in the pack's manifest and refuses only a root the tree
lacks, so cut the tree and stage the release from the same checkout
(`mathlib-tree.sh` reads that checkout's `js/packs.json`;
`essential-selection.json` records the roots a tree was cut for, with `Lean`
and `Std`). Env `MATHLIB_ROOTS` replaces the profile roots for a trial only: a
tree cut for other roots must not be staged with that `packs.json`.

The extra roots are lean4game's: its `scripts/game-roots.mjs` (not in this
repository, though the file's header names it) writes `wasm/mathlib-roots.txt`
from the import headers of the catalog games, GameServer and lean-i18n. At
each import, before `mathlib-tree.sh`, copy that file from lean4game's pushed
`wasm64-port` over `mathlib-extra-roots.txt`, byte for byte (never edit it
here), and check it with that commit's script, run from a checkout or an
export of it:

```sh
node scripts/game-roots.mjs --check --games-src <games> \
  --have <Mathlib at the tag> --have <Batteries at the rev Mathlib pins>
```

`<games>` holds the catalog's `games-src/` checkouts, each at its catalog rev
plus its port patch, as the games lane builds them (its `verify_source`
refuses a checkout whose HEAD is another tree; an older port reports
differences the file does not have). Each `--have` is a source tree,
Batteries' at the rev in Mathlib's `lake-manifest.json`. Exit 0 means the file
is what the generator writes from those sources and every listed module has
its file in one of the trees. Name the lean4game commit in the commit message.
A name deleted upstream fails the check and `lake build`: env
`MATHLIB_EXTRA_ROOTS` replaces the file's whole list (it is not a deny-list),
so set it to the file's other names, and tell lean4game.

Build directory: `../wasm64-lean-kernel-build-<tag>` (override `QED64_BUILD_DIR`).
It is never an app's build tree — a stage1 rebuild unpairs every snapshot baked
against the old binary. One toolchain image per import: `native64.sh` and
`mathlib-tree.sh` run in the image HEAD's `docker-wasm64` builds, and refuse a
build dir whose recipe (at its `BUILT-COMMIT`, or native64's `NATIVE-COMMIT`) is
another, as the gate does; run them from a checkout of that recipe. A build dir
does not record its image, and `build.sh`'s default one is shared by every
checkout: pass `QED64_BUILD_DIR` for a build of another recipe. Docker's VM
needs ≥ 10 GB for the final `wasm-metadce` link and must not be shared with
another build (silent rc-137 OOM kills). All of Mathlib at 6 threads fills a
7.65 GiB VM when two heavy modules build side by side (v4.36.0:
`SheafCohomology.MayerVietoris`, `ProjectiveSpectrum.Functor`), so
`mathlib-tree.sh` resumes a `lake build` that lost a module to an OOM kill (rc
137, or Lake's `Lean exited with code 137`) at 4 threads, then at 2
(`MATHLIB_RESUME_THREADS`; never at the killed attempt's count or above), each
attempt logged in `mathlib/lake-logs/`; any other failure stops it. All of
Mathlib rebuilt on a new core (the stage2 trial, 2026-11-30): 9,117 modules,
2 h 18 min at 6 threads plus a 77 s resume at 4.

**All of Mathlib and NODEFS.** On this runtime a single NODEFS read or write of
2^31 bytes or more still corrupts silently under Node (K8 row 17, deferred), and
a whole-Mathlib snapshot's region is about 2.16 GB. No kernel step comes near
that: the native steps never use NODEFS, `pack.mjs` streams one file at a time
into 16 MiB parts, and the gate reads one olean-family file per NODEFS read (the
largest ~13 MB). Two rules keep it so: no gate cell saves or loads a
whole-Mathlib snapshot (the gate's whole-Mathlib cell `[WM]` only elaborates
`import Mathlib` from `--mathlib-lib`), and no kernel step bakes one with this
package's node-runner (`lean4-wasm64 run` with `--incr-save`,
`--incr-header-save` or `--snapshot` has no size bound on this runtime). A
consumer that bakes all of Mathlib splits its NODEFS transfers itself, as
QED64's runner does (its HARDENING #96).

**The core is a stage2 core (PATCHES 0050), as upstream ships since v4.36.0**
(lean4 #15637). The build order inverts, and `native64.sh` runs in two passes:
`native64.sh <tag> stage1` builds stage0 and stage1 natively FIRST (configured by
`docker-wasm64/configure-native64.sh`, inside `SRC_PATHS` as it configures the
core's compiler), from a clean `native-src`; `build.sh`
then compiles the wasm build's core library, and generates its C, with that
stage1 (`configure-qed64.sh`: `STAGE1_PREV_STAGE=/lean-native/stage1`; no stage0
is built in the wasm build), and refuses a native stage1 whose commit's
`SRC_PATHS` are not its own, or a build dir whose core another compiler wrote
(`PREV-STAGE`); `native64.sh <tag> stage2` then compiles the same core with the
same stage1 (configured explicitly with the identity options, which `make
stage2` would drop; a `native/stage2` another stage1 built is removed first,
`STAGE2-PREV`). The stage2 pass refuses to continue unless its core
is the wasm64 build's byte for byte (every `.olean*`/`.ir*`, headers included,
and every generated `.c`), every core file's header names Lean X.Y.Z (stage0's
`-pre` identity means stage0 wrote it), and the exported names of every core
module equal the official toolchain's but for `core-exports/allow.txt` (the
fork-patched modules). The reference, `core-exports/official-<tag>.tsv`, is
generated once per import from the official toolchain, called by path
(`core-exports.py official <tag>`), and committed. That equality is what makes
natively compiled Mathlib loadable in the browser: Mathlib is compiled by
stage2, the only native compiler `mathlib-tree.sh` mounts (`native/stage1` only
compiles the core: its own core is stage0's), with Lake keyed to it by
`LEAN_GITHASH` (every compiler of the line has the githash "", and core oleans
never enter a module trace); every tree of its selection must hold the core's
own bytes and oleans newer than the stage2 stamp; and `stage-release.sh`
refuses packs or a native64 whose core files are not the runtime build's
(`core-pairing.py release`, strict): never stage2 oleans beside a
stage0-compiled lean.wasm, or the reverse.

## QED64 (`wasm64-lean-fable/qed64`) — see its docs/REBUILD.md §3 and §3b

```sh
pipeline/release/adopt-release.sh --id <lean-vX.Y.Z-hash> --digest sha256:<hex> \
  --from https://github.com/FawadHa1der/lean4/releases/download/<id>/ \
  --public <isolated served tree> --rebuild-umbrella      # --dry-run prints the plan
```

QED64 adopts the published release; it packs and chunks nothing itself (its
`import-packs.sh` and `bump-chain.sh` are gone). `adopt-release.sh` fetches the
release pinned by `--id` and `--digest`, checks `kernel.patch` against its
`minKernelPatch` floor, unpacks the slim trees, regenerates and compiles the
`QED64.Essential` umbrella with the new runtime (`--rebuild-umbrella`; a
runtime-only release reuses the served one, `--umbrella`), optionally runs this
package's gate (`--gate`), bakes both snapshots with its own
`pipeline/snapshot/bake-snapshot.mjs`, and promotes the staging into the
isolated served tree. QED64's resident gate then runs on that tree; the
landing steps (its tracked release record, `embedding/base-tree.json`, the
manifests) are printed, not performed. The kernel commit must already be on
`origin/qed64-wasm64`.

## lean4game (`wasm64-lean4game`) — see its wasm/KERNEL.md

```sh
wasm/build-from-source.sh --plan                  # every step, nothing run
wasm/build-from-source.sh --verify-snapshots      # a full run: preflight,release,trees,games,bake,bundle
```

lean4game pins one published release, as QED64 does: the root `package.json`
devDependency is the release's own tools tgz, and `wasm/lean4-wasm64-release.json`
is a byte copy of its `release.json` (the id and digest every fetch is checked
against; the lanes read the runtime build id, the Lean version and the native
compiler from it, and `scripts/stage-workers.sh` its `kernel.patch` floor). A
re-pin changes those two files; the lanes then unpack the release's packs,
compile the games with its `native64`, bake with QED64's bake and bundle.
`wasm/catalog.json` `expectedRaw` values are re-recorded for the new pairing
(the bake prints them).

## A kernel-only fix after an import

A fix that touches the runtime but not what the packs contain (v4.34.0:
patch 0034) is built in its own dir (`QED64_BUILD_DIR=<K'> wasm64-build/native64.sh
<tag> stage1`, then `QED64_BUILD_DIR=<K'> wasm64-build/build.sh`, from a clean,
committed tree — it then records `BUILT-COMMIT`; warm ccaches, `ccache` and
`ccache-native` seeded from copies. Since 0050 `<K'>`'s core is compiled by its own
native stage1, and `build.sh` refuses a build dir whose core another native stage1
wrote, so the core is compiled whole, ~15–20 min; before, the stdlib build reused
the import's and, since v4.35, rebuilt a module's dependents only when its exported
interface changed: 0042's `Environment.lean` change rebuilt 126 of 5,116 steps), gated
(`import-release.sh gate-dir <K'>`, which writes `GATE-PASSED`; the gate also
checks fixed stock-parity facts since R10 (its exact and snapshot cells and, from optional
inputs, its Mathlib-header, whole-Mathlib, resident FileWorker and covered cells) and
asks the environment for its own facts: `isModule`, default privacy, meta
attributes), released by value (RELEASE.md: by value only since 2026-11-01;
`import-release.sh release vX.Y.Z --runtime <K'> --packs-from <dir of the kept
browser packs> --note …`: its runtime and its `lean-lib` from K', native64 and
the lists from the tag's import build dir, which must still exist (v4.36.0 has
two: RELEASE.md, "Retention"), the browser packs copied byte for byte), and
handed to QED64 as a KERNEL-ONLY bump: `adopt-release.sh` in its runtime-only
mode (every served pack's raw digest is in the release's `packs`) with
`--umbrella` (oleans and umbrella are reused), rebake, pyramid, promote (~350 MB
upload: the two snapshots; the runtime went up with the release). lean4game
re-pairs its game snapshots the same way.

Since 0050 staging compares the core's bytes (`core-pairing.py release`,
strict): every core file of the kept packs, and native64's core and generated C,
must be `<K'>`'s own. On an import built since 0050, a fix confined to the
runtime's C++ normally leaves them equal; the check says. An import built before
0050 (`e4ef493` and older) holds a core stage0 compiled, so every core file of its
packs differs from `<K'>`'s: there any kernel-only fix takes the way below. A
change under `src/Init`, `src/Std`, `src/Lean` or `src/lake` (or to `stage0`)
changes native stage1, the core's compiler, and the core's bytes with it: the
check refuses the kept packs, so the fix needs native64
stage1 and stage2 and a Mathlib rebuild in `<K'>` (`QED64_BUILD_DIR=<K'>` for
`native64.sh <tag> stage2` and `mathlib-tree.sh <tag>` too), then a release by value
from `<K'>` alone (`QED64_BUILD_DIR=<K'> import-release.sh release vX.Y.Z`, no
`--runtime`, no `--packs-from`), which the apps adopt as a packs change: an import's
cost. (Before 0050 stage0 compiled the core, and such a change only made the kept
packs' oleans of those modules lag the compiled code until the next full import,
said in a `--note`, as `lean-v4.34.0-41ec565` and `lean-v4.34.0-e1a79c1` do.) A
change to the olean format's C++ (`lean.h`, `object.h`, `compact.{h,cpp}`,
`module.cpp`) needs a full import: the kept packs would no longer pair with the
runtime. (Staging by reference refused the first without `--stdlib-drift <note>`
and the second always, as it did a Docker recipe change and a kernel that does not
descend from the base's: RELEASE.md.)

## Ship gate (repository owner)

```sh
wasm64-lean-kernel/wasm64-build/import-release.sh publish <release id> --dry-run   # then without --dry-run (RELEASE.md)
# first: the apps' pins must name a pushed commit and a published release. It commits and tags the record,
# pushes the line and the tag atomically, publishes ONE GitHub release (every asset SHA-256-verified before
# it goes public) and copies to R2 in the served order, verified. Manual fallback: the commands
# `import-release.sh release` prints (push --atomic …), without those checks.
# QED64 (docs/DEPLOY.md; push main), then lean4game (wasm/DEPLOY.md; push wasm64-port), each from its landing commit
scripts/upload-artifacts.sh && git push            # the push is the deploy: CI runs scripts/deploy-app.sh
```

## Scheduling

`import-release.sh watch` is cheap (three `git ls-remote`s) and has distinct exit
codes, so any scheduler can poll it. The heavy stages need this machine
(Docker, ~40 GB disk, hours of CPU; a hosted CI runner cannot fit the Mathlib
build) and the judgment points need a reviewer. The driver in use is a weekly
scheduled agent session (`lean-release-watch`, Mondays 09:00): it runs
`watch`; on exit code 10 it performs the trial `import`, reports conflicts and
the drift list (after a clean merge `delta`'s too, and the checkout stays on
`import/<tag>`), leaves a conflicted checkout exactly as it found it, and stops
— the hours-long stages (which also need an otherwise idle Docker VM) start
only when the owner says go, and end at the ship gate above.
