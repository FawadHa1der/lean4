# lean4-wasm64

Tools for the Lean 4 wasm64 (Memory64) toolchain built from
[`FawadHa1der/lean4`](https://github.com/FawadHa1der/lean4) branch
`qed64-wasm64`: fetch and verify a release, run the runtime under Node, and
produce the artifacts a release is made of (chunked runtime, library packs).
A site's environment snapshots are baked with QED64's
`pipeline/snapshot/bake-snapshot.mjs` (`formats/snapshot-index.md`).

Node ≥ 24, no dependencies. The package version is the release it was cut
with: `4.36.0-e4ef493` belongs to release `lean-v4.36.0-e4ef493`.

```bash
npm install https://github.com/FawadHa1der/lean4/releases/download/lean-v4.36.0-e4ef493/lean4-wasm64-4.36.0-e4ef493.tgz
```

(It is not on the npm registry: install it from a release, then `npx
lean4-wasm64 …` runs the local copy.)

## Use a release

```bash
# the runtime as an artifact dir: <out>/bin/lean.js, lean.wasm (rebuilt from verified chunks)
npx lean4-wasm64 fetch --from https://github.com/FawadHa1der/lean4/releases/download/lean-v4.36.0-e4ef493/ \
  --id lean-v4.36.0-e4ef493 --digest sha256:<the digest in the release notes> --out toolchain --only runtime,lean-lib
# lean-lib = the runtime build's own lib/lean (Init, Std, Lean, Lake): what run/gate/probe expect
npx lean4-wasm64 unpack --manifest toolchain/profiles/lean-lib.manifest.json --out toolchain/lib/lean
echo 'theorem t : 2 + 2 = 4 := rfl' > t.lean
npx lean4-wasm64 run --artifact toolchain --work . -- /work/t.lean   # library: toolchain/lib/lean; --work is /work, Lean's cwd is /
```

That file has no messages, so Lean prints nothing; add `#print axioms t` to
see output. The process does not exit when Lean is done (EMBED-RUNTIME.md
§3.5): read the output, then stop it (Ctrl-C). The repository's top-level
README covers Mathlib under Node (`lean-core` + `mathlib-essential` unpacked
into one tree, passed with `--lib`).

`fetch` reads `release.json` first and checks it whole (self-digest, the id
rule, safe paths, …) before writing anything; with `--id` and `--digest` it is
pinned. It then streams every file it selects through SHA-256, keeps a file
only when it matches, and never writes outside `--out` — an interrupted fetch
resumes, a tampered byte fails. `--only` takes `all` (the default: every
release file plus `SHA256SUMS`, a release dir `verify` accepts),
`runtime-chunks`, a pack id, `packs`, `native64`, `lists`, `tools`, and
`runtime` — the artifact layout `<out>/bin`, never part of `all`. `--from`
takes a GitHub release download URL (flat), an R2/site URL or a directory in
the served layout. A release by reference (`release.json` `base`) fetched from
its GitHub release takes every file it does not own (a tools re-cut owns
`tools/`; a runtime release by reference also `runtime/` and its `lean-lib`)
from its base's release, the sibling `…/download/<base id>/`, after checking
the base's record against its own; `--base-from <url|dir>` names another
place, such as a local mirror of the base. Its R2 copy and any mirror are
complete. Tools without `base` support (up to 4.34.0-e1a79c1-r2) refuse such a
record, and the 4.34.0-e1a79c1-r3 tools refuse a runtime release by reference.

`verify --release <dir> [--deep]` checks a release directory end to end:
`release.json` and `SHA256SUMS`, every file, the runtime manifest and the
build-id rule, the gate's binary, every pack (streamed inflate to the raw
digest; `--deep` also every artifact). `--base <dir|release.json>` also compares a release by
reference with its base.

## Commands

