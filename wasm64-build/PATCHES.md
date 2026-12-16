# The wasm64 patch series

**The series is this branch's git history** (`qed64-wasm64` over `cauli/lean4@5732b84`;
the former mail-patch files under `patches/` are retired). The table summarizes the first
twenty-three commits, each with its rationale and an upstreaming verdict in its commit
message; a row marked **retired** has no code left on the line. The entries from 0024 on
follow below. Summary:

| # | Patch | Upstream? |
|---|---|---|
| 0001 | Emscripten wasm64 Docker recipe: emsdk 6.0.5, and 7.0.0 since 0048, the v4.36 riders' emsdk 7 move (`FROM emscripten/emsdk:7.0.0` and the image pins of `build.sh`, `native64.sh`, `mathlib-tree.sh` and `stage-release.sh`) | recipe replaces the i386-stage0 shim |
| 0002 | CMake wasm64 configuration (-m64 end-to-end, memory cache vars, platform target) | plumbing yes; memory values are policy |
| 0003 | `LEAN_SCALAR_PTR_LITERAL` gated on pointer width, not `LEAN_EMSCRIPTEN` | **as-is** |
| 0004 | `llvm_is_declaration` C ABI + `LLVMBindings.lean` `Context` declaration order | **as-is** (live correctness bugs) |
| 0005 | `lean_kernel_diag_is_enabled`: `uint8`, not `uint8*` | **retired**: upstreamed (lean4#14886, in v4.35.0) |
| 0006 | `EM_ASM_PTR` for pointer-returning EM_ASM in `runtime/io.cpp` | **as-is** |
| 0007 | Five missing non-libuv fallback stubs (Std.Net externs) | **as-is** (family of lean4#6817) |
| 0008 | Remove wasm32-era debug instrumentation; `lean_shell_main` 2-arg ABI | arity fix relevant; rest fork hygiene |
| 0009 | Regenerated explicit Emscripten export list (LP64 symbol universe) | **retired**: the list is generated since 0032, and is the JS contract only since 0039 |
| 0010 | **`lean_wasm_compile` reports parser diagnostics** (the parse-error fix) | pattern applies to any `processCommand`-loop embedder |
| 0011 | **Compacted-region buffer growth survives multi-GB saves**: `realloc` + null check (a failed growth threw a null-pointer `memcpy` = "memory access out of bounds") + `LEAN_COMPACTOR_RESERVE` to reserve the output buffer up front | null check + realloc **as-is**; the reserve knob matters to any no-mmap embedder saving whole environments |
| 0012 | **Flat open-addressing object table for the compactor** (node-based map cost ~5 GB for the ~10^8 objects of a whole-Mathlib save; flat table ~2 GB, faster walk) | **as-is** (pure memory/perf win on every platform) |
| 0013 | **In-memory snapshot load** (`CompactedRegion.readMem`, `lean_wasm_load_snapshot_mem`): the host streams a region straight into a `malloc` buffer, skipping the MEMFS staging copy (a second multi-GB JS-heap allocation) | applies to any no-mmap host; the shared `finish_region_read` refactor is upstream-neutral |
| 0014 | **Snapshot-load stage timings + streamed init progress**: every load reports region-read vs `[init]`-replay split (plus top-10 module timings when replay >5 s), and streams `[WASM INIT] i/n module` per module so hosts can render live progress through the blocking call | diagnostic; the numbers justify upstream work on initializer execution |
| 0015 | Multi-arch emsdk base image (drops the -arm64 pin so amd64 hosts build natively) | build hygiene |
| 0016 | **Replay-control flags on `lean_wasm_load_snapshot_mem`** (bit 0 = run the `[init]` replay; extension states come from the region, the replay rebuilds process-side registrations) | **dead since 0045** (the architecture review's R11a; every caller passed 1): the replay always runs; only the `flags` parameter is left, ignored |
| 0017 | **Interpreter dlsym probes gated on the wasm export table**: `lookup_symbol_in_cur_exe` consults a one-time `Set` of export names before calling dlsym | **as-is** for the Emscripten target — turns a 173 s pathology into ~1 s (below). **Superseded by 0039** (an in-module table, no dlsym, no JS); a 2-line `#ifdef` skeleton remains |
| 0018 | **Host-pumped LSP file worker** (`lean_wasm_lsp_init` / `lean_wasm_lsp_send`): drive a single-file server session one message at a time when a blocking stdin is impossible (WASM event-loop hosts); forces `server.reportDelayMs := 0` (timed sleeps on dedicated pthreads do not wake under this build) | **retired** by 0033: the resident transport (0031/0032) replaced it |
| 0019 | **24 preallocated pthread workers, 8 MiB thread stacks**: every `ServerTask` is `prio := .dedicated`, and synchronous `pthread_create` under Emscripten can only claim preallocated workers | needed by any wasm host running the language server; no line of it is left, its settings live on rewritten in `src/CMakeLists.txt`: the pool of 24 (`-sPTHREAD_POOL_SIZE=24`, again since 0047, the architecture review's D3b; from 0038 until then the default of 0038's `src/emscripten-pthread-pool.js`) and the 8 MiB stacks (`-sDEFAULT_PTHREAD_STACK_SIZE=8388608`) |
| 0020 | **Keepalive-guard emscripten's `$checkMailbox`** (build-image patch to emsdk 6.0.5; re-anchored for 7.0.0 by the emsdk 7 move, 0048, where emscripten#27995 finds library deps by itself and the deps edit became an assert of 7.0.0's shape, the bug itself unchanged there and on upstream main): mailbox servicing ran through `callUserCallback`→`maybeExit`, which `_exit()`s an EXIT_RUNTIME=1 runtime with no keepalives — terminating the pthread blocked in `emscripten_proxy_sync` right after its proxied op executed. Reproduced in 30 lines of pure C on stock wasm32 | **upstream emscripten PR ready** — see docs/EMSDK-BUG-REPORT.md |
| 0021 | **Pre-built header environments** (`Language.Lean.prebuiltHeaderEnvs`, consulted by `processHeader` before the disk import; populated by `lean_wasm_lsp_init` from the wasm env cache): olean reads from elaboration pthreads proxy to the host and stall under WORKERFS | the hook shape is upstream-plausible for any embedder pre-importing on a preferred thread |
| 0022 | **Flush the worker's LSP output after each message**: frame bodies have no trailing newline; a line-buffered host stream held them until the next message, whose bytes a framed reader ate as the missing body | **retired**: upstream already flushed after each message; only a comment is left |
| 0023 | **Covering-environment aliasing for worker headers**: `lean_wasm_lsp_init` serves a document from the smallest cached env whose closure covers its imports (snapshot-seeded Init/umbrella envs ⇒ no olean import; exact positions; playground superset semantics) | **retired** by 0033; the covering logic moved to 0032's resolver |

Profile verdict (2026-08-23, superseded 2026-08-24): a whole-Mathlib snapshot
load spent **~0.7 s relocating 2.6 GB and ~114 s in 152 modules' interpreted
`[init]` replay**. A shared-interpreter-context patch (reusing symbol/constant
caches across the replay) was built, measured — no improvement — and reverted;
that experiment concluded "the time is real interpreted work". **It was not.**
A `--profiling-funcs` CPU profile attributed 173 s of a 180 s load to the
JavaScript `dlsym` shim: the interpreter probes for a *native* implementation
of every symbol it touches, no Mathlib symbol exists in the binary, and under
Emscripten every miss crosses into JS and allocates an error string. Patch
0017's export-table gate collapses the replay to **~1.1 s** (total 2.57 GiB
load: 117.5 s → **1.95 s**) and the first full-stress compile from 32–36 s to
**4.3 s** — the same storm was throttling compiles. The wasm64 footgun inside
the fix: EM_JS pointer parameters arrive in JS as BigInt, and `UTF8ToString`
does Number arithmetic — convert first or every probe throws "Cannot mix
BigInt" (the same class of bug as patch 0006).

A note on 0011's diagnosis, kept because the wrong turn is instructive: the
crash trace shows the compactor ~2,500 frames deep in its object recursion,
which reads like a stack overflow. It is not — instrumentation showed the
recursion bounded at 2,501 while 90 million objects streamed out; the process
died precisely as the output crossed 2 GiB, where the buffer tried to double.
A 128 MB main stack and a heap-stacked thread were both tried and discarded
before the counters settled it.

Build deviations from the evidence recipe (the spike's `docker-wasm64/configure.sh`, in git at
eaf94493ba; documented in `docker-wasm64/configure-qed64.sh`): declared memory maximum
raised to 16 GiB (embedder-import compatibility), and
`CHECK_OLEAN_VERSION=OFF` (this clone embeds its real githash while the
certified profile packs carry the producer's; compatibility is enforced at
the SHA-256 manifest layer, and no patch touches serialization).

The sections below are the original working notes the series was distilled
from, kept for the reasoning trail.

---

# The wasm64 patch contract (at the first spike: 15 files, +78/−307 over reinstate-wasm)

Verified against the successful spike; each item says WHY so the patch can be
re-derived on any future base revision.

## ABI corrections (upstreamable — wrong on every platform)

1. `src/library/llvm.cpp` — `llvm_is_declaration` must return raw `uint8_t`,
   not `lean_object*`: generated C declares `uint8_t (size_t, size_t)`, and
   `lean_box(0)` = 1 reads as `true`. wasm32 masked it (both lower to i32);
   wasm64 fails validation in `l_Lean_LLVM_isDeclaration___boxed`.
2. `src/kernel/environment.cpp:28` — declare
   `extern "C" uint8 lean_kernel_diag_is_enabled(object*)` (not `uint8*`).
   Symptom under wasm64: all modules load, then "Cannot convert 0 to a BigInt"
   from the exception trampoline inside `scoped_diagnostics`.

## Pointer-width gates

3. `src/include/lean/lean.h` — `LEAN_SCALAR_PTR_LITERAL` must select its
   layout from `UINTPTR_MAX == UINT32_MAX`, never `LEAN_EMSCRIPTEN`:
   Emscripten no longer implies 32-bit; the wrong arm silently corrupts
   statically-emitted scalars (e.g. Name hashes).
4. `src/runtime/io.cpp` — pointer-returning `EM_ASM_INT` → `EM_ASM_PTR`
   (`lean_io_getenv`, `lean_io_app_path`): EM_ASM_INT truncates wasm64
   addresses above 4 GiB.
5. `src/util/shell.cpp` — delete the debug argv walker that indexed `HEAPU32`
   with a 4-byte stride, and the stale 3-argument `lean_shell_main`
   declaration (generated ABI has 2 arguments).

## Build system

6. `src/CMakeLists.txt` — `-m64` in C/CXX flags (outer + stage1 + generated-C
   `leanc` + patched libuv), INITIAL/MAXIMUM memory as cache variables
   (128 MiB / 16 GiB), `STAGE1_LEAN_PLATFORM_TARGET=wasm64-unknown-emscripten`
   (without it the binary *works* but reports a wasm32 target string).
7. stage0 = plain native 64-bit; drop `-m32 -msse2 -mfpmath=sse` and the i386
   OpenSSL install. LP64 stage0 artifacts are directly compatible with the
   wasm64 runtime.

## Link completeness

8. `src/runtime/uv/tcp.cpp`, `udp.cpp` — five non-libuv fallback stubs
   (`tcp_wait_readable`, `tcp_cancel_recv`, `tcp_try_accept`,
   `udp_wait_readable`, `udp_cancel_recv`) that `lean_always_assert(false)`;
   they close the link, they are NOT network support.
9. `src/emscripten-exports.txt` — regenerate for the 64-bit symbol universe.
   Since 0039 it is the JavaScript contract only (`src/emscripten-exports.seed.txt`);
   what the IR interpreter resolves by name is the generated in-module table
   (`lean_wasm_symtab.c`), which must be linked into `lean` and nothing else.

## Explicitly unchanged

- ~~JS-exception mode stays (`-sDISABLE_EXCEPTION_CATCHING=0`);
  `-fwasm-exceptions` is a known miscompile on this tree under emsdk 6.~~
  Replaced by 0040: native Wasm exceptions, legacy encoding. The "miscompile" was wasm-ld's
  signature-mismatch stubs (fixed by aaa039aec9 and b6b649fe64), which trap in every EH mode.
- ~~`MAIN_MODULE=2` + explicit exports stays (the interpreter's dlsym contract).~~
  Replaced by 0039: a static link, the native-symbol table for the interpreter,
  and exports that are the JavaScript contract.
- `USE_GMP=OFF` stays: the olean header's GMP flag must match between the
  artifact producer and this runtime.

## Resolved by 0010: parse errors dropped in runtime `wasm64-02e0ac24cced25d8` (historical)

*Historical.* Patch 0010 (7b8a81a980) shipped this fix, and the gate's PARSE GATE (`js/gate.mjs`)
holds it on every runtime. The shipped loop differs in detail from the sketch below: `wasmCompile`
(`src/Lean/Shell.lean`) hands `parseCommand` an empty log. The notes are kept for the reasoning
trail.

**Parse errors were silently dropped by `lean_wasm_compile`.** Empirically
characterized (see the persistent probe): garbage text, bare identifiers, and
unterminated declarations produce `scalar=0`, zero diagnostics; elaboration
errors (type mismatches, failed tactics, false proofs) report correctly.

Cause: `Shell.lean`'s `wasmCompile` collects `commandState.messages` AFTER
`Frontend.processCommand`, but `elabCommandTopLevel` (Lean ≥ 4.33 incremental
frontend) resets the log at the start of each command — parser messages are
attached BEFORE elaboration and are lost to that reset.

Fix for the next runtime build: inline the parse step in the collect loop so
parser messages are captured between parse and elaboration —

```lean
-- replace `done := (← Elab.Frontend.processCommand)` with:
Elab.Frontend.updateCmdPos
let cmdState ← Elab.Frontend.getCommandState
let ictx := inputCtx
let pstate ← Elab.Frontend.getParserState
let scope := cmdState.scopes.head!
let pmctx := { env := cmdState.env, options := scope.opts,
               currNamespace := scope.currNamespace, openDecls := scope.openDecls }
let (cmd, ps, parseMessages) :=
  Parser.parseCommand ictx pmctx pstate cmdState.messages
acc := acc ++ parseMessages            -- ← the messages the reset would eat
Elab.Frontend.setParserState ps
Elab.Frontend.setMessages parseMessages
Elab.Frontend.elabCommandAtFrontend cmd
done := Parser.isTerminalCommand cmd
```

Gate the rebuild on: garbage input → ≥1 error diagnostic; the defect test in
`tests/integration/persistent-path.test.ts` flips red when this lands.

24. **0024-wasm-cancellable-session-replacement-save-exception.patch** —
    three fixes in one: (a) `FileWorker.teardownForReplacement` + call in
    `wasmLspInit` — cancels the replaced session's reporter and pending
    requests and re-arms the once-per-process import guard whose neutered
    `forceExit(2)` silently wedged every second worker init in a process
    (the header-switch wedge); (b) `lean_compacted_region_save` surfaces
    compactor-construction and write-path throws as IO errors instead of
    wasm aborts; (c) `lean_compacted_region_read` non-mmap path reads each
    olean ONCE (was header-read + lseek + full re-read); Shell covering
    check accepts umbrella aliases (Mathlib/Mathlib.Tactic/Batteries/
    MIL.Common). Runtime wasm64-b59deba0cfa73d9c; both slim snapshots
    rebaked byte-stable (raw sizes identical to the 0fdfd698 bakes).

25. **0025-wasm-grow-cached-environments-extension-arrays.patch** — an env
    loaded from a snapshot predates extensions registered by a LATER
    snapshot's `[init]` replay; serving it then panics every generic
    extension access ("invalid environment extension has been accessed" —
    the PANIC-flood garbage on Init docs in umbrella sessions).
    `Environment.ensureExtensionsSizeForWasm` (the resize
    `finalizePersistentExtensions` already does) is applied at both env-
    cache choke points. Output now matches live.lean-lang.org exactly.
26. **0026-exports-drop-stale-specialization.patch** — export-list refresh
    forced by 0025's reshaped loop. Runtime wasm64-284a58df5421c4f4.
    **Retired**: exports are generated since 0032.

27. **0027-wasmLspInit-resolve-header-before-replacing.patch** — typing an
    import line sent every settled keystroke through a session replacement
    that only then discovered the half-typed module cannot resolve.
    Resolution now runs FIRST; unresolvable returns 2 with the live session
    untouched (the page shows a calm "imports incomplete" note, live-parity)
    and teardown happens only when the header resolves. Runtime
    wasm64-31aef224f49e8385. **Retired** by 0033, with the pump session code.

28. **0028-HeaderSyntax.imports-degrade-gracefully.patch** — error-recovered
    headers (unterminated block comment opening the file, non-identifier
    module names) hit `unreachable!` → "PANIC ... unreachable code has been
    reached" and then elaborated WITHOUT the intended imports. Found by the
    adversarial corpus; skip malformed import nodes instead. Upstream-worthy.
29. **0029-exports-drop-stale-imports-specialization.patch** — export-list
    refresh forced by 0028's filterMap reshape. Runtime
    wasm64-dca2763359db27e7. **Retired**: exports are generated since 0032.

## 0030 — wasm: tolerate legacy (non-`module`) oleans in the shared env cache, imported below `.private` (`.server` since 0042) (2d75ec14cf)

The lean4game ecosystem (GameServer + every published game) is legacy-mode
Lean; its oleans are self-contained. Under the wasm target (and natively under
`QED64_ALLOW_LEGACY_IMPORTS`, until 0045, the architecture review's R11a,
removed that branch), `importModulesCore` skips the non-`module` guard, and
admitted legacy modules get `irPhases := .all` so their
parsers/initializers/tactics evaluate (the meta gate otherwise refuses).
The wasm tolerance and the `irPhases` rule are unreachable in stock
configurations. Enables the whole wasm64-lean4game port: game envs bake into
snapshots and Runner-checked levels run in the browser.

## 0031 — wasm: resident stdin ring + PROXY_TO_PTHREAD (browser64 transport port) (8407585c65)

Runs the real `lean --worker` loop on the application pthread; stdin becomes a
futex ring in shared memory (`lean_browser64_configure_input_ring`), stdout
keeps the normal proxied path. `MAIN_THREAD_EM_ASM` for `lean_main`'s FS setup
and the getenv shim; a once-guard (`lean_wasm_shell_mark_preinitialized`) so an
embedder that pre-initialized the runtime can re-enter `main`, with the
initializer and the task manager never finalized on wasm. EMBED-RUNTIME.md §4.

## 0032 — wasm: resident header resolver, one environment registry, generated exports (992dc94b2d)

`FileWorker.setupImports` is the only header resolver on wasm: the exact import
set, else the smallest registered environment whose closure covers the header,
else refused with one header diagnostic; snapshot loads publish into that one
registry. `$/qed64/headerStatus` reports each resolution. Exports are generated
from the build's own C (`gen-exports.py`). QED64's `minKernelPatch` floor.

The umbrella aliases (`Mathlib`, `Mathlib.Tactic`, `Batteries`, `MIL.Common` under
`QED64.Essential`, `src/Lean/Language/Lean.lean`) are frozen since 2026-11-01; taking them as
data and renaming `$/qed64/headerStatus` are parked (EMBED-RUNTIME.md §7).

## 0033 — wasm: retire the host-pumped LSP entry points (37c3fc3adf)

Deletes `lean_wasm_lsp_init` / `lean_wasm_lsp_send` and the pump session code
(the code of 0018, 0023, 0027 and parts of 0021/0025): the resident transport
(0031/0032) is the only transport.

## Upstream import: Lean v4.34.0 (branch `import/v4.34.0`)

The line's base moves from `ecf55de08b` (4.33.0-pre) to the `v4.34.0` tag by a
merge (330 upstream commits); `wasm64-build/RELEASE-PIPELINE.md` is the
procedure and `wasm64-build/import-release.sh` drives it. What the import
changed in the series itself:

- **Conflict resolutions** are recorded in the merge commit's message
  (CMake leanc-args split, `run_with_thread_stack` kept off the Emscripten
  path, stdin ring vs the errno→libuv rewrite, FileWorker frame writer,
  stage0 gates re-applied over upstream's stage0).
- **Exports are generated by category, the committed `wanted` list is gone.**
  `emscripten-exports.wanted.txt` held nothing but {`___boxed` wrappers} ∪
  {module initializers} ∪ {constant cells} of cauli's 4.33 tree (no plain
  function), and "seed ∪ (wanted ∩ defined)" could only shrink — it had
  already missed 70 names our own patches 0030–0033 introduced (67 wrappers +
  3 cells in Shell, Language/Lean, Environment, FileWorker, …; found by the
  QED64 session on the 0033 tree), and v4.34.0 would have linked
  without 5,812 boxed wrappers, 168 module initializers (56 new modules) and
  213 cells — each a runtime correctness contract of the interpreter (see
  `gen-exports.py`), none a build failure. The generator now emits the three
  categories from the build's own C.
- **23 seed names removed**: upstream dropped their `@[export lean_*]`; no C++
  or JS caller remained (grep workers/front door/pipeline scripts against
  this list when syncing an app): `lean_add_alias`,
  `lean_attribute_application_time`, `lean_erase_macro_scopes`,
  `lean_expr_has_mvar`, `lean_get_reducibility_status`,
  `lean_has_match_pattern_attribute`, `lean_has_out_params`,
  `lean_internal_get_default_options`, `lean_is_attribute`, `lean_is_class`,
  `lean_is_inaccessible_user_name`, `lean_is_matcher`, `lean_is_out_param`,
  `lean_is_private_name`, `lean_mk_empty_environment`,
  `lean_mk_outparam_args_implicit`, `lean_mk_projection_info`,
  `lean_mk_syntax_ident`, `lean_private_prefix`, `lean_private_to_user_name`,
  `lean_projection_info_from_class`, `lean_set_reducibility_status`,
  `lean_simp_macro_scopes`. They are reachable through their boxed wrappers like
  any other Lean function.
- `wasm64-build/{gate,node-runner,persistent-probe}.mjs` re-synced from the
  QED64 pipeline (resident transport; one-shot CLI checks judged by output).
- **Seed gains six runtime entry points** (`lean_inc_ref_huge_n`,
  `lean_internal_get_option_overrides`, `lean_nat_size_in_bytes`,
  `lean_string_utf8_extract_fast`, `lean_system_platform_linux` — new in
  v4.34.0 — and our own `lean_compacted_region_read_mem`); the generator now
  reports any `extern "C" LEAN_EXPORT lean_*` definition the seed lacks.
- **The slim (iPhone) list is generated too** (`gen-exports.py --slim`): seed +
  initializers + cells + only the boxed wrappers with no unboxed body. The
  committed `emscripten-exports-slim.txt` had 123 stale names after the import
  and is deleted; CI's slim relink calls the generator. (Retired with its CI
  step by 0039.)
- **Merge audit** (34 agents, every both-sides file + four cross-file systems,
  each finding adversarially verified): no lost hunk, no orphaned hook — the
  resident resolver is still on the only header path, legacy-import tolerance
  and `irPhases := .all` are intact, the non-mmap olean read path is untouched,
  the errno→libuv switch has no duplicate case under musl and uses only
  constants of the pinned libuv 1.48.0. Every real finding was in the export
  lists. Snapshot layouts changed (`Command.State.prevLinterStates`,
  `DynamicSnapshot`): every `.snap` must be rebaked with the new binary.
- **Known limitation (found by the QED64 session on the staged pairing): a FAT
  umbrella bake of the 4.34 essential tree (with `*.olean.private`, 5,004
  modules) fails in the compactor** — "object compactor: out of memory growing
  the object table to 268435456 slots". The flat table (0012) grows by
  doubling at 70% load; a slot is 16 bytes on wasm64, so 2²⁷ → 2²⁸ slots is a
  4 GiB fresh table coexisting with the 2 GiB old one during the rehash, next
  to the 4 GiB `LEAN_COMPACTOR_RESERVE` region buffer and the live fat
  environment: more than the 16 GiB address space. The 4.33 fat bake (2,755 MB
  raw) stayed just under 0.7 × 2²⁷ ≈ 94 M objects; 4.34's crossed it. The slim
  bake (what ships: 1,127 MB raw) is unaffected. If a fat pairing is ever
  wanted, the kernel needs a knob — presize the table from the environment
  (`LEAN_COMPACTOR_TABLE_SLOTS`, removes the 2 GiB transient only), or a
  12-byte slot (a `uint32` offset; fat regions can exceed 4 GiB, so it must
  be guarded). Deliberately NOT changed in this import: a runtime change would
  re-pair every snapshot the staged 4.34 pairing was tested with.

## 0034 — wasm: a file's module flag is its header's, not the import level's (df1362243c)

Found by the QED64 session on the served 4.34 pairing while testing the
first user widget (HARDENING #51): every LEGACY user file elaborated with
module-system semantics — plain `def`s private by default, `@[server_rpc_method]`,
`attribute [tactic …]`, `@[app_unexpander]` rejected ("must be marked as
`meta`"). Cause: on Emscripten every import happens at `OLeanLevel.exported`
(the only facets the wasm build ships), and `importModules` derived
`header.isModule` from the level (`isModule := level != .private`). Latent
since the `.exported` patch; 4.34 hangs the module system off the flag, and
no test asked the environment for its own facts (the e2e/battery corpora
exercise messages, not semantics). Fix: `importModules` takes `isModule`
explicitly and `processHeaderCore` passes the header's; new
`Environment.setIsModule` (mirror of `setMainModule`) lets a shared
registry/snapshot environment take the buffer's flag — the resident
prebuilt-env branch sets `setup.isModule`, `wasmCompile` its parsed header's.
Gate: four module-semantics probes (`wasm64-build/probes/`). A post-import
kernel-only fix: the apps re-pair (rebake) against the new runtime with their
packs unchanged; the pack's oleans of the four modules lag the compiled code
until the next full import (harmless: native dispatch wins). Upstream-worthy
as the explicit-`isModule` parameter; the wasm `.exported` policy is ours.
Gap, fixed by 0042: the flip into the module system did not build the public constant map, so
a `module` file served a shared environment resolved no imported name in a public declaration
(this entry's probe only printed the flag). The level is `.server` since 0042.

## 0035 — wasm: no thread creation under the task manager's lock; dedicated tasks reuse parked threads (6b3a491f76)

The served 4.34 pairing froze for good about once per 4,400 edits: every Lean
pthread stopped at once, the worker's JS thread alive (qed64 HARDENING #52; root
cause by the widgets lane). Under Emscripten `pthread_create` from a pthread is
a synchronous round trip to the main JS thread, and the task manager made it
while holding `m_mutex` — for every `.dedicated` task, i.e. every LSP output
message, request and request continuation (~153 per edit cycle). One round trip
that never completes then stops every thread at its next task-manager call.

Wasm only; the native branch (and so the native64 compiler) is unchanged:
threads are created with the lock released; a dedicated task goes to a parked
dedicated thread when one exists (≤ 8 parked — a parked thread keeps its
Emscripten Worker, and 8 keeps app + std pool + parked within the 24
preallocated Workers); a reused thread gets the heartbeat limit and std streams
a fresh one would; waiters on a finished task are woken before its dependents
are handed off; nothing proxies to the main thread under `m_mutex` (the
`wait_for` panic included); `lean_wasm_task_manager_parked_threads` reports the
parked count lock-free for host gauges of live pthreads.

Drafted by the QED64 session; five-lens adversarial review (hand-off protocol
proved; every lock-drop caller; thread-locals; Emscripten proxies; design). New
gates: `probes/task-storm.lean` (forAsync chain, fan-out, a ladder of 24
dedicated tasks blocking on each other — beyond the cap — pool waits, waitAny;
must complete) and thread reuse (≤ 1 pthread per 4 dedicated tasks, counted by
`node-runner.mjs` with `QED64_COUNT_PTHREADS=1`). The same storm creates 2,956
pthreads on the served 0034 runtime.

Not a cure for a lost main-thread mailbox wakeup: every LSP frame is still a
synchronous `fd_write` proxy, and a notification stuck PENDING is not re-sent by
later proxies. The host-side periodic `checkMailbox` and a request-level
liveness probe stay the primary defence; an stdout ring (mirroring 0031's stdin
ring) would remove the per-frame proxy. Pool-change liveness heuristics are
invalid after 0035: a healthy runtime no longer creates a thread per frame.

## 0035b — wasm: dedicated-thread parking off by default (a8817d01f9)

The promoted 0035 runtime crashed the renderer on page reload (qed64
HARDENING #53, "L9": "V8 javascript OOM (Scavenger: semi-space copy)" in a
DedicatedWorker ~2.2 s after the reload; 0035 crashed 4 of 6 trials, 0034 0 of
5). A parked dedicated thread is a Worker blocked in a futex wait inside wasm;
Blink tears such a Worker down only after a ~2 s forcible-termination grace,
so 8 parked threads kept their isolates alive into the next page's boot
(pool at ready: running 19 vs 11) and exhausted the renderer's shared
pointer-compression cage.

The park cap is `m_max_parked_dedicated`, DEFAULT 0: a finished dedicated
thread exits and its Worker returns to the pool idle, as in 0034. Everything
else of 0035 stays (thread creation outside `m_mutex`, notify before hand-off,
the unlocked panic print, fresh streams and heartbeat on reuse, the parked
export, which reads 0). Opt-in: environment variable
`LEAN_WASM_PARKED_DEDICATED=<n>`, read once at task-manager creation, clamped
to 64 — tunable without a new runtime or a snapshot rebake, but only after a
reload-storm measurement. The gate runs the storm at the default (2,961
pthreads: parking off) and at 8 (163: reuse works). Served as runtime
`wasm64-3ab1c6a9da03bc29`; live reload storm 0 of 3 crashed (2026-10-02).

## 0036 — wasm: deep recursion fails with an error at the engine's stack limit (41ec56530d)

A proof that recursed deeply killed its thread in a browser (qed64 HARDENING
#60, found by lean4game): `RangeError: Maximum call stack size exceeded` in a
pthread Worker, and the session never answered again. Wasm frames run on the
stack of the thread running them — the engine's, not the shadow stack in
linear memory that `check_stack` measures and that deep recursion barely
moves. A Chrome Worker gets 500 KiB of it (V8's fixed worker limit; Firefox
about 1 MiB, Node 4 MiB), while Lean's guards assume the 8 MiB of the pthread
attribute: Meta's `decide` on `∀ n m : Fin 40, n * m = m * n` and the
kernel's on `Fin 120` (`decide +kernel`) both overflowed it.

No engine reports how much stack is left, but a call with N arguments needs N
slots up front in every tier, so `Reflect.apply` with a fixed argument array
throws (RangeError in V8 and JSC, InternalError in SpiderMonkey) exactly when
less than that is free. `engine_stack_has_headroom()` (stackinfo.cpp) runs
that probe — 16384 slots, 128 KiB of headroom, ~4 µs; the sink takes a formal
parameter so no arguments object is built — at the two places deep recursion
passes:

- the kernel's depth guard `scope_rec_depth` probes on a thread's outermost
  level and then every 16 levels deeper (the next probe depth falls back as
  the recursion unwinds, since a frame above a probed one has more room), so
  recursion that stays within 16 levels costs nothing. It throws a plain
  `exception`, reported as `(kernel) the WebAssembly engine's stack is
  exhausted: …` — not `deepRecursion`, whose advice (raise `maxRecDepth`)
  would not help;
- `Core.checkSystem` (CoreM.lean) calls the new `@[extern
  "lean_wasm_native_stack_ok"] Core.nativeStackOk` first, which probes on
  every 16th call of a thread (Lean code has no depth to go by), and throws
  "maximum recursion depth has been reached: the WebAssembly runtime's stack
  is exhausted (…; raising maxRecDepth does not help, …)", tagged
  `runtime.maxRecDepth` so it is a runtime exception that no `try`/`first`
  catches and retries.

Native builds: no probe; the extern returns `true`. `LEAN_WASM_STACK_PROBE_SLOTS`
overrides the headroom (0 disables the probe), for calibration; the
node-runner forwards it. Also `get_stack_size(main)` on Emscripten is now
`base - end` (the stack grows down; it was negative).

The CoreM change adds two functions and no stored type. A runtime-only release
pairs this runtime with the v4.34.0 import's stdlib and Mathlib oleans: their
`Lean.CoreM` lacks `nativeStackOk` and `checkNativeStack` and holds the old
`checkSystem` body until the next full import. Harmless: only compiled code
calls them (native dispatch wins, as for 0034); interpreted callers of
`checkSystem` reach the compiled one, which probes; naming
`Lean.Core.nativeStackOk` in user code reports an unknown constant.

Recursion that passes neither checkpoint (the IR interpreter's own recursion,
some expression traversals) can still overflow, as native Lean can abort
there. The node-runner knob `LEAN4_WASM64_PTHREAD_STACK_MB=0.68` gives the
pthreads Chrome's budget (Node keeps ~192 KiB back); the gate runs both probes
(`js/probes/deep-recursion*.lean`) at it — each must end in Lean's error with
the thread alive — and the Meta one at the default stack, where it must still
check. Measured 2026-10-06 (host Node 26.3): the same holds with the v4.34.0
Mathlib packs (`import Mathlib.Data.ZMod.Defs`, Meta and kernel), where 0035b
dies with the RangeError; the overhead on kernel-heavy (`decide +kernel`),
Meta-heavy (`decide`, `simp`, `omega`) and Mathlib-tactic (`ring`, `linarith`,
`norm_num`, `positivity`) files is within run-to-run noise (≤ 3%, against 0035b
and against `LEAN_WASM_STACK_PROBE_SLOTS=0`). Of the stdlib's generated C only
`Lean/CoreM.c` changed (names added, none removed or renumbered).

Consumers match the two messages' text. Since QED64 f89b3e2 (2026-11-08, its
HARDENING #92), QED64 explains to visitors any message that contains
"the WebAssembly runtime's stack is exhausted" (CoreM.lean) or "the WebAssembly
engine's stack is exhausted" (interrupt.cpp) (`GUARD_PHRASES`, lib/stack-limit.ts).
Its integration test `stack-guard-phrases.test.ts` fails a candidate `lean.wasm`
that lacks either phrase. Rewording either phrase needs a matching QED64 change,
and the release notes must say so. The rest of each message may change freely.
QED64 deliberately does not treat the kernel's "(kernel) deep recursion detected"
or the interpreter's deep-recursion message as the browser's stack, because they
come from the depth counter and the shadow stack. Since 0044 interrupt.cpp throws a
key and the kernel's words live in `KernelException.toMessageData` (Message.lean),
and both errors also carry the LSP code `wasm.stackExhausted`.

## 0037 — wasm: lean_wasm_compile reports the messages of elaboration tasks (c8db69fdd3)

A false proof compiled with errors=0 through `lean_wasm_compile` whenever it
was elaborated with `Elab.async` (lean4game's report; QED64's probe-neg N6,
N6b, N7): `set_option Elab.async true in theorem bad : 1 = 2 := by exact foo`,
or a command elaborator running `elabCommand` under `withScope` with the
option on — lean4game's GameServer `Runner`, so its `--verify-snapshots` and
QED64's snapshot-probe and compiler battery passed wrong level proofs. The
native CLI and the browser FileWorker were right: they report the whole
snapshot tree. Under `Elab.async` a theorem's body, its kernel check,
compilation and the linters run in tasks whose messages live only in
`Command.State.snapshotTasks`; `wasmCompile`'s synchronous loop read only
`messages`. Even without the option, `realizeConst`/`realizeValue` report
through tasks, and the tasks piled up across commands (nothing cleared them),
so a later async linter or `#guard_msgs` took in earlier commands' tasks; the
old comment's "the synchronous loop creates no tasks" was wrong.

`wasmCompile` now resets each command's `messages`, trace state and snapshot
tasks before elaborating it, as `Language.Lean`'s `doElab` does, then waits
for the tasks it started (`IO.wait`, each tree's `getAll` in preorder) and
adds their UNREPORTED messages — a task starts from its parent's log marked
reported, so `reported` would repeat messages already collected. Every
message is reported once, in the native frontend's order (per command: parse
messages, the command's own, then its tasks'). The call returns after every
task still recorded for a command has finished; a task elaboration itself
discarded (a tactic backtrack restoring a saved state, `liftCommandElabM`) is
neither reported nor awaited, as natively, and can finish after the call
(review, e1a79c1ce9). Contract change for embedders: the call waits for its
tasks, so a task that never finishes now hangs it instead of leaking — supervise
it with a wall-clock limit outside the blocked thread.

Gate: 13 async probes (`js/probes/async-*.lean`: unknown identifier, unsolved
goals, term-mode mismatch, file-wide async with linters, a valid proof, sorry,
`#guard_msgs`, the Runner shape valid and invalid, several commands, a kernel
error from the async kernel check, 41 proofs fanned out by one command, and
an informational mixed-mode lint case), each with a synchronous twin, twice in
one resident runtime (`persistent-probe.mjs --cases`): exact messages, parity
with the twin, no duplicates, the same output on the second pass, and plain
compiles afterwards. Calibrated on 0036 before the build: the twins matched
every expectation and the async cases failed (11 checks); the new loop, run
verbatim via `#eval` on 0036, already gave every async case its twin's
messages. Measured 2026-10-06 on the gated build (runtime
wasm64-f69cca24d0878a58, gate 33/33): the 26 synchronous and reuse compiles
print the same messages on 0036 and 0037 (1087 vs 940 ms in all); 41 async
proofs fanned out by one command are joined in ~0.45 s (sync twin ~0.26 s);
`sleep 1000` inside an async proof returned after 18 s — timed sleeps on task
pthreads wake late here — rather than hanging. Of the stdlib's generated C only
`Lean/Shell.c` changed (its private specializations renumbered; none reused,
none referenced elsewhere), so the v4.34.0 packs pair with this runtime.

## 0038 — wasm: the host sizes the pthread pool; surplus and idle threads may leave; engine-guard counters (40ea397b15)

(Named before a release records the gate's numbers: the patch-id rule, `js/artifact-id.mjs`, places
a build by the commits the headings name, so an entry left unnamed would stage a 0038-0039b build
as 0037; `stage-release.sh` refuses a heading spelled `## Unreleased: …`. The fixes from the
review of 0038-0039b (r0038) are a later commit; these entries describe the result.)

**Mostly removed again by 0047, the architecture review's D3b** (approved by the user 2026-11-01, for
the next runtime release: v4.36's). No host set the pool size or either exit, and none read the
counters (grep of QED64, lean4game, the widgets showcase and the proof sheets), so they are gone,
the counters inside 0036's guard path included: that path's freeze names them as its one
exception, and its two sites are 0036's again (with 0044's key). The pool is 24 Workers again
(`-sPTHREAD_POOL_SIZE=24` in `src/CMakeLists.txt`; `src/emscripten-pthread-pool.js` is deleted),
and the JavaScript contract lost `lean_wasm_task_manager_stat`, `lean_wasm_engine_probes` and
`lean_wasm_engine_guard_trips` (25 names). What stays of 0038: on wasm the standard workers are
counted and created detached; `wasm_knob` (r0038's parser) reads 0035's `LEAN_WASM_PARKED_DEDICATED`,
the one task-manager knob left; `LEAN_EXE_LINK_DEPS` relinks on a change to the export list.
Gone from the tools with them: `js/runtime-knobs.mjs`'s pool key and `runtimeStats`, node-runner's
`[rtstats?]` answer, `js/probes/thread-knobs.lean`, the ten `[0038]` gate checks and the unit
tests of all these; the gate checks the glue's pool of 24 statically instead. A host that still sets
`Module.pthreadPoolSize`, `LEAN_WASM_STD_SURPLUS_EXIT` or `LEAN_WASM_PARKED_IDLE_MS` changes
nothing. The text below describes 0038 as it shipped, in lean-v4.34.0-53cb11e, lean-v4.35.0-b081e7c
and lean-v4.35.0-0bf1fb2.

Every live pthread holds an Emscripten Worker, and in a browser each Worker is a V8 isolate of
~129 MiB in a renderer whose pointer-compression cage fits about 30 of them (EMBED-RUNTIME.md §6;
qed64 HARDENING #55, #69, #70). This patch gives the host the size of the pool and two opt-in ways
for an idle thread to give its Worker back, and counts the engine-stack guard of 0036. Every
default is 0037's; only the counters are new.

- **The pool size is the host's.** `-sPTHREAD_POOL_SIZE` is a JS expression that emsdk emits
  verbatim into the glue's pool loop. It now names a variable of `src/emscripten-pthread-pool.js`,
  a `--js-library` of the `lean` link pinned to emsdk 6.0.5 (another emsdk fails the link there):
  `Module.pthreadPoolSize`, read once when the glue is evaluated, an integer clamped to 0..64,
  else 24, the pool since 0019. A thread beyond the pool gets a Worker of its own when it starts,
  as before. node-runner, persistent-probe and snapshot-probe pass `LEAN4_WASM64_PTHREAD_POOL`.
- **`LEAN_WASM_STD_SURPLUS_EXIT=1`**: a standard worker exits while more of them live than the
  cap. `Task.get` in a pool task raises the cap by one while it waits and starts a worker when
  none is idle; without the knob the workers of such a burst stay for the life of the process. A
  worker leaves only at its idle wait (nothing queued) or its throttle wait, where the queue
  waits for the busy workers exactly as the throttled one would have (the argument, including
  `wait_any` waiters and workers not started yet, is in `object.cpp`). With the knob, a raise
  starts no worker when the live ones already fill the raised cap: it could only wait throttled
  and would leave at once, where before 0038 it stayed asleep (a busy worker that finishes takes
  the queue, as that sleeper would have). There is no hysteresis: a pool task that `Task.get`s
  again and again while every worker is busy starts a worker for each get, which leaves after it
  (each start a synchronous `pthread_create` round trip to the main JS thread), where without the
  knob the first such worker stays and is reused; key 6 of the counters below counts the starts,
  for the measurement that decides whether a host turns the knob on. On wasm, standard workers
  are now counted instead of kept as joinable handles, and created detached like dedicated
  threads: nothing ever joined them there, so this changes nothing until a worker exits.
- **`LEAN_WASM_PARKED_IDLE_MS=<ms>`**: a parked dedicated thread (`LEAN_WASM_PARKED_DEDICATED`,
  0035b) exits after that long without a task (clamped to an hour). A hand-off racing the deadline
  is safe: the task is set and the slot taken under the lock, and the woken thread runs it. The
  wait is one timed futex wait; timed sleeps on task threads have woken late in this build (0037
  measured 18 s for `sleep 1000`), so the gate measures how soon the idle threads leave.
- **The knobs are decimal digits.** `LEAN_WASM_STD_SURPLUS_EXIT`, `LEAN_WASM_PARKED_IDLE_MS` and
  0035's `LEAN_WASM_PARKED_DEDICATED` take digits only (then clamped); anything else (`-1`, `1e3`,
  ` 1`, `true`) is off, with one line on stderr. `strtoul` alone read `-1` as its maximum (an
  hour's timeout, 64 parked threads) and `1e3` as 1.
- **Counters, always on, observation only.** `lean_wasm_task_manager_stat(key)`: 0 standard
  workers live, 1 their cap, 2 the most ever live, 3 surplus exits, 4 parked threads, 5 idle exits,
  6 standard workers started; -1 for another key or before the task manager exists.
  `lean_wasm_engine_probes()` counts the questions the guard's two sites ask (the kernel's
  `scope_rec_depth` on its probe levels, `Core.checkSystem` on every 16th call; with
  `LEAN_WASM_STACK_PROBE_SLOTS=0` they are still counted, and never refused),
  `lean_wasm_engine_guard_trips(site)` the refusals at site 0 (the kernel) and 1
  (`Core.checkSystem`). The sites count around their own call of
  `engine_stack_has_headroom`, so that function, the probe, its interval, its headroom and every
  decision stay 0036's; the two callers' wasm frames may differ by a few bytes, nothing against the
  128 KiB of headroom. One relaxed atomic add per question (a question costs ~4 µs). All three
  are lock-free doubles, safe from the host's main JS thread; they are seeded exports.
- **Relinking.** The JS library and the export list are prerequisites of the `lean` link
  (`LEAN_EXE_LINK_DEPS`, `src/stdlib.make.in`), so an edit to either relinks, and `gen-exports.py`
  rewrites its outputs only when their content changes, so the dependency is a true one. The link
  still runs on every build: the Emscripten build's dummy shared-library targets touch
  `libleanshared*` each time (`src/CMakeLists.txt`), and those are prerequisites too.

**Dropped from the design after review** (r0038): a soft ceiling on the pool with held-back
thread starts, its overflow timer, shrinking the pool back to its initial size,
`Module.pthreadPoolStats()`, and the "pool pressure" cell that would have stopped threads from
parking. A held-back start can be released only from the main JS thread's event loop, so a host
that blocks that thread in a wasm call — QED64 does, at boot (`lean_wasm_load_snapshot_mem`) and in
its blocking `compile()` — could deadlock on a thread it held back; and shrinking on every release
churned Worker boots in exactly the band such a host configures. The native-symbol table (0039) is
expected to make each Worker cheap enough that the ceiling is not needed now (0039 measures it).
Also left out: `lean_wasm_compile` elaborating with `Elab.async` on unless the file says otherwise,
as native `lean` does. That changes a default, with thread and stack effects of its own, and
needs a decision of its own.

**2026-11-01:** the user closed the pool ceiling as "no" (architecture review D14), and any kernel
thread cap with it, withdrawing the 2026-10-12 approval of a soft ceiling with shrink. The runtime
has neither, and none is planned. The bounds are QED64's: HARDENING #59's pool hold and in-flight
request cap together, #69's thread budget, and `-DElab.async=false` (#70).

Gate, folded into the existing runs (the gate still boots 11 runtimes; on a runtime before 0038
every 0038 check is skipped with a note): the glue's pool loop reads the library's variable and the
three counters are exported (static); `LEAN4_WASM64_PTHREAD_POOL` -3, 4 and abc give pools of 0, 4
and 24; with the knobs on (the false-proof run, `--threads=2`, `js/probes/thread-knobs.lean`) the
standard workers of a `Task.get` burst fall back to the cap and parked threads leave within the
idle time plus 1 s, while with every knob unset (the smoke run, `--threads=2`, the same probe) the
workers of the same burst, past the cap, all stay and no thread parks, as before; the guard's
refusals are counted at Chrome's stack (kernel and Meta), and at the default stack it asks and
refuses nothing. Node: `LEAN4_WASM64_RTSTATS=1` makes node-runner answer a printed `[rtstats?]`
with `[rtstats] <json>` (`js/runtime-knobs.mjs`). Measured numbers: from the first gated build.

For hosts: a pool of other than 24 moves thresholds keyed to it, such as QED64's edit hold
(`lib/edit-coalescer.ts` holds while fewer than 6 pool Workers are free, "6 of the runtime's 24");
the two exits are for a host that has measured its reload behaviour with them (EMBED-RUNTIME.md
§3.1, §3.6).

## 0039 — wasm: native symbols through an in-module table; static link; exports = the JS contract (5343f2dfe9)

(Named before the gate's numbers, as 0038.)

The IR interpreter finds native code by name (`lookup_symbol_in_cur_exe`): a decl's boxed wrapper,
its `@[export]` name, a constant cell, a module initializer. Natively that is `dlsym` over the
dynamic symbol table (`lean` links with `-rdynamic`). On wasm `dlsym` searched the module's
EXPORTS, under `-sMAIN_MODULE=2`, so `gen-exports.py` exported every such name: 106,368 exports.
Each cost JavaScript in every Worker, main runtime and pthreads alike: a 49 MB glue
(`assignWasmExports` alone 37 MB), the dynamic linker's per-export bookkeeping and table growth
(`updateGOT`), ~129 MiB of JS heap per isolate (qed64 HARDENING #55; a renderer's 4 GiB
pointer-compression cage held about 30), a 2.4 s boot in Node. And every `dlsym` hit went
through JavaScript (`Object.keys(…).indexOf` over the exports, under the dynamic linker's lock).

- **The table.** `gen-exports.py --symtab` writes `lib/temp/lean_wasm_symtab.c` from the build's
  own C: every name the interpreter may ask for, sorted bytewise and front-coded (a whole name
  heads each block of 16, then `[shared-prefix byte][suffix] NUL`), with its kind and its address
  (a function pointer — a table index — or a cell's address, both fixed at link time), and the
  declarations copied from each defining file's own `LEAN_EXPORT` prototype, so every signature is
  exact. The selection comes from the archives the link uses (`--archives`, read with an nm that
  reads wasm objects), cross-checked against the C (B1: any difference stops the build), with
  per-kind floors (B2); the outputs are rewritten only when they change, with a manifest (count,
  kinds, FNV-1a-64 over `name NUL kind`, sha256 of the names). On the v4.34.0 tree (the 0037
  build, whose binary is r3's): boxed 90,208, export 228, cell 8,295, initializers 3 × 2,356 —
  105,799 entries, names 3,999,813 bytes front-coded (11,415,120 raw), the longest 1,554, FNV
  `b02d6ef8a9143ae4`; host clang compiles it for wasm64 in 1.3 s without a warning, and each of its
  97,504 function references has the signature of its definition in the archives (checked
  against the objects' own types). `mkMangledBoxedName` names the wrapper of a stem ending in
  `__` `…_00__boxed`, which the old classification missed: those 6 wrappers are boxed entries now
  (r3 exported none of them, so their decls ran interpreted), and their unboxed siblings — one
  with scalar parameters — are not "plain".
- **The plain functions stay out** (`INCLUDE_PLAIN = False`): the 29,538 all-object `l_*`
  functions without a boxed wrapper, which the interpreter would call natively once in the table,
  are their own measured step (0039b, below). This patch resolves exactly what r3 resolved:
  every name r3 exported for the interpreter is in the table but `initialize_libuv` (no Lean
  module names it), plus `lake_environment_add` (an `@[export]` the old seed lacked) and the 6
  wrappers above.
- **The lookup** (`src/library/wasm_symtab.cpp`): a binary search over the block heads, then at
  most one block's decodes, in C — no lock (the data is immutable), no JavaScript, no
  initialization, safe from any thread; ~330 ns a hit and ~210 ns a miss on the host over the full
  table. `lookup_symbol_in_cur_exe` calls it under `LEAN_EMSCRIPTEN`, with no fallback; 0017's
  EM_JS export `Set` is deleted. `initialize_ir_interpreter` asserts the table is not empty.
  Relaxed counters by kind; `LEAN_WASM_SYMTAB_TRACE` (`miss|hit|all[:prefix,…]`, clauses joined by
  `;`, strictly parsed: anything else traces nothing, with one warning) prints lookups on stderr;
  its parsed form is never freed, so a lookup on a detached thread during `exit()` reads no freed
  prefix.
  Exports `lean_wasm_symtab_stats(key)` (doubles, lock-free; EMBED-RUNTIME.md §2) and
  `lean_wasm_symtab_selfcheck(counts, fnv)` (a full decode: order, kinds, addresses, FNV).
- **The link is static** (no `-sMAIN_MODULE=2`). Nothing loads side modules, so the dynamic
  linking emcc calls experimental with pthreads goes, with its GOT, its per-thread `dlsync` and
  `dylink.0`; a missing table is a link error. `lean_dynlib_load` returns an IO error under
  `LEAN_EMSCRIPTEN` before any `dlopen` (`--load-dynlib`, `--plugin`, `Lean.loadDynlib`).
  `-sALLOW_TABLE_GROWTH=1` keeps what MAIN_MODULE set; `--emit-symbol-map` writes
  `bin/lean.js.symbols` (`index:name` of every function: the crash-triage map now that functions
  have no export names), which stays in the build tree (`stage-release.sh` leaves it out). At -O3
  the raw wasm import and export names are now minified; `Module["_x"]` names do not change.
  `-fPIC` stays: PIC objects already linked into MAIN_MODULE=2's fixed-address module, and
  dropping it changes every object (a cold build) for a gain to be measured separately. The table
  is an input and a prerequisite of the `lean` rule alone (`src/stdlib.make.in`): the linker flags
  are shared by every executable rule.
- **The export list is the JavaScript contract**, `src/emscripten-exports.seed.txt`, one name per
  line with its callers (QED64's runtime-touch contract): the 17 Lean/C entry points QED64 calls,
  `_main`, `_lean_wasm_reset`, the 0038 and 0039 gauges, and the three Emscripten built-ins hosts
  reach (`__emscripten_proxy_main`, `__emscripten_check_mailbox`, `_pthread_self`, now also bound
  on `Module`): 27 names (`_lean_wasm_reset`, which no host called, left it and the runtime with
  0045, the architecture review's R11a, and 0038's three counters, which no host read, with 0047,
  its D3b).
  749 names left it: 221 `@[export]` names (table entries now), 527 C++
  `lean_*` functions no JavaScript calls (the interpreter's keys are never C names: an
  `@[extern]` decl is reached through its boxed wrapper), and `initialize_libuv`. The generator's
  "runtime API defined but not in the seed" report is retired: "every `lean_*` C symbol is
  exported" serves nothing any more. `EXPORTED_RUNTIME_METHODS` is unchanged (QED64's contract
  needs `callMain`, `FS`, `ENV`, `getValue`, `stringToNewUTF8`; `ccall`, `setValue`,
  `UTF8ToString` stay).
- **The slim (iPhone) variant is retired**: CI's "Link slim (iOS) wasm variant" step and
  `gen-exports.py --slim`. The per-export glue it avoided is gone, Safari has no Memory64, nothing
  consumed `bin-slim`.

**Build checks** (`build.sh`): B1 and B2 in the generator (step 4b; `QED64_NM` names the nm; it
runs on the host and now writes into `lib/temp`, which make creates in the container, so the host
user must be able to write there: Docker Desktop maps the bind mount to that user, while rootful
Docker on Linux leaves it root's, and `build.sh` then stops before the generator with the reason);
B3 after the link (`check-link.py`): a `signature mismatch` in the link log or a
`signature_mismatch:` function in `lean.js.symbols`, or a table entry left undefined, fails the
build; other undefined symbols are compared with `link-undefined-allowlist.txt`, which the first
0039 link calibrated (empty; with its `# calibrated-from:` line any difference fails the build).
`import-release.sh build`'s `gen-exports.py --check` recomputes the selection and fails (exit 1)
when it differs from the build's manifest or the export list on disk.

**Gate**, folded into the existing runs (still 11 runtimes; on a runtime before 0039 every 0039
check is skipped with a note; a runtime is 0039 by its statically linked `lean.wasm`, or a glue
with 0038's names but without 0017's export-set gate, not only by the export S2 looks for): static
S1 (no generated name bound on `Module`, `lean.js` under 1 MiB, no `dylink.0`, no GOT import, few
exports, no trace of 0017), S2 (every contract name bound
on `Module` to a function export, through the glue's own bindings; from the repository with the
seed, packaged with `js/runtime-contract.mjs`'s copy), S6 (the [GLUE] surface QED64's worker and
node-runner reach into, EMBED-RUNTIME.md §5), and that `callMain` ran `main`; G2 (the persistent
probe's `SYMTAB` line: a fresh self-check, the kinds and FNV against the build's manifest, lookups
made), G3 (no Init/Std/Lean initializer missed in the legacy and `module` runs, no replay), G4
(`Lean.versionString` and `Lean.Meta.simpExtension` read from their cells), G5 (a function calling
plain core functions computes its value; whether `Lean.Name.append` ran native is reported, and
required since 0039b adds the plain functions), G6 (timing, informational), G7 (no lookup in any
run missed a `lean_*` name; with `--baseline-exports <r3's lean.wasm>` (an option
removed 2026-11-01), none missed a name r3 exported). `js/probes/symtab.lean` rides on the
legacy run. `js/exports-audit.mjs` lists what
consumer trees touch against the contract and S6, reading a chain such as `globalThis.Module.X` at
every link: over lean4game (client, served worker, relay) and the widgets showcase it reports
every name covered (`ENVIRONMENT_IS_PTHREAD`, the showcase's typeof-guarded UX probes, is a test
reach-in S6 reports); over QED64 (worker, pipeline, lib, tests, embedding) and the proof sheets,
one name, `HEAPU8`, in `globalThis.Module.HEAPU8?.buffer` (QED64 `pipeline/snapshot/resident-probe.mjs`,
the proof sheets' `scripts/browser-check.mjs`): the last fallback after `Module.wasmMemory` and
`wasmMemory`, and dead, as no glue of this line sets `Module.HEAPU8` (it is not a runtime method
the link exports). It is left UNGUARDED rather than listed: the consumers can drop it.

**Snapshots**: every table index and static address moves, so every `.snap` is rebaked for the
new build id (as for any build). Init replay should get cheaper: `runModInitCore` lookups (2.4k–4.7k
per import with extensions) no longer cross into JavaScript.

**Explicitly unchanged**: 0036's engine-stack guard (no edit to `stackinfo.cpp`,
`interrupt.cpp`, `CoreM.lean`, the probe, its slots or the stack sizes). The link can still move
native frame sizes — 537 C++ functions are no longer exported and may now be inlined
(`lean_wasm_native_stack_ok` among them) — so `stack-margin.mjs` measures, per deep-recursion
probe (Fin 40 `decide`, nested `have`, a `<;>` chain, `decide +kernel`), the smallest pthread
stack it survives and passes with: r3 against the first build below.

**Measured** on the first build, which is 0039b's runtime (570d16f926, build id
`wasm64-992464a0796331dc`, 2026-10-12; 0039 alone was never built), against r3, host Node 26.3:

- **Sizes.** `lean.js` 146,441 bytes (r3 48,975,090). `lean.wasm` 108,059,248 (r3 109,885,165);
  its code section 95,052,459 bytes in 159,336 functions (r3 91,353,467 in 146,246: +3.70 MB,
  +13,090 functions, the ones the table now keeps that wasm-opt could inline into an only caller
  and drop before). The link reports no undefined symbol; `link-undefined-allowlist.txt` is
  calibrated from it (empty).
- **Node boot**, default 24-Worker pool, two runs each: `--version` printed after 0.58–0.61 s
  (r3 3.04–3.20 s); the process's RSS 15 s later 0.95–0.96 GB (r3 9.95–10.17 GB).
- **Stack margins** (`stack-margin.mjs`, smallest `LEAN4_WASM64_PTHREAD_STACK_MB` in MiB, ±0.02;
  a Chrome Worker is 0.68):

  | probe | r3 survives | r3 passes | 0039b survives | 0039b passes |
  |---|---|---|---|---|
  | `decide`, Fin 40 × Fin 40 | 0.427 | 0.998 | 0.427 | 0.998 |
  | 25 nested `have … := by` | 0.69 | 2.771 | 0.661 | 2.917 |
  | `<;>` chain of 25 `trivial` | 0.427 | 1.115 | 0.427 | 1.174 |
  | `decide +kernel`, Fin 120 × Fin 120 | 0.427 | 1.233 | 0.427 | 1.233 |

  At Chrome's 0.68 the nested `have` now ends in Lean's error where r3 lost the thread; the two
  elaborator probes need ~5% more stack to pass. That 5% is V8's, not the code's (overflow traces
  at a fixed stack with the guard's probe off, `node --stack-trace-limit`): both builds overflow
  through the same functions, the same 34.8 frames per `evalTactic` level, and each of those
  functions is byte-identical between them but for addresses and call indices; no interpreter
  frame appears in either. What differs is how V8 enters wasm from JavaScript: each level passes
  through one C++-exception trampoline (`invoke_jjj`, JS) that calls the wasm function by its
  table index, and V8 makes that call through its generic JS-to-wasm wrapper, whose frame is
  larger, until that function has been entered so 1,000 times (`--wasm-wrapper-tiering-budget`),
  unless the wrapper for its signature was compiled when the module was instantiated, as V8 does
  for exported functions. r3 exported ~106k functions, so every signature had a compiled wrapper
  from the start; 0039 exports 27. With `--wasm-wrapper-tiering-budget=1` or
  `--no-wasm-generic-wrapper` the two builds reach the same depth (25 nested `have` at 2.0 MiB:
  206 and 206 levels with default tiering, 194 and 194 Liftoff-only; the chain at 0.9 MiB: 90 and
  90), against 206 / 195 and 90 / 84 without. So only the first ~1,000 entries of a function
  through a trampoline cost the extra stack: the first proofs of a session. Left as it is in
  0039; 0040 (native Wasm exceptions) removes the trampolines, and with them this effect.
- **Gate**: G6 `symtabProbe 20000` 24 ms (0039b: native `Lean.Name.append`).

**Still to be measured**: the per-Worker JS heap and renderer RSS in Chrome (QED64's HARDENING #55
method; EMBED-RUNTIME.md §6); persistent compile and snapshot init-replay timings against r3.

For hosts: the contract and every `Module["_x"]` name are as before. Do not reach a raw
`wasmExports["x"]` (minified now); expect `Dynlib.load` to fail; rebake snapshots.

## 0039b — wasm: all-object core functions run native from interpreted code (84ffd48cb1)

(Named before the gate's numbers, as 0038.)

0039's table holds what r3 resolved. One kind of name was never there: an `l_*` function without a
boxed wrapper. `lookup_symbol` probes the wrapper first and then the plain stem, and natively
`dlsym` finds the stem (`lean` links with `-rdynamic`), so native `lean`'s interpreter calls the
compiled function. On wasm none was ever exported (all ~119k plain `l_*` functions would have
added ~18 MB of wasm), so interpreted code — package code, `#eval`, the `[init]` replay of
package modules — interpreted every such core function it called, from the shipped `.ir`.

- **The table holds them** (`gen-exports.py` `INCLUDE_PLAIN = True`), kind `plain`. That switch
  and the gate's `EXPECT_PLAIN_NATIVE`, kept for an A/B against 0039, have since been removed (0045).
  `requiresBoxedVersion` (LCNF `ExplicitBoxing`) is false exactly when a function has parameters
  none of which is scalar, borrowed or void, no scalar result, is not `extern` and has at most 16
  parameters: each plain function takes owned objects and returns one, the ABI `call` (`curry`),
  `PAp` and `call_boxed` (closures) already use for a wrapper, and with no borrowed parameter
  `call`'s fix-up for wrappers does not apply. No interpreter code changes (two comments do). The
  generator refuses a plain entry whose prototype is not `lean_object* f(lean_object*, …)` with 1
  to 16 parameters — a wrapper the classification missed, as the `_00__boxed` ones once were — and
  B2 gains a plain floor (25,000).
- **On v4.34.0** (the 0037 tree): 29,538 plain functions (the design's 29,550 counted the 6
  `_00__boxed` wrappers and their 6 unboxed siblings, which 0039 classifies correctly), every
  prototype all-object with 1 to 16 parameters; 135,337 entries (boxed 90,208, plain 29,538,
  export 228, cell 8,295, initializers 3 × 2,356), names 4,825,216 bytes front-coded (14,273,595
  raw), FNV `04f6ca09e96eac38`. The 47.8 MB TU compiles for wasm64 in 1.6 s (538 MB RSS) without
  a warning; its object's data grows from 4.98 to 6.08 MB and its element segment from 0.28 to
  0.36 MB; each of its 127,042 function references has the signature of its definition in the
  archives. On the host every name resolves to its own entry, ~290 ns a hit, ~105 ns a miss.

What changes for interpreted code:

- **Speed.** Its calls into these functions are native, as with native `lean`: init replay and
  package compiles should get faster (to be measured: G6, the persistent compile and snapshot
  replay timings).
- **Heartbeats and cancellation** (review N3). Every interpreted call runs `check_system`, which
  counts one heartbeat and checks for an interrupt; a native callee does neither. Interpreted
  code that calls core functions spends fewer heartbeats (`maxHeartbeats` outcomes and
  `count_heartbeats` can move at the margin), and inside a core function a cancellation is
  noticed only where its compiled code checks for one — both as with native `lean`.
- **Stack** (review B2). A native frame takes far less engine stack than the interpreter's
  `eval_body` → `call` recursion, so interpreted recursion through core functions gains headroom.
  But the table takes the address of 29,538 more functions, so wasm-opt can no longer inline one
  into its only caller and drop it: a native path can gain a frame. 0036's guard is unchanged
  (no edit to `stackinfo.cpp`, `interrupt.cpp`, `CoreM.lean`, the probe or the stack sizes).
  Measured with 0039 (above, one build for both): +3.70 MB of code against r3 (estimated at most
  4.8 MB); on the paths of the four deep probes no frame was gained (the same frames per level).
- **Snapshots.** A partial application of such a function made by interpreted code is a closure
  over its native address now, not an interpreter stub carrying the declaration, so snapshot bytes
  differ (they are rebaked for the new build id anyway).
- **Name collisions** (review r0038). Lookups are by mangled name, so an interpreted declaration
  whose name mangles to a plain core function's — a file that does not import the defining
  Std/Lean module and defines the same name (without a package its declarations get the bare
  `l_` prefix) — now resolves to the core's native code: the core body runs, a call with another
  arity traps in `call_indirect`, and a constant of that name reads the function's table index
  as a cell. Native `lean` does the same (`dlsym` finds these symbols), and r3 had it already for
  boxed wrappers and cells; 0039b widens it by 29,538 names. With N3 above: adversarial input can
  reach core native code by a name collision, as natively; nothing guards against it.
- **Pairing with an import's oleans.** A runtime-only release requires that the stdlib's
  generated C changed no function other code reaches by name (0036 added names to
  `Lean/CoreM.c`; 0037 renumbered only private specializations of `Lean/Shell.c`). The rule now
  covers these functions too: before, a changed one ran from the oleans' IR.

**Gate**: G2 requires plain entries in the running table (and the build manifest's counts),
G5 requires `[symtab] hit plain l_Lean_Name_append` and `x0.x1.x2` from `symtabProbe 3`; G6 times
`symtabProbe 20000` (informational: r3 and 0039 interpret `Lean.Name.append`, 0039b calls it
natively). Every other check must pass unchanged; a moved heartbeat limit in their output is a
finding to explain (above), not to recalibrate away.

**Measured** with 0039 (above; 0039 alone was not built, so its share of the code section is not
separate): G6 24 ms; the stack margins, whose overflow traces show no interpreter frame, so 0039b
does not move them. **Still to be measured**: the persistent compile and init replay timings
against r3, QED64's compiler battery.

## 0040 — wasm: native Wasm exceptions (legacy encoding), with a per-build funclet guard (45f3669d64)

The runtime's C++ (kernel, IR interpreter, task manager, compactor, libc++) is compiled with
`-fwasm-exceptions -sWASM_LEGACY_EXCEPTIONS=1` instead of Emscripten's JS-based exceptions
(`-sDISABLE_EXCEPTION_CATCHING=0`). Under the JS mode every call out of a C++ frame with a landing
pad (a destructor or a `catch`; 6,124 call sites in 679 functions of the 0039b binary) went
wasm → JS `invoke_<sig>` trampoline → JS-to-wasm → callee, ~40 ns and three extra engine frames
each, with BigInt conversion of every 64-bit argument; a C++ throw was a JS throw caught by the
nearest trampoline. Now a throw is a wasm `throw` with the C++ tag and the engine unwinds. Generated
Lean C has no EH and compiles to the same objects (only function indices shift in the link).
Research and measurements behind the decision (2026-10-13, scratch relinks of 0039b's tree, Node
26.3): interpreted code ~6x, elaboration ~2.4x and `decide +kernel` ~3.4x faster, import unchanged;
glue −26 KB, `lean.wasm` −1.8%; 95 `invoke_*` and 13 EH-helper imports gone.

**Why the legacy encoding.** It keeps the floors (Chrome/Edge 95+, Firefox 100+, Node 17+; this
runtime's own floor stays Memory64's: Chrome 133, Firefox 134, Node 24); exnref, the standardised
encoding, would raise Chrome/Edge to 137 and Node to 24.15, and Emscripten's maintainers call it less
mature. Legacy is "deprecated" in the spec but shipped by V8 and SpiderMonkey with no removal date;
SpiderMonkey logs a deprecation warning per instantiation (console noise). The flag is pinned so
an Emscripten default flip cannot move the floor; a later move to exnref is a recompile of the C++.

**The old "miscompile"** (the comment this patch replaces; PATCHES "Explicitly unchanged"): both
recorded traps — `initialize_Lean_Shell` (upstream 1aa6036d1f, 2026-01) and
`readModuleDataPartsOfMod` (780a1d556f, 2026-07) — were direct calls from generated C to externs
with another arity. wasm-ld binds such a call to a `signature_mismatch:` stub whose body is
`unreachable` (a warning, not an error) and Binaryen inlines it at -O3; that traps in every EH mode
and was fixed by correcting the externs (aaa039aec9, b6b649fe64). Native EH was not retried after.
0039's check-link (B3) fails a build on such a stub, and today's tree has none.

**The funclet guard** (`check-eh-funclets.sh`, build.sh step 5b). Wasm EH uses LLVM's funclet IR,
where WinEHPrepare rewrites a call inside a catch handler that lacks its funclet bundle into
`unreachable`; two open LLVM bugs create such calls (#226286 GVN scalar PRE, #229448 JumpThreading;
both reproduce on emsdk 6.0.5 at -O2/-O3, silently). The guard compiles every C++ translation unit
of the build (exact commands from `compile_commands.json`, now exported) and the EH-mode system
libraries (libc++, libc++abi, libunwind via embuilder) a second time with `-mllvm -disable-cleanups`,
which switches that rewrite off: the objects must be identical, and three positive controls
(`eh-funclet-controls/`, the two bugs' shapes) must differ, or the build fails. Workaround flags
exist (`-mllvm -enable-scalar-pre=false`, `-mllvm -jump-threading-threshold=0`) if it ever fires.
Both bugs are still open at emsdk 7.0.0's LLVM (84ba7b37f0; #229448's fix, #229465, unmerged), so
the guard stays with the emsdk 7 move (0048); it replays the system libraries' compiles one directory
deeper there (`<cache>/build/wasm64-emscripten/…`, emscripten#27694, 6.0.10). On the first 7.0.0
build (the emsdk7-eval trial, bd4560f0a3, 2026-11-17) it passed: the controls differ; 124 C++
translation units, libc++ 58, libc++abi 18 and libunwind 1 sources identical.

**What changes on failure paths** (hosts: EMBED-RUNTIME.md §6):
- A V8 stack overflow (`RangeError`) is unchanged: V8 marks it uncatchable by wasm, so no C++
  handler or destructor runs and the pthread dies as before; traps likewise.
- A catchable JS exception crossing C++ frames — Emscripten's `"unwind"` (a pthread's `exit()`, a
  thread woken after another thread crashed) or `ExitStatus` — now runs the destructors of the frames
  it crosses (it passed through untouched before); `catch (...)` still does not catch it.
- Such an exception crossing a `noexcept` frame now ends in `std::terminate` → `abort()`. Measured:
  in persistent mode (`lean_wasm_compile` on the main runtime thread, 0037), a task pthread that
  overflows while the main thread waits in `Task.get` (libc++ `condition_variable::wait`, noexcept)
  now aborts the runtime (`onAbort`) where it ended in `unwind` before. QED64 decided (2026-10-13)
  to report it as a runtime abort (its persistent mode runs only the header compile in the browser).
- `abort()` escapes as `RuntimeError: unreachable` instead of `RuntimeError: Aborted(...)`;
  `onAbort` and its printed line are unchanged. An uncaught C++ exception reaches JS as a
  `WebAssembly.Exception` (before: Emscripten's `CppException`), both without a message.
- An indirect call with the wrong arity traps in `call_indirect`; through a JS trampoline surplus
  arguments used to be dropped silently.
- 0036's engine-stack probe catches its own RangeError in JS and is unaffected; unwinding a C++
  throw near the limit needs ~0.6 KB instead of 25–47 KB, so the guard's 128 KiB reserve only gains.

**Gate**: the kernel deep-recursion probe (`js/probes/deep-recursion-kernel.lean`) no longer
overflowed Chrome's stack at Fin 120 — the kernel's check got ~2x cheaper in stack — so it is
Fin 320 now (on 0040: Fin 160-320 trip the guard at 0.68 MiB, Fin 240 checks at 0.9, Fin 320 still
trips at 1.0), and the two kernel checks (the kernel's error; the kernel guard's counted refusal)
keep testing the guard. Every other check passes unchanged.

**Measured** on the first build (64d6ebb7b4, build id `wasm64-086ef19b1135d43b`, 2026-10-13, host
Node 26.3), against 0039b's (570d16f926):
- Sizes: `lean.wasm` 106,335,440 bytes (108,059,248), `lean.js` 119,980 (146,441). The link adds no
  undefined symbol; the funclet guard passed: 3 controls differ; 123 C++ translation units, libc++
  57, libc++abi 19 and libunwind 1 sources identical. Gate: 56 checks passed.
- Speed (one file, `Elab.async false`, 3 alternating runs each, phases by `IO.monoMsNow`; same
  output): interpreted `#eval fib 27` 948-951 ms → 164-167 ms; 30 `omega` + 2 `simp` + `decide`
  over Fin 6 1112-1124 → 452-503 ms; `decide +kernel` over Fin 60 × Fin 60 2182-2219 → 644 ms (one
  run 1058); the whole run 7.4-8.8 s → 4.0-4.6 s. Boot and `import Lean` unchanged.
- Stack margins (`stack-margin.mjs`, MiB, survives / passes; Chrome 0.68):

  | probe | 0039b | 0040 |
  |---|---|---|
  | `decide`, Fin 40 × Fin 40 | 0.427 / 0.998 | 0.427 / 1.042 |
  | 25 nested `have … := by` | 0.661 / 2.917 | 0.661 / 2.683 |
  | `<;>` chain of 25 `trivial` | 0.427 / 1.174 | 0.427 / 1.086 |
  | `decide +kernel`, Fin 120 × Fin 120 | 0.427 / 1.233 | 0.427 / 0.647 |

  The guard's floor does not move; the kernel check now fits Chrome's stack at that size; the
  elaborator probes need 7-8% less; the Meta `decide` probe 4% more (deterministic; not explained).
- Persistent mode (`persistent-probe --cases ok, task overflow, ok`): 0039b ends the overflow case
  in `unwind` and goes on; 0040 aborts (`ABORT:`), as described above.

**Still to be measured** (by the hosts, on the staged release): Chrome and Firefox (QED64), the
lean4game lanes, the proof sheets' Chrome lane.

## 0041 — wasm: keep the closure-application entry points out of line (engine stack per monadic level) (53cb11e6d6)

**What happened.** Binaryen's post-link optimizer inlines a function that has a single caller,
whatever its size. In r3's `MAIN_MODULE` link every `lean_*` runtime function was exported, which
kept them out of line. Since 0039's static link nothing exports them, and `lean_apply_n` became the
only caller of `lean_apply_16` and `lean_apply_m`. Both were folded into it: `lean_apply_n` went
from 0 locals and 913 bytes to 26 locals and 4,037 bytes. `lean_apply_n` runs at every level of a
monadic continuation chain (EIO `bind` → `lean_apply_2` → `lean_apply_n` → `lean_apply_1` →
`bind` …), the shape a generic `for`/`forM` over a monad takes when it is not specialized, e.g. in
interpreted package code. Every r3-exported function was compared by its locals: `lean_apply_n` is
the only runtime function whose frame grew this way.

**How it showed.** The proof sheets' bake of a 4,824-module entry (WaterproofGenre, Verbose,
Bewijzen.Customlib): `finalizeImport` runs an interpreted extension's import handler whose loop
nests one level per imported module, and it overflowed Node's default 4 MB pthread stack
(`RangeError` in post-import setup) on 0039b and 0040, where e1a79c1 gets through. Not native
exceptions: 0039b (JS exceptions) fails the same way. The browser never runs that handler for the
proof sheets (every sheet boots from a snapshot of its exact import closure).

**The fix.** No source change: `lean_apply_16` and `lean_apply_m` are exported, in their own
section of `src/emscripten-exports.seed.txt` ("kept out of line", not called from JavaScript; the
contract copy in `js/runtime-contract.mjs` tags them 0041, which only the repository's seed
requires, since no glue marker tells 0041 from 0040). An exported function is never inlined into
its caller, as in r3. Two other approaches were measured and dropped: calling `lean_apply_m`
through a volatile pointer (C++) left `lean_apply_16` inlined and moved nothing; a global cap on
one-caller inlining (`--one-caller-inline-max-function-size` at 20, 100 or 400) fixed the chain but
made the elaborator probes need 3-11% more stack (fin 1.071, have 2.874-3.005, chain 1.159-1.203
MiB), because inlining large single-caller Lean functions saves frames there.

**Guard.** `check-link.py` (build.sh, after the link) fails the build when any of `lean_apply_1` …
`lean_apply_16`, `lean_apply_m`, `lean_apply_n` is missing from `lean.js.symbols`, i.e. inlined
into its caller: it fails on the 0040 binary (`lean_apply_16`, `lean_apply_m`) and passes on 0041.

**Measured** on the first build (53cb11e6d6, build id `wasm64-5650321f3f58aeb0`, 2026-10-15, host Node 26.3):
- Sizes: `lean.wasm` 106,335,445 bytes, `lean.js` 120,123 (two more bindings). `lean_apply_n` 0
  locals and 913 bytes, as r3; EIO `bind` inlined into its boxed wrapper, as in r3 and 0040.
- The proof sheets' entry (their probe, QED64's node-runner, a `worker_threads` stack wrapper; full
  traces): bytes per chain level and the entry at Node's default 4 MB:

  | runtime | bytes per level | entry at 4 MB |
  |---|---|---|
  | e1a79c1 (r3 era) | ~637 (3,292 levels in 2 MB) | passes (needs 2-3 MB) |
  | 0039b | ~909 | overflows (passes at 6 MB) |
  | 0040 | ~1,002 | overflows |
  | 0041 | ~706 (2,970 levels in 2 MB) | passes |

  The ~70 B per level still above e1a79c1 are 0040's native-exception frames.
- Stack margins (`stack-margin.mjs`, survives / passes, MiB; Chrome 0.68): identical to 0040's —
  fin 0.427 / 1.042, have 0.661 / 2.683, chain 0.427 / 1.086, kernel 0.427 / 0.647. Interpreted
  recursion (`sumTo`, deepest at 0.68 MiB): 812, as 0040 (e1a79c1: 412).
- Speed (0040's perf file, 3 alternating rounds against 0040): the same within noise.
- Gate: 56 checks passed (deep recursion at Chrome's stack: the Meta and kernel errors, the thread alive).

## Upstream import: Lean v4.35.0 (branch `import/v4.35.0`)

The line's base moves from v4.34.0 to the `v4.35.0` tag by a merge (`3c0f24c445`), with the
procedure of `RELEASE-PIPELINE.md`. The line is master-based. Its merge base with v4.35.0 is
master PR 14729, and the v4.34.0 release-branch backports it carried (PRs 14788, 14791, 14833,
14838, 14849, 14477, 14938, 15104) arrive as their master originals.
- **Conflict resolutions** are in the merge commit's message:
  - 11 upstream-only files taken from v4.35.0, among them `Server/InfoUtils.lean`, which drops
    backport #15104;
  - `lean.h`/`object.cpp`: v4.35.0's reference-count rework, with the old duplicate
    `lean_dec_ref_cold` deleted;
  - `stdlib.make.in` keeps `LEAN_WASM_SYMTAB` and takes upstream's
    `CMAKE_DYN_EXE_LINKER_FLAGS_MAKE`, which is empty under Emscripten;
  - `Shell.lean` keeps both imports;
  - stage0 is v4.35.0 with the two pointer-width gates re-applied (`stage0-line-edits.patch`
    refreshed).
- **`lean_uv_os_getpid` without libuv** (`30d45eced3`). Since v4.35 (#14811), `lean -c <file>`
  names its temporary file after the process id (`writeFileAtomically` → `IO.Process.getId`), and
  the Emscripten stub aborted. It now returns libc's `getpid()`. `lean -c` writes the same C as on
  0041.
- **Drift review** (4 areas, each finding verified): no blocking finding. 0035 holds with #14982
  (thread-local heartbeat), and 0041 with #14969 (`lean_apply_m`). The kernel equals v4.35.0
  (`reduce_native` removed upstream, #14953). Notes for consumers:
  - #15133 removed `Lean.Server.findCmdParsedSnap`, `findCmdDataAtPos` and `findInfoTreeAtPos`
    (moved to `Lean.Language.Lean` / `Lean.Elab.InfoTree.Util`);
  - #15159/#15391: library-suggestion symbol frequencies are now computed on first use, over all
    imported theorems.

## 0042 — wasm: `module` files on a shared environment see every loaded module publicly; imports at `.server` (b081e7c041)

**The bug (pre-existing, live on 53cb11e).** wasmCompile's cache and every snapshot (the resident
registry) import once, as for a legacy file (`isModule := false`). 0034's `setIsModule` then gives
each file its header's flag. Stock `finalizeImport` builds the PUBLIC constant map, the scope of a
`module` file's public signatures, only `if isModule`, and `setIsModule(true)` flipped the flag
without building it. Measured on 0041 and v4.35, and by the QED64 session on the live site through
the resident FileWorker:
- every public declaration of a `module` file resolved no imported name: the public scope held 0
  constants, against 133,315 through the 0041 CLI and 127,639 on stock v4.35 for
  `public import Lean`;
- `module` / `public def pubN : Nat := 4` gave "Unknown identifier `Nat` … imported privately";
- the one-shot CLI, which imports per file with the header's flag, never had it.

The gates missed it: the 0034 `module` probe only printed the flag and declared nothing public.

**Not the `.olean.private` parts.** Research of 2026-10-22 (11 agents; summary in
`work/v4.35/PLAN.md`) found:
- the failure is identical with every `.olean.private` present or deleted;
- stock itself at `.private` with `isModule := true` builds an empty public map, because no module
  counts as publicly imported at that level;
- the cause is one environment shared between files of different module-ness and import flags,
  made a module after import.

**The fix.** A shared environment's header carries ANOTHER file's import flags (the bake probe's,
or the first compile's). Its key is the module names alone, and the resident resolver also serves
"covering" environments. So `Environment.setIsModule` (moved below `finalizeImport`), on entering
the module system, treats every imported module as publicly imported in both phases:
- `base.public` is rebuilt by `publicConstantMapOfHeader`: `finalizeImport`'s loop over every
  module with data, its `moduleData` (the base `.olean` part), merged with `subsumesInfo`;
- `header.modules` gets `isExported := hasData` and `irPhases := .all`. Those flags feed the
  `public meta`, `@[inline]`/specialize visibility and namespace checks. The wasm build loads every
  module's IR (needsIR wherever data), so `.all` claims nothing absent;
- the snapshot loaders apply `setIsModule false` to what they load, so every registry environment
  is a legacy import and a `module`-baked snapshot is rebuilt like the rest.

This is a superset of stock that the user accepted, rather than an exact public scope or a second
environment per module-ness (a second Mathlib snapshot). A `module` file served a shared
environment may use, in public signatures and in either phase, anything the environment loaded:
- privately or `meta` imported modules;
- the modules of a covering umbrella;
- for an `import all`ed module on a tree that ships `.olean.private`, its private part. The browser
  never mounts those.

The flags it read before were narrower but wrong. The reviews found three failures, each now gated
or covered:
- a covering environment left out modules it reached only privately (`public import Std.Time`
  served by the Lean closure);
- the first file's `meta` flags made a later file's `public meta def` fail ("not accessible here");
- a `module`-baked snapshot was never rebuilt.

**Cost.** One hash map per `module` file header:
- natively for all of Mathlib (639,019 entries): ~55 ms to build, ~23 ms to MT-mark on entering a
  task, ~54 ms to free, ~29 MB while the file's environment lives;
- not memoized: wasmCompile rebuilds per compile of a `module` file, and the resident FileWorker
  rebuilds per header processing;
- legacy files and every bake pay nothing;
- wasm timings at umbrella scale: measured at the [Q] rebake.

**`.server` instead of `.exported`.** `processHeaderCore` (CLI and snapshot bakes) and wasmCompile
import at `OLeanLevel.server`, the stock editor's level for a `module` file.
- The only difference from `.exported` on wasm is `serverBaseExts`: the `.olean.server` entries of
  six extensions (declaration ranges, docstrings, inherited and Verso docstrings, module docs). No
  compiled output changes.
- Before this, hover in the browser showed no imported docstring (QED64, live site: `List.map`,
  `Finset.sum`; `Nat.add_comm` has none upstream).
- Imported declaration ranges load too. They cannot drive go-to-definition in the browser:
  `locationLinksFromDecl` needs the module's `.lean` source, and no tree ships sources.
- QED64's and lean4game's slim trees KEEP `.olean.server`: `unpack --slim`, the bake overlays and
  the browser mount drop only `.olean.private`. Their snapshots therefore grow, measured natively
  as +9.2 MB on the Init closure (~+7.5% of the 122 MB init snapshot). Estimated: +50-57 MB on the
  1,127 MB Mathlib snapshot, with the post-load heap growing likewise. To be measured at the
  [Q]/[G] rebakes; lean4game re-baselines `expectedRaw`.
- A tree without `.olean.server` falls back to the `.olean` data (`serverData?` → `moduleData`).
- Message changes, all toward stock:
  - a legacy file's `@[inherit_doc X]` no longer warns "X does not have a doc string";
  - doc-printing commands and the DocsOnAlt linter now see imported docs.
- The old rationale, "WASM builds only have .exported level files", was stale. Every pack has
  shipped all three facets since 4.34; mathlib-essential carries 868 MB of `.olean`, 60 MB of
  `.olean.server` and 2,154 MB of `.olean.private`.

**Unchanged on purpose.** Stock imports a legacy file at `.private`: every proof, every
non-`@[expose]` body and the private declarations. At `.server` a legacy file sees the exported
view of module-system libraries. For `import Lean`, that is 82,715 axioms against 12 on stock, so
`decide` on `Nat.toDigits 10 123` fails and `#print Nat.add_zero` shows `<not imported>`. A
`.private` Mathlib snapshot is ~2.5× larger and overflows the compactor (see the v4.34 import's
known limitation). That level waits on lean4game's sweep of every level solution through wasm.

**Gate** (`js/gate.mjs` block 6; probes `module-private-import`, `module-meta`, `module-file`,
`module-no-import`, `legacy-docs`, and the legacy probes). The cases run twice each through
lean_wasm_compile in one runtime:
- a `module` file importing Lean privately creates the cache entry and must compile its public use
  of `Lean.Expr`, which pins the superset;
- a `public meta import Lean` file must reach Lean's elaborator in a `public meta def`;
- the CLI's `module` file must resolve `Lean.Name` and `Lean.Expr` in public defs;
- Init alone, with an `@[expose]` def and an exported `rfl`;
- the rebuilt public scope must contain the CLI import's;
- a legacy file after `module` files stays legacy;
- imported docs and ranges must load, CLI and compile, module and legacy, when the tree ships
  `.olean.server`.

The legacy `decide` gap prints as a note. Calibrated on 0041:
- every `module` case fails there ("Unknown identifier `Lean.Name`/`Nat`/`Lean.Expr`");
- the public scope is 0 against the CLI's 133,315;
- no docs load.

The resident FileWorker and snapshot-loaded paths were not in this gate (no snapshot bake) until
block 7 (R10, 2026-11-01): an `init.snap` the gate bakes itself and loads through
`lean_wasm_load_snapshot_mem`, a real Mathlib header (`--mathlib-lib`), and QED64's resident FileWorker
driver when its adoption passes it in (`--resident-probe`, `--resident-snap-dir`; the facts through the
FileWorker need its `--probe-file`), each fact against a
fixed stock v4.35.0 value with an explicit allowlist (the superset public scope, `decide` on unexposed
bodies, `.server` docs, the covered superset). Natively, a legacy environment saved and read back
self-contained keeps `header.modules`/`moduleData` and rebuilds the same map. QED64 adds module cases
to its corpus at the [Q] re-pair.

## 0043 — wasm: the runtime allocates with Emscripten's mimalloc (`-sMALLOC=mimalloc`) (d3ba1a49ef)

**The problem.** Emscripten's default allocator, dlmalloc, serializes every allocation behind one
global lock. Lean 4.35 has no small-object allocator of its own here (`USE_MIMALLOC` is off under
Emscripten), so every Lean object goes through that lock, and Lean's worker threads queue on it.
QED64's first `exact?` builds the library-search index (the profiler's "lazy discriminator import
initialization", ~99% of that call) on all of its Lean workers, and it got slower with each worker:
x2.1 per doubling, 56.6 s with QED64's eight against 5.9 s with one. Natively the same index takes
1.8 s on 14 threads.

**The change.** `-sMALLOC=mimalloc` in `EMSCRIPTEN_LINK_SETTINGS` links Emscripten's mimalloc port
in place of dlmalloc. It takes its memory from emmalloc, which grows the wasm memory as before
(`ALLOW_MEMORY_GROWTH`). Link-only: no compiled object changes except `util/ffi.cpp`, which embeds
the link flags, and no `.olean` changes (every `.olean`, `.olean.server`, `.olean.private` and
`.ilean` of the A/B build was byte-identical to b081e7c's). Lean's own mimalloc (`USE_MIMALLOC`)
stays off and untried: the comment that said mimalloc cannot grow wasm memory (122ffe73dd, wasm32)
was retracted by 01a8cc1e65, whose author found the real cause in stale-extern stubs (b6b649fe64),
and 9fed1e0ea3 restored it verbatim for an unrelated test. It is rewritten.

**Measured** (QED64's A/B, 2026-11-14: b081e7c041 against b081e7c041 plus this flag alone; kernel
control A' byte-identical to the served `wasm64-36d7f415704473d9`; Chrome headless, two runs per arm,
ABBA order; report `qed64/work/mimalloc-ab-2026-11-14/REPORT.md`):
- index build at 1/2/4/8 workers: 5.90/12.3/25.5/56.6 s with dlmalloc, 5.0/3.3/2.65/2.44 s with
  mimalloc (x0.79 per doubling); a 29-tactic document that builds its own indexes cold at 8
  workers: 75-80 s against 6.5-6.8 s;
- committed wasm memory: +148 to +328 MiB after the first `exact?`, +212 to +264 MiB after QED64's
  heavy sequence, highest 3.29 GiB against 3.04 GiB; mimalloc grows it in 128 MiB arena steps at
  that size, coarser in longer sessions. Renderer memory (phys_footprint): +5 to +21 MiB idle, equal to
  0.2 GiB lower after work;
- the same Lean answers: covered facts, 353,960 constants with an identical name-hash sum, all 38
  steps of the heavy sequence, 28 browser runs with no death. Snapshots baked on it have the same
  sizes; their bytes differ only where nothing reads them after load (closure padding bytes 20..23,
  which `lean_alloc_closure` never writes and the compactor copies, and `CompactedRegion.bufferOffset`
  of 96-byte header-only `.olean.server` parts, a distance between two of the bake's malloc blocks).

QED64's adoption of the release build (2026-11-15, its HARDENING #93) adds a session that imports
only `Init`. It starts with 256 MiB of wasm memory and has grown it to about 871 MiB when ready,
against 369-443 MiB with dlmalloc. QED64 attributes the difference to mimalloc's arena
reservations. A Mathlib session does not show it, because it starts at 2 GiB, which already holds
them. That session's RAM was not measured.

**The module.** `lean.wasm` +71,902 B. Three new imports (`_emscripten_date_now`,
`_emscripten_err`, `_random_get`: mimalloc's clock, error output and seed) and 20 new exports, all
malloc-family (`operator new`/`delete` variants, `___libc_{malloc,calloc,realloc,free}`,
`_emscripten_builtin_{malloc,calloc,realloc,free}`, `_malloc_size`, `_malloc_usable_size`,
`_reallocf`, `_strndup`). The glue items hosts reach into are unchanged (gate S6). A host that
pins the export list exactly sees the new names.

**Known limits of the runtimes linked with emsdk 6.0.5** (emscripten#28028; from this patch until
the emsdk 7 move, 0048, lean-v4.35.0-0bf1fb2 among them; history for later runtimes, below). mimalloc
takes its memory from emmalloc, and hands it blocks over 512 MiB directly. emmalloc's region sizes
are 32-bit there, which fails in two ways:
- A single allocation of about 4 GiB or more returns NULL (reported in #28028 on emsdk 6.0.12:
  4032 MiB succeeds, 4096 MiB fails). A snapshot bake whose compactor reserve is 4 GiB or more stops
  at "failed to reserve the initial region buffer", so bakes on such a runtime keep reserves below
  4 GiB. Without a reserve, the compactor's buffer grows by `realloc`, which mimalloc does not extend
  in place for a block that no longer fits. Such a buffer therefore tops out at 2 GiB, because the
  next doubling is a 4 GiB allocation, and the error names `LEAN_COMPACTOR_RESERVE`. The Mathlib
  snapshot is about 1.1 GB raw. The comment above that `realloc` (compact.cpp) predates this.
- A free emmalloc region of 4 GiB or more has its size decoded wrongly (the 32-bit `FREE_REGION_FLAG`
  mask, emmalloc.c), and a later free corrupts the heap silently. That needs a wasm heap that has
  grown past 4 GiB. This was read in source, not reproduced. No run reached it (QED64's pages peaked
  at 3.29 GiB), and heaps past 4 GiB are untested on such a runtime. The runtime's maximum is
  16 GiB, so a host that lets the heap of such a runtime pass 4 GiB carries this risk.

**Fixed by emsdk 7.0.0** (#28035, the fix of #28028; the emsdk 7 move, 0048): emmalloc's sizes are 64-bit
there. Measured on the first 7.0.0 build (the emsdk7-eval trial, 2026-11-17): single blocks of 4.0
and 5.0 GiB, the reuse of a freed 4.25 GiB region, and compactor reserves of 4 and 5 GiB on an Init
header save all succeed; a 16 GiB reserve fails cleanly (the address space). So a bake's reserve,
or an unreserved buffer's doubling, is bounded by the 16 GiB address space again. (Copies of an
exact multiple of 4 GiB, which emsdk 6.0.5's memcpy skipped silently, are correct there too, since
6.0.10: the compactor's 4 to 8 GiB doubling copies correctly.)

**A failed C++ `new` aborts**, on emsdk 7.0.0 as on 6.0.5. Both build mimalloc as C, and its
`operator new` calls `abort()` when an allocation fails and no new-handler is installed (the fork
installs none). So the runtime ends with "Aborted()" (onAbort with an empty reason) instead of
throwing `std::bad_alloc` (measured again on the first 7.0.0 build). On task threads nothing
changes: a `bad_alloc` there already ended in `std::terminate`, because the runtime catches nothing
on those paths. Two places see the change:
- the shell's main-thread handler (shell.cpp), which printed "out of memory" and exited 1;
- the olean and snapshot save boundary (module.cpp), which returned an IO error.
A failed Lean-object allocation is unchanged: malloc returns NULL and Lean panics with "out of
memory".

**Gate.** No check of its own: the A/B build passed the gate at bf81e60eee (111 ok, 0 FAIL;
check-link and the 5b funclet guard too), and the release build carries it together with 0044.

## 0044 — wasm: the stack-guard errors carry the LSP code `wasm.stackExhausted` (0bf1fb2f79)

**The problem.** Consumers recognised 0036's two errors by their English (QED64's `GUARD_PHRASES`,
since f89b3e2). A reword made the match miss silently, and text cannot tell a quoted phrase, or a
`[Error pretty printing: …]` fallback, from the guard itself.

**The change.** Both errors carry the tag `wasm.stackExhausted`, which the server turns into the
diagnostic's `code`, so a client can match a stable key. Five sites (design and review:
`work/stack-error-code-2026-11-08/DESIGN.md`, kernel-local):
- `CoreM.checkNativeStack`: an inner tag under `runtime.maxRecDepth`. The outer tag stays first:
  `Exception.isMaxRecDepth` reads only the outermost kind, and `try`/`first` must still treat the
  guard as a runtime error;
- `interrupt.cpp` (`scope_rec_depth`): the kernel guard throws the key `"wasm.stackExhausted"` and
  stays `KernelException.other`, so AddDecl's `addAsAxiom` recovery still runs;
- `Message.lean`: `KernelException.toMessageData` matches the key, renders 0036's English
  unchanged ("(kernel) the WebAssembly engine's stack is exhausted: …", which now lives here) and
  adds the tag inside the `m!`, so the message's kind stays anonymous;
- `Elab/Tactic/Decide.lean`: `decide +kernel` rethrows an exception with the tag, since its lazy
  diagnosis (`ofLazyM`) would hide the tag from `hasTag`. That error loses its "Tactic `decide`
  failed" wrapper, and `whnf` is not re-run at render time;
- `Widget/InteractiveDiagnostic.lean`: an error whose data has the tag gets `code`
  `"wasm.stackExhausted"`; every other message keeps stock's named-error code. It reaches
  `publishDiagnostics` and the interactive-diagnostics RPC. `lean_wasm_compile`'s JSON has no
  `code`.

Three stock files (Message, Decide, InteractiveDiagnostic) become fork-patched. Private bodies only:
the `.olean` of the four Lean files is byte-identical to the v4.35.0 import build's (a compile check
on 2026-11-08, then `cmp` on the 0bf1fb2f79 build), so Mathlib's oleans pair unchanged. A runtime-only release pairs this runtime with the
v4.35.0 import's packs, whose copies of these four files hold the old bodies until the next full
import. Harmless as for 0036: only compiled code runs them (native dispatch wins), and no proof
unfolds them.

**What it cannot do.** A tactic that catches the guard's error and reports its own loses both words
and tag (HARDENING #71, #92). A rethrow that flattens to text loses the tag (core's internal-error paths, e.g.
`Replay.lean`'s `throwKernelException`). Engine deaths are still recognised by the browser's
own words.

**Consumers.** QED64 accepts the code or the phrase (its feature/stack-guard-code, 6cbe20f) and
drops its phrases only when every runtime its helper callers pin carries the code. The gate still
pins both phrases whole (bf81e60eee).

**Gate** (`js/gate.mjs`, after the 0036 checks; probe `js/probes/stack-guard-code.lean`, at
Chrome's stack). `#lsp_code` elaborates one command and prints the `code` that
`msgToInteractiveDiagnostic` gives each of its errors: the Meta probe's and the kernel probe's
theorems must get `wasm.stackExhausted`, and an ordinary `decide` failure must not. The tag is
spelt out at each site, so this run is what catches a typo in one copy.

## 0045 — wasm: delete the runtime's dead code (architecture review R11a) (d79b022803)

0045 to 0048 ride the v4.36 import (K8 rows 2, 3, 4 and 16): one revertible commit each, in this
order, on top of the import's own commits. Their entries are written before the first gated build
of the stack; its numbers come with it.

**What goes.** Code no consumer reaches (the architecture review's §5 #4a), deleted with the v4.36
import's runtime, since a `src` change means a new runtime anyway:
- 0016's replay switch: `lean_wasm_load_snapshot_mem` always runs the `[init]` replay. `flags`
  stays in the export's signature (`_flags`, ignored), so the export keeps its three i64
  parameters, and hosts keep passing `1n`, which a runtime before this one needs. The line
  `[WASM PROFILE] init replay SKIPPED` goes with the branch. Every caller passed 1, so the replay,
  its `[WASM INIT] i/n` lines and the stage-timing line print as before. 0016 is dead (its row
  above): only its parameter is left.
- B7, the base's debug leftovers: `debug.cpp`'s `[DEBUG:ASSERT]` `console.log` block (an assertion
  still prints to stderr, as in stock) and 12 of `Shell.lean`'s 16 `[WASM DEBUG]` lines: the
  environment cache's 3, `wasmCompile`'s 6 and 0037's "waiting on the tasks" line, and the two
  loaders' "loading" lines.
- B8, `thread.cpp`'s pointer-width gate for a native 32-bit build: this line's stage0 is native
  64-bit, and the default thread stacks stay 8 MiB under Emscripten and 1 GiB natively.
- 0030's environment-variable branch: `importModulesCore` no longer reads
  `QED64_ALLOW_LEGACY_IMPORTS`. The wasm target tolerates legacy imports as before, and native
  builds keep stock's guard. node-runner stops forwarding the variable. QED64's
  `bake-snapshot --allow-legacy-imports` and `snapshot-probe --init-flags` do nothing on this
  runtime.
- `lean_wasm_reset` and its export: no caller in any branch of QED64, lean4game, the showcase or
  the proof sheets (exports-audit's output over the four trees is unchanged but for the contract's
  size). The JavaScript contract is 28 names.
- The `dl_iterate_phdr` stub (MAIN_MODULE era): since 0039's static link nothing references it
  (0bf1fb2's and the emsdk 7.0.0 trial's symbol maps lack it), and check-link's calibrated, empty
  allowlist fails a build where a reference returns.
- The build inputs the dead-tooling review left for a runtime build: `docker-wasm64/configure.sh`
  (unreferenced; in git at eaf94493ba), `gen-exports.py`'s `INCLUDE_PLAIN` and the gate's
  `EXPECT_PLAIN_NATIVE` (constant since 0039b; the manifest keeps `include_plain: true`), the CMake
  comments that gave 12 GB as the ceiling, and the seed's who-calls-it comments after D4 (a).

`debug.cpp` and `thread.cpp` are v4.36.0's again.

**Kept.** The frozen lines of EMBED-RUNTIME.md §5, byte for byte: both `[DEBUG:PROGRESS]` lines,
both `[WASM DEBUG] … cached env for #[…]` lines, `[WASM INIT] i/n` and 0011's compactor text. Also
the `[WASM PROFILE]` timings. And, on purpose, the two `[WASM DEBUG] … failed: <error>` lines
(`wasmLoadSnapshot failed`, `wasmLoadSnapshotMem failed`): B7 by the review's inventory, but a
failed load's only diagnostic. EMBED-RUNTIME.md §2 promises one (a failed load returns 1, with a
diagnostic on stderr), and QED64's snapshot-probe prints a failed load's last lines. They stay
diagnostics, not frozen lines (§5).

**Gate.** No check of its own. S2 binds the 28 contract names with the repository's seed (29
before); G2 and G5 require the plain entries as since 0039b, without the switch; the gate's bake no
longer pins `QED64_ALLOW_LEGACY_IMPORTS`; check-link must still report 0 undefined symbols.

**For consumers**: an older lean4-wasm64 gate (4.35.0-0bf1fb2 and before) requires
`_lean_wasm_reset` of every runtime, so it fails S2 on this one (`_lean_wasm_reset not bound on
Module`): gate it with its own tools. The new tools still pass the older runtimes (S2 is a subset
check). A host that set `flags` to 0 would now get the replay (none did).

## 0046 — wasm: a generic refused-header text; `headerStatus.version` is its setup's document version (architecture review K3) (5af348619f)

Two fixes to 0032's resident header resolver (the architecture review's K3, K8 row 3), in
`src/Lean/Server/FileWorker.lean`. Neither changes the protocol: `$/qed64/headerStatus` keeps its
method and fields, and a refusal is still one error on the header.

- **The refusal names no action:** `modules #[…] are not loaded in this session`. The old ending
  ` — use "Load exact imports"` named a QED64 action that the page never offered on a refusal and
  that QED64 has since retired (D1); lean4game and the proof sheets never had it. The substring
  "are not loaded in this session" stays, and consumers match that substring, not the whole text:
  QED64's e2e (`REFUSED_NOTE`) and the showcase's C7. The severity, the range and the stderr line
  `[WASM LSP] header refused: …` are unchanged.
- **`headerStatus.version` is the version of the document whose header setup it reports**, and so
  is `$/lean/ileanHeaderSetupInfo`'s. `initializeWorker` bound `setupImports` to the first
  `DocumentMeta`. That is right for stock, where a header change restarts the worker, but the
  resident FileWorker (0031) re-runs setup in place, so every later setup carried the first
  version. `WorkerContext.processor` now takes the `DocumentMeta`: each call puts it in a ref that
  the call itself reads before the header task starts, so a setup keeps its own version even when
  the next edit arrives first. A body edit reuses the setup and sends no status, as before, so a
  status can carry a version older than the document's current one. Native builds: the first
  setup is unchanged, and a later one still restarts the worker; in stock's own race, a header
  change before the first setup has run, the surviving setup now carries its own version (in its
  progress diagnostics and its setup info), not the first one.

The public interface of `Lean.Server.FileWorker` changes (the type of `WorkerContext.processor`).
No dependent declaration refers to it; native64 and the Mathlib trees must be built from a tree
that has this commit. See EMBED-RUNTIME.md §3.4 and §7.

**Gate.** No check of its own: no gate lane refuses a header or reads `version`. It is checked by
hand on the candidate, with 0bf1fb2 as the negative control: QED64's resident probe (`--act2`,
`DUMP_MSGS=1`) must report act 2's covered setup with `"version":2` (0bf1fb2: 1), and a header
importing a module no loaded environment has must get one error,
`modules #[Mathlib.NotAModule] are not loaded in this session` (0bf1fb2: the same with the old
ending). Results: from the first gated build.

**For consumers**: no re-pin is needed for the text. QED64's e2e and the showcase's C7 match the
phrase that stays; lean4game reads `missing`; the proof sheets read the phase. A reader that
compares `headerStatus.version` with the document's version now gets the right one, but none
exists today (QED64 exposes the field as `status().header.version`).

## 0047 — wasm: 0038's unused knobs and counters removed; the pool of 24 again; the gate checks K6's glue names (ae4262dcf8)

**What goes** (the architecture review's D3b, K8 row 4, approved by the user 2026-11-01 for the
next runtime release). 0038 gave hosts the size of the pthread pool and two opt-in ways for an idle
thread to give its Worker back, and counted the engine-stack guard. No host set or read any of it
(grep of QED64, lean4game, the widgets showcase and the proof sheets; exports-audit over the four
trees changes only in a gitignored QED64 scratch page: the counters' names, and `pthreadPoolSize`
is no longer a guarded Module input). Removed:
- `Module.pthreadPoolSize` and its JS library `src/emscripten-pthread-pool.js`: the link passes
  `-sPTHREAD_POOL_SIZE=24` again, 0019's pool, and `LEAN_EXE_LINK_DEPS` names the export list
  alone.
- `LEAN_WASM_STD_SURPLUS_EXIT` and `LEAN_WASM_PARKED_IDLE_MS`: the standard workers of a `Task.get`
  burst stay and parked threads wait for good, as before 0038 and as every host ran.
- `lean_wasm_task_manager_stat`, `lean_wasm_engine_probes`, `lean_wasm_engine_guard_trips` and the
  counting: the JavaScript contract is 25 names, and both engine-guard sites are 0036's again (with
  0044's key), the one exception the user named to the stack freeze.

**Kept**: on wasm the standard workers counted and created detached; `wasm_knob` (r0038's parser,
now for 0035's `LEAN_WASM_PARKED_DEDICATED` alone); parking and
`lean_wasm_task_manager_parked_threads`; `lean_init_task_manager_using`; the 24-Worker default.
Native builds are unchanged (the native preprocessed output of the three runtime files is
byte-identical). 0038's entry describes 0038 as it shipped.

**Tools**: `js/runtime-knobs.mjs` forwards the three `LEAN_WASM_*` variables left; its pool key and
`runtimeStats` go, with node-runner's `LEAN4_WASM64_RTSTATS`, the tools' `LEAN4_WASM64_PTHREAD_POOL`
and `js/probes/thread-knobs.lean`. `js/runtime-contract.mjs` drops the counters and the level "0038"
and splits S6: the names QED64's worker reads (the review's K6: rows 1-4 of QED64's
`docs/ARCHITECTURE.md` "Glue internals the worker reads", at fd95a2a: the exit entries by identity
at any index, message mode, the mailbox kick as a global binding, PThread's `unusedWorkers` and
`pthreads`) on a line of their own, apart from the export contract; then the rest, which still
requires what lean4game's pinned worker (QED64 73d7f3b) reads: the exit entries at [0] and [1] (a
note since 0048), the mailbox-await parse, `_pthread_self`, PThread's methods.

**Gate**: the ten `[0038]` checks go. A static check comes in: the glue allocates the 24-Worker pool
(QED64's edit hold waits for 6 of the 24), and a runtime from 0038 to 0046 passes on its library's
default, 24. The removed `[knobs off]` check was the gate's only runtime check that parking stays
off by default (0035b), so the task storm's default run checks that itself:
`[default: no parking] no dedicated task reuses a thread (parking is off by default, 0035b)` (at
least one pthread per dedicated task), beside the opt-in `[parking 8]` check. S6 prints two lines,
K6's (5 items) and the rest: 19 items with this patch's tools, 18 from 0048 on, where the
positional exit-entry item became a note. Numbers: from the first gated build.

Acceptance (K8 row 4) is on the candidate runtime: QED64's edit-storm and reload-storm lanes; one
run with `Elab.async` on (the proof sheets' thread-growth lane); the stack re-runs (proof sheets
L02.1/L08.1, lean4game NNG4 `decide`, QED64's deep-recursion lane).

**For consumers**: a host that still sets `Module.pthreadPoolSize`, `LEAN_WASM_STD_SURPLUS_EXIT` or
`LEAN_WASM_PARKED_IDLE_MS` changes nothing (none does). A lean4-wasm64 gate from before this release
fails S2 on this runtime (the three counters); its `[0038]` checks skip, as on a runtime before
0038. Gate it with its own tools (QED64: adopt-release `--tools`). The new tools still pass the
published runtimes (their pool is 24: 0019's literal before 0038, the pool library's default from
0038 to 0046; S2 is a subset check; S6 is unchanged in substance).

## 0048 — build: the toolchain moves to Emscripten 7.0.0 (e4ef4939d6)

**What and why** (K8 row 16, approved by the user 2026-11-19: go, riding the v4.36 import, on
7.0.0; keep 0020; legacy EH; keep the 6.0.5 images. Evaluation: the kernel-local
`work/emsdk7-eval/REPORT.md`). The line moves from emsdk 6.0.5 to 7.0.0: `emscripten/emsdk:7.0.0`
(index digest sha256:6bd7aef9…), Emscripten 777e6e5db7, LLVM 84ba7b37f0 (trunk, major 24),
Binaryen 133, the image's Node 24.19.0. The image's native toolchain is unchanged (gcc 13.3.0,
glibc 2.39, CMake 3.28.3, Python 3.12.3; the base moved from Ubuntu 24.04.4 to 24.04.5, and glibc's
package from 2.39-0ubuntu8.8 to 8.9), so native64's toolchain is too; native64 and the Mathlib trees
are first built in this image at this import (the trial re-tarred v4.35's native tree). What it
brings: allocations of 4 GiB and more (#28035, the fix of 0043's limits, #28028), copies of an exact
multiple of 4 GiB (6.0.10), the stale-waiter clear of #27501 for waitAsync hosts (6.0.7), and a base
for later fixes that land only on 7.x (#28186, a proxying lost wakeup, in 7.0.1; if 7.0.1 ships
before the v4.36 runtime build, it is a further bump, and S6 is re-run).

**The forced changes**, each by an Emscripten change between 6.0.5 and 7.0.0:
1. 0020's deps anchor became an assert of 7.0.0's shape (#27995, 7.0.0: JS-library deps are found
   by scanning a body, so `$checkMailbox__deps` lost `$callUserCallback` and 0020's first anchor
   stopped matching). Its body and tail edits apply unchanged, and the bug it guards is unchanged
   at 7.0.0 and on upstream main.
2. `-sDEFAULT_TO_CXX=1` at link (#27469, 6.0.6): `lean` links through leanc, i.e. emcc, which
   ignores `-lstdc++` and no longer adds libc++ and libc++abi by itself. Link-only.
3. `NODEFS,WORKERFS` in `-sEXPORTED_RUNTIME_METHODS` (#27940, 6.0.13, removed `FS.filesystems`):
   hosts mount `Module.NODEFS` and `Module.WORKERFS`.
4. 0038's pool library was pinned to 6.0.5, and #28171 (the 7.0.0 version) trips that pin: moot,
   as 0047 deleted the library.
5. The funclet guard (0040, build.sh step 5b) replays the system libraries' compiles one directory
   deeper (#27694, 6.0.10). Both LLVM bugs it detects are open at 84ba7b37f0.

**What hosts see** (EMBED-RUNTIME.md §1, §2, §5). `FS.filesystems` is gone. The -O3 glue is
Terser-compressed (since 6.0.13): the runtime methods `getValue`, `setValue`, `ccall` and
`stringToNewUTF8` exist only on Module, and of the exports only `_malloc`, `_pthread_self`,
`__emscripten_proxy_main` and `__emscripten_check_mailbox` keep a global (`_free`, `_main` and every
`_lean_*` are on Module alone). `proxiedFunctionTable` starts `[exitOnMainThread, _proc_exit, …]`
(#28059, #27995) and holds inlined function expressions: a worker that hooks the exit entries by
position (lean4game's pin, QED64 73d7f3b) sees no FileWorker exit. The Module line compares with
`!==` (#27927). The glue clears a pthread's stale `Atomics.waitAsync` when its Worker returns to the
pool (#27501), but not while the runtime thread's `waitAsyncPolyfilled` is true, as in QED64's
message mode: QED64 sets the flag in every pthread realm from its HARDENING #94 on. Unchanged, not
to be read as fixed: 0020's bug, a failed C++ `new` aborts (0043), the proxying lost wakeup #28186
fixes, and an imported memory's heap stopping 0-128 MiB short of its maximum. The build ignores the
link's `-sGROWABLE_ARRAYBUFFERS=2` advice (higher browser floors, and it would fold away QED64's
message mode).

**Gate and tools.** S6 accepts both glue generations: the Module line, the runtime methods as
Module assignments with any right-hand side, WORKERFS and NODEFS on Module or in `FS.filesystems`,
and 0020's keepalive popped after the callback. node-runner and persistent-probe take NODEFS from
Module or `FS.filesystems` (`js/runtime-knobs.mjs`). exports-audit lists BARE reads of Module-only
names (`runtime-contract.mjs` RUNTIME_METHODS, MODULE_ONLY_METHODS, EXPORT_GLOBALS) and marks the
`PThread`, `TTY` and `FS` members a given glue never names; with the trial's glue it found no BARE
read in QED64, lean4game, the showcase or the proof sheets. Provenance: stage-release refuses a
runtime whose recipe's FROM is not its BASE_IMG and notes a native64 of another recipe; native64.sh
and mathlib-tree.sh refuse a build dir of another recipe (one image per import). The full gate's
resident cells run QED64's resident probe, which needs QED64's FS fallback (below): without it the
probe reads `FS.filesystems.NODEFS` and dies in preRun on 7.0.0. Expected: S6 K6 5 items, the rest
18 items, the PIN note "absent"; check-link 0 undefined symbols (DEFAULT_TO_CXX brings the C++
runtime back); the 5b guard passes. Numbers: from the first gated build.

**A loosening, decided here.** 0047's REQ item "exit entries at [0] and [1]", which only
lean4game's pinned worker (QED64 73d7f3b) reads, cannot hold on 7.0.0's sorted table. It became a
PIN item, on a note line of its own (`S6 what only lean4game's pinned worker (QED64 73d7f3b) reads
besides: …`): "all 1 present" on 6.0.5's glue, "absent" on 7.0.0's, never a failure. So the gate no
longer stops a 7.0.0 runtime from reaching that worker, whose exit hook silently fails to install
there: lean4game's re-pin past QED64 58e1918, with the FS fallback QED64 evaluated as aafea5b
(`Module.NODEFS ?? FS.filesystems.NODEFS`, and the same for WORKERFS), is a precondition of
lean4game adopting this runtime. The three other items that worker reads stay REQ (`_pthread_self`
is also read by QED64's thread-storm and liveness lanes); they hold on 7.0.0.

**Measured on the evaluation build** (emsdk7-eval bd4560f0a3: v4.35.0's sources, 2026-11-17): built
in about 15 minutes cold on 14 cores; gate-dir 90 ok and the full gate 114 ok, 0 FAIL (0bf1fb2: 90,
114); `lean.wasm` −0.15% (106,075,689 B), `lean.js` −3.1% (118,823 B); the stdlib oleans (the
lean-lib pack) byte-identical to 0bf1fb2's; allocator probes: 4.0 and 5.0 GiB blocks, a freed
4.25 GiB region reused, compactor reserves of 4 and 5 GiB pass, 16 GiB fails cleanly, a failed
`new` aborts. QED64 on it: adoption gate 133 ok, battery 62/62, integration as on 0bf1fb2, a clean
10-minute storm, browser e2e 29/29, liveness 7/7, the legal ladder as on 0bf1fb2 (Fin 16/18 check,
20/28 guard error: stack depth unchanged), Init-only memory at ready 881 against 871 MiB.

**For consumers.** Re-pin before adopting: QED64 lands its FS fallback (evaluated as aafea5b) and
its HARDENING #94 first; lean4game and the showcase through QED64 pin bumps (lean4game past QED64
58e1918, above; the showcase also fixes its own headless `wasm-lsp.mjs` and sets
`QED64_TOOLCHAIN_IMAGE`). Every app rebakes and re-runs its stack calibrations. A lean4-wasm64 gate
from before this release fails a 7.0.0 runtime (S6, and its node-runner stops at
`FS.filesystems`): gate it with this release's tools, which still pass the published 6.0.5
runtimes.

## 0049 — wasm: a thread creation that cannot get memory ends with the documented panic (a backport of emscripten#28402) (0aee0cfc5c)

0049 and 0050 are the stage2-core release's two patches (K8 rows 18 and 19, approved by the user
2026-12-01): one revertible commit each, in this order after lean-v4.36.0-e4ef493's record commit
(880b63b665). Between them, 9e4faaaa2d (tooling, outside `SRC_PATHS`) makes staging by value refuse
a runtime whose recipe's `Dockerfile` is not HEAD's (below). The same release ships the complete
Mathlib as a fourth pack, `mathlib-rest` (row 20, f5ee8d1263: packaging, with no entry of its own;
it lands after 0050's commit, so a release that carries it is at patch 0050 or later, the docs'
"since PATCHES 0050"), and stays on Emscripten 7.0.0 (below, "Upstream").

**The problem** (the kernel's W1, `work/oom-cap-2026-11-30/NOTES.md`, kernel-local). Emscripten's
`__pthread_create` takes a new thread's whole block from `emscripten_builtin_malloc` (the struct,
TLS, TSD, an 8 KiB guard and the stack: about 8.01 MiB for a Lean thread, whose stacks are 8 MiB)
and does not check it (`system/lib/pthread/pthread_create.c` lines 160-161, the same in 6.0.5 and
7.0.0). At a heap ceiling (a host's `maximum`, or the 16 GiB address space) the allocator returns
NULL, as it should (mimalloc and dlmalloc alike), and then:
- the memset zeroes the first ~9.7 KB of memory ([0, 9726) on e4ef493), where the 0039 native-symbol
  table's header lies: its count (at 0x400 on e4ef493, 0x540 on 0bf1fb2, 0x520 on b081e7c) becomes
  0, and on e4ef493 the table's first ~876 names go with it;
- the thread is built inside static data (on e4ef493 its struct at address 0, its TLS at 216, its
  TSD at 496 and its stack at [0x25F0, 0x8025F0)), and later NULL-block threads share the struct
  and the stack;
- `pthread_create` returns 0.

The new thread's mailbox (`em_task_queue_create`) was stored unchecked the same way. Seen endings:
false "Could not find native implementation" errors, traps (out of bounds; a null slot, which Node's
V8 calls "function signature mismatch" and Chrome's "null function"), 24 s wedges, a garbled panic
text, and, in QED64's page, sessions that ran on silently with the table wiped (4 of 6 NULL-block
sessions). Silent wrong output is possible by construction (libc++'s digit table and musl's libm
tables lie within the NULL stack's reach; shared or stale TLS can carry another thread's cancel
token) and was not observed. The released runtimes have it (checked on e4ef493, 0bf1fb2 and b081e7c;
the older ones, not checked, use the same 6.0.5 source): under Node every capped run that created a
thread at the cap got a NULL block (e4ef493 121/121, 0bf1fb2 45/45, b081e7c 45/45), and QED64's page
at a 6 GiB cap got them in Chromium 151 and release Firefox 158 (10 spawns with `pthread_ptr` 0, in
6 sessions over 11 runs; none in a run at 8 GiB).

**The change**, in two halves:
1. **The build image** (`docker-wasm64/Dockerfile`, a step after 0020's): one anchored `python3 -I`
   edit of Emscripten 7.0.0's `pthread_create.c`. `if (!block) return EAGAIN;` goes between the
   block's allocation and its memset; right after `_emscripten_thread_mailbox_init(new)`, before
   anything refers to the new thread, goes
   `if (!new->mailbox) { emscripten_builtin_free(block); return EAGAIN; }`. The step pins its input
   (sha256 6234a468…, 7.0.0's file) and its result (87d84d99…, the copy validated below) and asserts
   each anchor once. It also asserts that the image ships no prebuilt wasm64 system library, so
   every wasm64 link compiles libc-mt.a from the patched source (the image's prebuilt wasm32
   libraries keep the old code; nothing here links wasm32). The patched recipe has its own tag,
   `qed64-toolchain:emsdk-7.0.0-0049` (`build.sh`, `native64.sh`, `mathlib-tree.sh`,
   `stage-release.sh`), so e4ef493's `qed64-toolchain:emsdk-7.0.0` (`sha256:033dace1…`) is never
   re-pointed. Both recipes build on `emscripten/emsdk:7.0.0`, so the base no longer names the
   image: since 9e4faaaa2d staging by value also refuses a runtime whose recipe's `Dockerfile` is
   not HEAD's, and a re-cut of e4ef493 from this line cannot record the new image beside its recipe
   (RELEASE.md).
2. **The runtime** (`src/runtime/thread.cpp`, `lthread::imp::imp`): on Emscripten, EAGAIN or ENOMEM
   from `pthread_create` calls `lean_internal_panic_out_of_memory()` instead of throwing "failed to
   create thread". The exception would escape a task thread unreported (Node: DataCloneError) or,
   where Lean catches it, leave the task unrun and its waiters hung. In this link only those two
   allocations make `pthread_create` return EAGAIN: the glue's own two EAGAIN returns cannot happen
   (`spawnThread` always gets a Worker, as PROXY_TO_PTHREAD forces `PTHREAD_POOL_SIZE_STRICT=0`, and
   a host without SharedArrayBuffer never starts the runtime). A host's `spawnThread` wrapper can
   return one too ("For consumers", below). Native builds are unchanged.

So a Lean thread creation at the ceiling ends as a failed Lean allocation does:
`INTERNAL PANIC: out of memory` on stderr, then `exit(1)` on the panicking thread. From a Lean
pthread that exit is proxied to the main runtime thread (EMBED-RUNTIME.md §5): a browser host that
hooks it sees exit 1. On the main runtime thread, inside a host's own call (`_lean_wasm_compile`, a
snapshot load), the exit runs there: no hook on `proxiedFunctionTable` sees it, and the call throws
an `ExitStatus` (EMBED-RUNTIME.md §5). Under Node the one-shot CLI does not end at a pthread's panic
(EMBED-RUNTIME.md §3.5, corrected with this patch): the keepalive swallows the first proxied exit,
which still sets the exit status. The process then ends at the next proxied exit, with that exit's
status, or at the end of any Lean thread before it, with the swallowed exit's status. So a pthread's
panic followed by `main`'s normal end exits 0 only if no Lean thread ends between them, and two
panics exit 1: judge a Node run by the `INTERNAL PANIC` line, not by its exit status.

**Upstream.** Emscripten #28402 (4acf5c6bd6, merged 2026-11-30, with
`test/other/test_pthread_create_nomem.c`) adds the same two checks. It came after 7.0.1, so 7.0.2
is the first release with them (none was out on 2026-12-01). The image half is therefore a
backport: **delete the step at the first move to emsdk 7.0.2 or later.** Its input pin fails there,
and so do both anchors. One placement differs: #28402 also moves the mailbox's initialization above
the thread profiler's, and the backport keeps 7.0.0's order. That changes nothing in this link: the
profiler's initialization is compiled only without NDEBUG, the release's libc-mt.a is NDEBUG at -O3
and is linked with no `--threadprofiler`, and the output pin holds the validated copy. The
thread.cpp half stays (upstream also returns EAGAIN). Emscripten 7.0.1 was evaluated on 2026-12-01
and is not adopted: the user's condition was that it include one of our fixes, and it includes none
(not #28402, nor a NODEFS fix for K8 row 17, nor a fix of 0020's bug). Its #28186 fixes a
NOTIFY_BIT loss when the main runtime thread itself sends a proxy, which this runtime's main thread
does not do (read in source, not measured): it is not the lost wakeup that 0035 and QED64's
HARDENING #52 work around. On a 7.0.1 base the step stops at its input pin (#28209 and #28225
change the file elsewhere); the same two edits apply there, with pins 97237127… in and 11f04b97…
out (computed, not built).

**Not covered.**
- A failed C++ `new` still aborts (0043: mimalloc's `operator new`, and the fork installs no
  new-handler). An optional new-handler is a separate decision, deferred by the user 2026-12-01.
- The link's two other callers of `__pthread_create` (the review of 0049) do not reach the panic.
  Emscripten's `_emscripten_proxy_main`, which `callMain` runs to create Lean's main thread, returns
  the EAGAIN to `callMain`, which passes it to `exitJS`: exit status 6, with no panic line. libuv's
  threadpool start (`init_once`) would get EAGAIN and `abort()`, a clean abort, but nothing on wasm
  reaches it: every `src/runtime/uv/*.cpp` keeps its libuv calls under `#ifndef LEAN_EMSCRIPTEN` (on
  wasm the file compiles to stubs), and `io.cpp`'s `uv_fs_*` calls pass no loop and no callback, so
  they run synchronously.
- The rest of Emscripten's pthread library keeps its unchecked allocations (the W1 design's hunks
  c-e, deferred by the user 2026-12-01): a mailbox that cannot grow drops the task, an async proxy
  record is written through a NULL copy, and a failed synchronous proxy returns 0. Upstream main
  adds another unchecked pair, in `_emscripten_run_js_on_main_thread_promise`.
- Runtimes before this patch keep the defect. A host pinned to one can detect it: the glue's
  `spawnThread` receives `pthread_ptr` 0 before that thread runs (the memory is already zeroed
  then).

**Validated before the commit** (the W1 heavy pass's M2, 2026-12-01, under the host lock;
`work/oom-cap-2026-11-30/evidence/heavy/m2/`, kernel-local):
- h0: the image's sources equal the patch base, and the edit yields 87d84d99….
- h1, a C test of the image half alone: stock `pthread_create` returns 0 with `pthread_t` 0 and the
  children share one stack; the patched one returns 6 (EAGAIN), and the children never run.
- h2, a relink of the release line with both halves: `lean.wasm` b838eea6… differs from e4ef493's
  24f92aa5… in exactly 2 of 164,620 function bodies (`__pthread_create` +31 B, `lthread::imp::imp`
  +19 B), and `lean.js` is unchanged (cfeb0559…). The control relink equals the release byte for
  byte.
- h3 and M1: 48 Node runs that exercise the fix (43 runs of 8 variants of the reproduction, and 5
  runs of M1's harness at a 1 GiB cap): 0 NULL blocks, 0 traps, 0 false missing-native errors, the
  panic every time, and the table intact (140,861, self-check 0). Stock controls in the same session
  still got NULL blocks and trapped.

**Gate** (`js/gate.mjs`, after the task storm; probes `js/probes/thread-cap.lean` and
`js/probes/thread-cap.preload.mjs`, the W1 heavy pass's M1 harness). The runtime runs at a 1 GiB
heap cap: the preload, loaded with `node --import` into node-runner, caps the Memory the glue
creates, wraps the glue's `spawnThread`, and reads the null page and the table's count (through
`lean_wasm_symtab_stats(8)`, never at a fixed address: a build may move the table). 48 dedicated
tasks start one every 20 ms and each holds its thread for 6 s, so the later creations meet the cap.
Three checks follow:
- no thread starts on a NULL block (no spawn with `pthread_ptr` 0);
- the run ends with `INTERNAL PANIC: out of memory` while its tasks are still starting, with no
  trap, abort or false missing-native error;
- the 0039 table survives: `lean_wasm_symtab_stats(8)` at the end equals its value at the first
  spawn and, on a build tree, the build's manifest (`lib/temp/lean_wasm_symtab.json`), and the
  self-check is 0 (skipped, with a note, on a runtime before 0039).

The panic check accepts any out-of-memory panic. It identifies 0049's path only because, on this
layout, the ~8 MiB thread block is the first allocation to fail at the cap: a later core or runtime
compares its spawns and its heap at the panic with the numbers below. A panic does not end a Node
run by itself (EMBED-RUNTIME.md §3.5), so the preload ends the run 2 s after the first one. The cell
needs only `--artifact`, so it runs in every mode of the gate (gate-dir, with the resident probe,
the full gate) and adds three checks to each. The gate pins `QED64_COUNT_PTHREADS` empty for every
child: node-runner's wrapper would capture the preload's.

**Measured** (2026-12-01; `work/stage2-release-2026-12-01/`, kernel-local):
- Gated alone (K8's rule; `b-row18.sh` B1-B4), as `-build-v4.36.0-w1`: built in the new image from
  0aee0cfc5c, `lean.wasm` b838eea6… (M2's relink) and `lean.js` cfeb0559… (e4ef493's); check-link 0
  undefined symbols; the funclet guard passes; e4ef493's tag still names `033dace1…`. gate-dir 86
  ok, 0 FAIL: e4ef493's 83 and the cell's three. The cell: 24 spawns, none with `pthread_ptr` 0; the
  panic after 18 of 48 tasks had started, at a heap of 1020 MiB; the table count 140,861 at the
  first spawn, at the end and in the build's manifest; self-check 0.
- The C test (B2: upstream's `test_pthread_create_nomem.c`, adapted, linked with mimalloc and with
  dlmalloc): in the new image `pthread_create` returns 6 (EAGAIN) for a block it cannot allocate and
  for a mailbox it cannot allocate, under both allocators: the mailbox check's first exercise. Built
  in e4ef493's image the test fails, with mimalloc at its first assertion (`pthread_create` did not
  return EAGAIN), with dlmalloc by a trap (memory access out of bounds).
- Negative control (B4): the cell's exact run on the published e4ef493: 29 spawns, 5 with
  `pthread_ptr` 0 (the first, the 25th spawn, at 2.2 s), then a trap (memory access out of bounds);
  the count 0 at the end, self-check 1, no panic. The cell fails all three checks there.
- In the release candidate (with 0050; `-build-v4.36.0-8143729`, gate-dir 87 ok): the same path, 24
  spawns, none with `pthread_ptr` 0, the panic after 18 of 48 tasks at 1020 MiB, the table 140,813
  (0050's core) at the first spawn, at the end and in the manifest, self-check 0.

Not exercised: the ENOMEM branch (nothing in Emscripten 7.0.0 returns ENOMEM from `pthread_create`),
and a browser run on a 0049 runtime (QED64's Chromium lane on the candidate is planned: below).

**For consumers.** No API change. 0049 alone leaves `lean.js` byte-identical to e4ef493's (B1); the
release's differs for 0050's reason (below). `lean.wasm` and the build id change.
- A browser host that hooks the proxied exit sees exit 1 after a pthread's panic, as for any
  out-of-memory panic, and a host's own call on the main runtime thread throws an `ExitStatus` when
  the panic happens inside it; a Node host judges by the `INTERNAL PANIC` line (above).
- Hosts keep their `pthread_ptr` 0 guard while any pin predates this patch (b081e7c, 0bf1fb2,
  e4ef493). A tripwire reads the table's count through `_lean_wasm_symtab_stats(8)`, never at a
  fixed address: of these three pins only e4ef493 keeps it at 0x400 (0x540 on 0bf1fb2, 0x520 on
  b081e7c), a build may move it, and 0050 changes the count.
- On a runtime from 0049 on, a host's `spawnThread` wrapper must not refuse a spawn by returning 6
  (EAGAIN): thread.cpp turns any EAGAIN from `pthread_create` into the out-of-memory panic. QED64's
  HARDENING #98 guard returns 6 only for `pthread_ptr` 0, which 0049 makes unreachable
  (EMBED-RUNTIME.md §5).
- This release's gate fails every runtime before 0049 on the `[0049]` checks (B4: e4ef493 fails all
  three), and e4ef493 on `[0050]` too: gate an older pin with its own release's tools. From this
  line a re-cut of e4ef493 stops, by value at the recipe check (its `Dockerfile` is not HEAD's), by
  reference at its gate (`stage-release.sh`: "gate failed", exit 31): re-cut it from a branch off
  its record commit (RELEASE.md).
- Acceptance on the candidate (K8 row 18): the usual gates, plus one Chromium lane of QED64's
  Phase 0 b3 at 6 GiB with the W1 heavy pass's spawn logging (S1), expecting no spawn with
  `pthread_ptr` 0 and only clean deaths (exit, or RUNTIME_ABORTED from a failed `new`). lean4game's
  F4 re-test logs each spawn's `pthread_ptr` and the table's count through
  `_lean_wasm_symtab_stats(8)`.

## 0050 — build: a stage2 core: native64's stage1 compiles the wasm build's core, and native64 gains a stage2 pass (8143729e52)

**Why** (K8 row 19; the native experiment of 2026-11-30, `work/stage2-core-2026-11-30/NOTES.md`, and
Phase 0, `work/phase0-2026-11-24/NOTES.md` §3, kernel-local). Upstream ships stage2 since v4.36.0
(lean4 6216cc198b, #15637, "we no longer ship oleans built by stage0"). Until this patch the line
stopped at stage1, so stage0, a snapshot of master, compiled its core library (Init, Std, Lean,
Lake) and generated the C that `lean.wasm` runs. v4.36.0's stage0 (a58a3fea0e) has #15559 ("do not
export realizations triggered only from proofs") without its revert #15655, which v4.36.0 and this
line carry: in 454 of 2,584 core modules the exported constant names differed from stock (realized
constants such as `eq_def`, match equations and splitters were private-only), and every core olean's
header said `4.36.0-pre`, stage0's identity. A `module` file imports only the exported part, so
`unfold` left matches unreduced where stock reduces them, and `Batteries.Data.Float.Lemmas` failed
to build: no `import Mathlib` on this line.

**What.** The build order inverts, and `native64.sh` runs in two passes around `build.sh`:
- `native64.sh <tag> stage1`, first: native stage0 and stage1 of HEAD's commit (its `SRC_PATHS`
  committed), configured by the new `docker-wasm64/configure-native64.sh` (native stage1's cmake
  line, moved there). That script is in `SRC_PATHS`, as `configure-qed64.sh` is, because it now
  configures `lean.wasm`'s core compiler. The pass compiles `native-src`, a detached worktree at
  that commit, and refuses it with local changes in `SRC_PATHS`: they would be compiled into that
  compiler, and the premise below could not see them. It records `native/STAGE1-COMMIT`.
- `build.sh` mounts `native/` read-only at `/lean-native`, and `configure-qed64.sh` passes
  `-DSTAGE1_PREV_STAGE=/lean-native/stage1`: native stage1 compiles the wasm build's core and
  generates its C, and the wasm build builds no stage0 (`STAGE0_CMAKE_EXECUTABLE_SUFFIX=` stays: it
  is stage1's `PREV_STAGE_CMAKE_EXECUTABLE_SUFFIX`). Its native stage1 must be built from the same
  `SRC_PATHS` (the two commits may differ only outside them). It records that stage1's commit and
  toolchain id in `PREV-STAGE` and refuses a build dir whose core another compiler wrote: Lake keys
  the core build by `LEAN_GITHASH`, the same for every compiler of a commit, so it would replay that
  core. It writes `BUILT-COMMIT` only when CMakeCache's `PREV_STAGE` is `/lean-native/stage1`.
- `native64.sh <tag> stage2`, after `build.sh`: stage2, the same core compiled by the same stage1,
  configured by the pass itself (the outer build's `stage2-cfgcmd.txt` plus
  `LEAN_PLATFORM_TARGET=wasm64-unknown-emscripten`, `USE_GITHASH=OFF` and `LEANC_CC=emcc`, which
  `make stage2` would drop). A `native/stage2` that another stage1 built is removed first
  (`native/STAGE2-PREV` names the stage1 behind it). The pass checks stage2's identity, the premise
  and the exported names (below), then writes `NATIVE-STAGE` (`stage2`) and `NATIVE-COMMIT` (the
  wasm build's `BUILT-COMMIT`).
- `mathlib-tree.sh` mounts `native/stage2` only (`native/stage1` is the core's bootstrap compiler,
  whose own core stage0 compiled) and runs Lake with `LEAN_GITHASH=<STAGE2-STAMP>`, so a workspace
  built on another core is rebuilt, not replayed. It removes `mathlib/MATHLIB-COMMIT` before
  anything can rewrite the trees, and writes it again only after the trees check (below) passes on
  every `*-tree`.
- `stage-release.sh` ships `native/<NATIVE-STAGE>` as native64 (`native/stage1` in an import build
  dir from before 0050) and, after packing, runs `core-pairing.py release`, strict, with no
  override. `import-release.sh build` runs native64's stage1 pass first.

No file under `src/` or `stage0/` changes: `lean.wasm` changes because its core's C is now native
stage1's.

**Checks.** `core-pairing.py` (new) has three:
- `premise` (the stage2 pass): the wasm build's core and native stage2's are one, every facet
  (`.olean`, `.olean.server`, `.olean.private`, `.ir`, `.ir.sig`) byte for byte, headers included,
  and every generated `.c` but `lean_wasm_symtab.c`; and every core facet's header names Lean X.Y.Z
  (`X.Y.Z-pre` means stage0 wrote it). It writes `native/STAGE2-STAMP`
  (`qed64-<commit>-stage2-<16 hex>`, for the stage2 toolchain and its core) only when the text
  changes: the text keys Lake (`LEAN_GITHASH`), and the file's mtime is the freshness line below.
- `trees` (`mathlib-tree.sh`, every tree of the selection): a selected file whose path the core has
  must be the wasm build's own bytes, and every other olean newer than `STAGE2-STAMP`: nothing
  replayed from a build on another core.
- `release` (`stage-release.sh`): every core artifact of every pack manifest, and native64's core
  facets and generated C, are the runtime build's own files: never stage2 oleans beside a
  stage0-compiled `lean.wasm`, or the reverse. A runtime whose core differs ships its own native64
  and Mathlib (RELEASE-PIPELINE.md, "A kernel-only fix").

`core-exports.py compare` (new; the stage2 pass, last): every core module's exported names (count
and digest, from `core-exports/Dump.lean` run by stage2) must equal those of
`core-exports/official-<tag>.tsv`. That reference is generated once per import by the official
toolchain, called by path (`core-exports.py official`; v4.36.0's by 611c117bfa, 2,584 modules), and
committed. Only the fork-patched modules of `core-exports/allow.txt` may differ (v4.36.0:
Lean.CompactedRegion, Lean.CoreM, Lean.Elab.Frontend, Lean.Environment, Lean.Language.Lean,
Lean.Server.FileWorker), and each entry must still be fork-patched, or it fails as stale: its source
(`src/<M>.lean` or `src/lake/<M>.lean`) differs between the tag and `--rev`, the stage1 pass's
commit. Since f373778471 that is a `git diff` from tree to tree; before, an entry whose file the
working tree lacked was reported stale.

**Gate** (`js/gate.mjs`, `[0050]`; probe `js/probes/module-unfold-core.lean`, the experiment's
nine-line repro). It rides on the 0042 persistent run, last, with a cache entry of its own
(`#[Init, Init.Data.OfScientific]`), so the gate gains no child. A `module` file's `unfold pack`
must reduce the `match`, as stock does: on both passes, no error, and `trace_state`'s goal opens
`⊢ (have actualMantissaBits`. Negative control on wasm: e4ef493's runtime compiles the probe with no
error, but its goal stays `⊢ (match finite s m e h with` on both passes, so the check fails there
(`work/stage2-release-2026-12-01/b4b-0050-negctl/`, kernel-local).

**Measured** (the release candidate, `-build-v4.36.0-8143729`, built from 8143729e52 by
`c-release.sh` on 2026-12-01; `work/stage2-release-2026-12-01/c-release.log`, kernel-local):
- C1 native stage1 9.5 min, C2 `build.sh` 9 min, C3 the stage2 pass 9 min (each with a ccache seeded
  from earlier builds), C4 gate-dir 41 min.
- C1: Lean 4.36.0 for wasm64-unknown-emscripten. C2: CMakeCache's `PREV_STAGE` is
  `/lean-native/stage1`; check-link finds 0 undefined symbols, and the funclet guard passes.
- C3, the premise: 12,943 core facets and 2,592 generated C files identical between the wasm build
  and native stage2, none on one side only; 0 headers not naming Lean 4.36.0. The exported names:
  2,584 modules on both sides, 6 differ (the 6 allowed), none on one side only. The stamp is
  `qed64-8143729e5280-stage2-54b88e35610003d1`.
- C4: gate-dir 87 ok, 0 FAIL (0049's 86 and `[0050]`): `⊢ (have actualMantissaBits := m.log2; …` on
  both passes. 0049's cell takes the same path as without 0050 (24 spawns, the panic after 18 of 48
  tasks at 1020 MiB).
- The 0039 table has 140,813 entries (140,861 with stage0's core). R10's `publicScope` for a
  `module` file with `public import Lean` is 155,865 (149,895 on e4ef493 and on 0049 alone; stock
  127,639: a superset, as 0042 allows). The legacy `decide` on `Nat.toDigits` still fails, a known
  deviation (0042, "Unchanged on purpose": its body is only in `.olean.private`, which an import at
  `.server` does not use).
- `lean.js` is not byte-identical to e4ef493's (the plan had expected it to be): it has the same
  length (117,883 B) and differs in 10 bytes, the 3 keys of `ASM_CONSTS`, the addresses of the
  EM_ASM strings, which moved by -2,080 bytes with the data segment. The glue's code is unchanged
  (S2 and S6 pass), but a `lean.js` pairs only with its own `lean.wasm`.
- `import Mathlib` through `lean_wasm_compile` on the candidate runtime, with the 2026-11-30
  experiment's whole-Mathlib tree (its core byte-identical to the candidate's): 11,125 modules and 0
  errors on both passes, 13 s, 4.37 GB RSS (`d-release.sh` W0).

Natively, on 2026-11-30 (the experiment, on e4ef4939d6's sources): stage2 built in 547 s; the core's
IR compiled by stage0 and by stage1 differs in 22 of 2,126 modules (no named public function changes
arity, borrow or type), and so do their generated C files; `lake build Mathlib` on stage2 compiled
9,117 modules, 0 failed.

**For consumers.** A new runtime (new build id; `lean.wasm`'s core C differs, and its 0039 table has
140,813 entries) and every core olean changes (headers `4.36.0`, githash still ""). Adopt the whole
release together: the runtime, every pack (with `mathlib-rest`, which needs this core: K8 row 20)
and native64. Never mix a stage2-core runtime with packs, snapshots or a native64 of an older
release, or the reverse: e4ef493 and this release both say Lean 4.36.0 with Mathlib fc4f59e577, and
the Lean version is all that the pack-to-runtime rule compares (js/formats/README.md, "Pairing
rules"), so pair them by release. Staging refuses such a mix (`core-pairing.py release`); a host
that mixes them by hand binds IR to compiled code it does not describe. Every app rebakes its
snapshots and recompiles against the release's packs, and a host that needs the stage2 core (all of
Mathlib; stock's realized constants in a `module` file) floors `kernel.patch` at 0050. native64's
githash is still "", the same as e4ef493's: a Lake workspace built with an earlier native64 must be
rebuilt from clean (or built with its own `LEAN_GITHASH`), or Lake replays oleans compiled against
the old core. In a build dir from this patch on, `native/stage1` is the bootstrap, which holds
stage0's core: read `native/stage2` (`native/NATIVE-STAGE`). A kernel-only fix under `src/Init`,
`src/Std`, `src/Lean`, `src/lake` or `stage0` now changes native stage1 and so the core's bytes: it
needs native64's two passes and a Mathlib rebuild (RELEASE-PIPELINE.md, "A kernel-only fix").

## 0051 — toolchain: lean-emscripten 7.0.3 (Profile A Elastic Stack), IR stack_space_exception catch, Lean.Parser stack guard, and v4.37.0 Emscripten fixes (4da0c71f68)

**Why.** Three goals landed together on the Lean `v4.37.0` import:
- Replace upstream Python Emscripten and Binaryen `wasm-opt` in the toolchain container with the pure
  Lean 4 compiler driver (`FawadHa1der/lean-emscripten` @ `8574357feb44dce92d509d46b5352b6830e242d1`,
  built on `leanprover/lean4:v4.37.0` over `emscripten/emsdk:7.0.3`), enabling Profile A: Tier-1
  tail-call / stack-frame optimizations (`-mtail-call`, `--wasm-opt-tail-call`,
  `--wasm-opt-shrink-frames`) plus Surgical Elastic Stack (`--wasm-opt-elastic-stack`,
  `--wasm-opt-elastic-stack-filter="*lean::type_checker::*,*lean::ir::interpreter::*"`,
  `--wasm-opt-elastic-stack-max-depth=64`).
- Eliminate the remaining browser worker-death recursion vectors:
  1. Under Elastic Stack, extreme `#eval` recursion (`#eval deep 100000`) hits the 8 MiB Emscripten C
     shadow stack and throws C++ `lean::stack_space_exception` (a `throwable`, not a `lean::exception`),
     which previously escaped `ir_interpreter.cpp` as an uncaught `WebAssembly.Exception`.
  2. Deep unbalanced parentheses (`180+` / `250` raw `(`) recursed through `Lean.Parser`'s indirect
     closure table (`lean_apply_2`) without hitting `Core.checkSystem`, overflowing Chrome's ~0.68 MiB
     pthread JS/Wasm stack on every build.
- Adapt upstream Lean `v4.37.0` to Emscripten wasm64: `Environment.setIsModule` for `ImportedConsts`,
  vendored `libuv v1.53.0` (`pthread_setname_np`/`pthread_getname_np` declared by musl headers under
  `_GNU_SOURCE` but absent from Emscripten `libc-mt.a`), and `src/runtime/io.cpp` `lean_io_rename_if_new`
  (Linux-only `<linux/fs.h>` / `SYS_renameat2` guarded with an Emscripten `lstat` + `rename` fallback).

**What.**
- `docker-wasm64/Dockerfile`: multi-stage build compiling `lean-emscripten` from source on Lean
  `v4.37.0`, building host `libuv v1.53.0` for native stage0/1/2 (Ubuntu 24.04's `libuv1-dev` is
  1.48.0, lacking `UV_ENOEXEC`), preserving the `$checkMailbox` keepalive patch (`0020`), verifying
  upstream `emscripten#28402` (`0049`) in Emscripten 7.0.3, bundling `/opt/lean-emscripten`, and
  removing upstream `/emsdk/upstream/emscripten` and all Binaryen `wasm-*` tools. Image tag:
  `qed64-toolchain:lean-emscripten-7.0.3`.
- `src/CMakeLists.txt`: adds Profile A link flags (`-mtail-call` + `--wasm-opt-*` Elastic Stack flags)
  for Emscripten builds, patches vendored `libuv v1.53.0` `src/unix/thread.c` to return `UV_ENOSYS`
  on `__EMSCRIPTEN__`, and writes `libuv-emscripten.patch` with `file(WRITE ...)` so CMake list
  splitting never strips C semicolons.
- `src/library/ir_interpreter.cpp`: widens `catch (exception & ex)` to `catch (throwable & ex)` plus
  `catch (std::bad_alloc const &)` in `init_fn`, `lean_eval_main`, and `lean_eval_const`, converting
  `stack_space_exception` into a clean Lean evaluation error instead of an uncaught Wasm exception.
- `src/Lean/Parser/Basic.lean`, `src/Lean/Parser/Module.lean`, `src/runtime/stackinfo.cpp`: adds a
  lightweight private `checkWasmParserStack` guard (using `wasm.stackExhausted` and the 0036 phrase)
  in `prattParser` and parser backtracking short-circuits, keeping exported module symbols unchanged
  from upstream `v4.37.0`.
- `src/Lean/Environment.lean`: updates `setIsModule` for `v4.37.0`'s `ImportedConsts` layout.
- `src/runtime/io.cpp`: guards `<linux/fs.h>`/`<sys/syscall.h>` against `LEAN_EMSCRIPTEN` and adds
  an Emscripten `lean_io_rename_if_new` implementation.
- `wasm64-build/check-eh-funclets.sh`: supports LLVM 24's `-win-eh-prepare-cleanups=false` flag.
- `wasm64-build/js/gate.mjs`: detects Elastic Stack builds via the linear `Fin 600` kernel probe
  (`deep-recursion-kernel-elastic.lean` and `stack-guard-code-elastic.lean`), asserts `wasm.stackExhausted`
  on both Meta `Fin 40` and Parser `250` unbalanced `(`, verifies `#eval deep 8000` prints `8000`,
  and verifies `#eval deep 100000` terminates cleanly with zero uncaught `WebAssembly.Exception` and a
  surviving worker thread.

**Measured** (import build `wasm64-lean-kernel-build-v4.37.0`, commit `4da0c71f68b22ac83eeac054c515850914ed298c`,
on `qed64-toolchain:lean-emscripten-7.0.3` / `linux/x86_64`):
- `lean.wasm`: `115,718,898` B (`110.36 MiB`, buildId `wasm64-6f18dd381cee78a1`); `lean.js`: `149,323` B;
  V8 `WebAssembly.Module` compile `580.8 ms`; 80 exports, 68 imports, 1 defined memory.
- Elastic Stack link stats: `instrumented 98/184136 functions (spillMemIdx=1, depthIsoDirect=132,
  depthIsoIndirect=4, validated=true)`.
- `gen-exports.py --check`: `148,365` native-symbol table entries (`fnv 8be3e3fac72ea818`), 25 JS
  contract exports; `check-link.py`: 0 undefined symbols, 0 signature-mismatch stubs, all 18
  `lean_apply_*` out of line; `check-eh-funclets.sh`: 120/120 C++ TUs + libc++/libc++abi/libunwind
  identical (`0` differ), all 3 LLVM 24 controls differ.
- `native64 stage2`: `13,273` core facets and `2,658` generated C files byte-identical between the
  wasm build and native stage2 (`0` differ, `0` non-4.37.0 headers); `core-exports.py compare` vs
  `official-v4.37.0.tsv`: `2,650` modules on both sides, `6` differ (`6` allowed, `0` disallowed);
  stamp `qed64-4da0c71f68b2-stage2-646ef873d06a1092`.
- Release gate (`import-release.sh gate v4.37.0`): `92 ok, 0 FAIL` (`GATE PASSED` in `5m 04s`),
  including `[0049]` 1024 MiB cap (`25 spawns, 0 NULL`, symtab intact `148365`), `[ElasticStack]`
  `Fin 600` proved cleanly at Chrome's `0.68 MiB` stack, `[0051]` parser `250` unbalanced `(`
  guarded with `wasm.stackExhausted`, `#eval deep 8000` -> `8000`, `#eval deep 100000` caught
  cleanly with surviving thread, `[0050]` stage2 equations, and `[R10]` `init.snap` (`350,055,813` B
  loaded in `298 ms`).

**For consumers.** New Lean minor (`4.37.0`), new runtime (`wasm64-6f18dd381cee78a1`), new Emscripten
7.0.3 glue (`lean-emscripten 7.0.3`, which natively chunks >1 GiB NODEFS transfers via
`NODEFS.doChunkedIO` while remaining compatible with QED64's `hardenNodefs`), and stage2 core +
Mathlib `v4.37.0` packs. Adopt the whole release together and rebake all snapshots (`init`, `mathlib`,
`full`). Deep kernel `decide +kernel` proofs (`Fin 600`) and deep `#eval` recursion (`depth 8000`)
now succeed cleanly on browser stacks, while extreme `#eval` (`100000`) and unbalanced deep `(`
(`250`) return clean Lean error diagnostics with zero worker deaths.