| Command | Does |
|---|---|
| `fetch` | fetch (parts of) a release and verify every byte |
| `verify` | verify a release directory |
| `release` | write `release.json` + `SHA256SUMS` for a staged release directory |
| `run` | run the wasm64 Lean CLI under Node (`--artifact <dir> [--lib <dir>] [--work <dir>] [--exit-with-parent [--parent-pid <pid>]] [--] <lean args>`): Lean's arguments start after `--` or at the first token that is not one of these flags; a repeated flag keeps its first value (a WARNING); `--work` is created only once the artifact checks pass. Lean's cwd is `/` (QED64's runner layout): name files `/work/<file>`; `LEAN4_WASM64_CWD=work` keeps the older layout where relative paths land in `--work`; `--exit-with-parent [--parent-pid <pid>]` (runner flags, not Lean's) exits once the process that started it is gone; `--parent-pid` is the pid of the process that spawns `node-runner.mjs` itself (so `node <package>/node-runner.mjs`, not `lean4-wasm64 run` or npx, which add a process) |
| `gate` | the release gate on a runtime (`--artifact <dir>`). Block 7 (R10) asserts environment facts against fixed stock v4.35.0 values with an explicit allowlist, in the exact cell and in a snapshot cell on an `init.snap` the gate bakes itself; three optional inputs add cells, each a `note` when absent and exit 2 when given but unusable: `--mathlib-lib <olean tree paired with the artifact>` (a real `import Mathlib.…` header; when the tree holds `Mathlib.olean`, all of Mathlib, also the whole-Mathlib cell `[WM]`: `import Mathlib` in a child of its own, allowed 30 min, nothing saved), `--resident-probe <QED64 checkout>/pipeline/snapshot/resident-probe.mjs` (the resident FileWorker on the gate's `init.snap`) and `--resident-snap-dir <dir with init.snap and mathlib.snap>` (the covered cell; needs `--resident-probe`); a resident probe with `--probe-file` (QED64 review R4) also has the probes' facts judged through the FileWorker, at stock's editor level |
| `probe` | the persistent-path probe (`lean_wasm_compile`); `--cases <a.lean,…> [--passes n]` compiles each file n times, one `CASE {json}` line per compile (the gate's 0037 checks); `--lib <dir>` mounts another olean tree as the only library; `--snapshot <file>` loads a raw `.snap` through `lean_wasm_load_snapshot_mem` before any compile and prints `SNAPSHOT {json}` (the gate's R10 snapshot cell); an unknown flag or a stray argument is a WARNING |
| `chunk` | chunk `lean.js` + `lean.wasm`, write the runtime manifest |
| `pack` / `pack-set` | pack an olean tree / cut a release's packs from kernel build dirs (`packs.json`: roots, module lists, import closure) |
| `unpack` / `inspect` | unpack (verifying every part; `--slim` leaves out `*.olean.private`, the tree QED64 bakes on) / inspect and deep-verify a pack |
| `olean-imports` | the `import all` edges of an olean tree (`--audit`, the static half of a slim-bake audit), or one `.olean`'s ModuleData entry counts as a JSON line (`--entries`); as a module, `oleanImportEntries` / `oleanImports` / `oleanExtEntryCounts` over any `Uint8Array` (types: `olean-imports.d.mts`) |
| `id` | print the runtime build id of an artifact dir |

Every command takes `--help`. `run` and `probe` re-exec themselves with
`--stack-size=8192` (same PID) when started without one.

The runtime's knobs (`runtime-knobs.mjs`; EMBED-RUNTIME.md §3.1, §3.6): `run`
and `probe` copy `LEAN_WASM_PARKED_DEDICATED`, `LEAN_WASM_STACK_PROBE_SLOTS` and
`LEAN_WASM_SYMTAB_TRACE` into the runtime's environment. (Kernel patch 0038's
`LEAN4_WASM64_PTHREAD_POOL`, `LEAN_WASM_PARKED_IDLE_MS`, `LEAN_WASM_STD_SURPLUS_EXIT`
and `run`'s `LEAN4_WASM64_RTSTATS` left with the runtime's side of them, kernel
patch 0047 (the architecture review's D3b): nothing reads them.)
`LEAN_WASM_SYMTAB_TRACE` (kernel patch 0039) prints the runtime's native-symbol
lookups on stderr, as `[symtab] miss - <name>` and `[symtab] hit <kind> <name>`:
`miss`, `hit` or `all`, each optionally `:<prefix>,<prefix>…`, clauses joined by
`;` (`miss:;hit:l_Lean_versionString` = every miss and that name's hits); anything
else is refused with one warning and traces nothing. `probe` prints the table's
self-check and counters as `SYMTAB {json}` (`runtime-knobs.mjs` `symtabStats`).

Two tools are not commands: `exports-audit.mjs [--glue <lean.js>] <dir>…` lists
what consumer trees' JavaScript touches on the runtime (exports, glue globals,
`PThread`/`TTY`/`FS` members, marking those the given glue never names, for a
human to judge) and fails on any name the export contract and the gate's glue
checks do not cover, and on a BARE read of a Module-only name (since emsdk 7:
`getValue`, `setValue`, `ccall`, `stringToNewUTF8`, and every export but four;
`runtime-contract.mjs`). A BARE read is one in code, comments and strings left
out: such a name read off the global scope (`self.X`, `globalThis["X"]`) or in
`typeof X`, an export named bare (`_free(p)`), or one of the four methods named
bare in a file whose code names `Module`, `importScripts` or `FS`
(`getValue(p, "i64")`; elsewhere such a name is the file's own). Run it over
every app before a release that changes the contract or the glue;
`runtime-contract.mjs` is the contract itself, as the gate checks it on a
runtime's files (S1, S2, S6).
Every command but `id` runs as the dispatcher's child, which it passes SIGINT, SIGTERM
and SIGHUP; `npx lean4-wasm64 …` adds a process of its own above the
dispatcher, so a caller that needs the tool's PID runs `node
<package>/<script>.mjs`. As a library,
`import { checkRuntimeManifest, runtimeBuildId, buildIdOfArtifact,
buildIdOfArtifactSync, ensureStackSize, comparePatchIds, releaseDigest, … }
from "lean4-wasm64"` (`buildIdOfArtifactSync(dir)` returns `null` when the
artifact has no `lean.wasm`; the async `buildIdOfArtifact` throws).

## Specification

`formats/` is the contract: identity rules, pairing rules and the release
layout (`formats/README.md`), `release.json` (`formats/release.md`), the runtime
manifest, the pack manifest, a pointer to QED64's snapshot index specification
(`formats/snapshot-index.md`), and how to serve release bytes to a browser
(`formats/HOSTING.md`). The runtime's embedding ABI is `EMBED-RUNTIME.md` in
the repository's `wasm64-build/`.

## License

Apache-2.0 (`LICENSE`).
