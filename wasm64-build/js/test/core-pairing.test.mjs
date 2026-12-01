// ../core-pairing.py and ../core-exports.py (PATCHES 0050, the stage2 core) on synthetic trees: the
// premise native64.sh's stage2 pass checks, the freshness guard mathlib-tree.sh runs on every tree of its
// selection, the pairing stage-release.sh checks on the staged pack manifests, and the exported-names
// comparison against the committed official reference with its allowlist (its fork-patched check on a
// scratch git repository).
// Real-data controls (2026-12-01, read-only): the pairing passes on lean-v4.36.0-e4ef493
// as staged (25,068 core artifacts, 12,943 native64 facets, 0 differ) and fails with the stage2
// experiment's native64 beside it (2,591 modules); the guard passes on the experiment's trees and fails on
// a stage0 core or a replayed tree. The scripts need python3; these tests skip without it.
import { test, after } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const BUILD = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const PAIR = path.join(BUILD, "core-pairing.py");
const made = [];
const tmp = () => { const d = fs.mkdtempSync(path.join(os.tmpdir(), "l4w-core-")); made.push(d); return d; };
after(() => { for (const d of made) fs.rmSync(d, { recursive: true, force: true }); });
const python = spawnSync("python3", ["--version"]).status === 0 ? "python3" : null;
const noPython = python ? false : "python3 is not on PATH";
const write = (file, bytes) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, bytes); };
const sha = (b) => createHash("sha256").update(b).digest("hex");
const FACETS = [".olean", ".olean.server", ".olean.private", ".ir", ".ir.sig"];

/** An olean-format facet: the 80-byte header ("olean", version 2, flags 0, Lean version, githash), then a body. */
function facet(version, body) {
  const h = Buffer.alloc(80);
  h.write("olean", 0, "latin1"); h[5] = 2; h[6] = 0; h.write(version, 7, "latin1");
  return Buffer.concat([h, Buffer.from(body)]);
}

/** A stage dir: lib/lean with every facet of `modules`, lib/temp with their C, bin/{lean,lake}. */
function stage(root, modules, { version = "4.36.0", tweak = {}, symtab = false } = {}) {
  for (const m of modules) {
    const rel = m.split(".").join("/");
    for (const f of FACETS) write(path.join(root, "lib/lean", rel + f), facet(version, `${m}${f}${tweak[m + f] ?? ""}`));
    write(path.join(root, "lib/temp", rel + ".c"), `// ${m}${tweak[m + ".c"] ?? ""}\n`);
  }
  if (symtab) write(path.join(root, "lib/temp/lean_wasm_symtab.c"), "// wasm only\n");
  write(path.join(root, "bin/lean"), "lean"); write(path.join(root, "bin/lake"), "lake");
  return root;
}
const CORE = ["Init", "Init.Prelude", "Std.Data", "Lean.Elab.App"];
const pair = (...args) => spawnSync(python, ["-I", PAIR, ...args], { encoding: "utf8" });

test("premise: one core, byte for byte, C included and the wasm-only table aside, headers naming the release", { skip: noPython }, () => {
  const d = tmp();
  const wasm = stage(path.join(d, "wasm"), CORE, { symtab: true }), native = stage(path.join(d, "native"), CORE);
  const ok = pair("premise", "--wasm", wasm, "--native", native, "--version", "4.36.0", "--stamp", path.join(d, "STAMP"), "--label", "t");
  assert.equal(ok.status, 0, ok.stdout + ok.stderr);
  const first = fs.readFileSync(path.join(d, "STAMP"), "utf8"); const t0 = fs.statSync(path.join(d, "STAMP")).mtimeMs;
  assert.match(first, /^t-[0-9a-f]{16}\n$/);
  // unchanged toolchain and core: the stamp (and its mtime, the freshness line) is kept
  assert.equal(pair("premise", "--wasm", wasm, "--native", native, "--version", "4.36.0", "--stamp", path.join(d, "STAMP"), "--label", "t").status, 0);
  assert.equal(fs.statSync(path.join(d, "STAMP")).mtimeMs, t0);
  // a facet, a C file, or a stage0 ('-pre') header each fail it
  for (const [opts, why] of [[{ tweak: { "Lean.Elab.App.ir": "x" } }, /1 differ/], [{ tweak: { "Std.Data.c": "x" } }, /C differs/],
    [{ version: "4.36.0-pre" }, /header is not Lean 4\.36\.0/]]) {
    const n2 = stage(path.join(tmp(), "native"), CORE, opts);
    const r = pair("premise", "--wasm", opts.version ? n2 : wasm, "--native", n2, "--version", "4.36.0");
    assert.equal(r.status, 1, r.stdout); assert.match(r.stdout, why);
  }
});

test("trees: core files must be the core's bytes, every other olean newer than the stamp", { skip: noPython }, () => {
  const d = tmp(), core = stage(path.join(d, "core"), CORE), stamp = path.join(d, "STAMP");
  write(stamp, "t-0\n"); const past = new Date(Date.now() - 60_000); fs.utimesSync(stamp, past, past);
  const tree = path.join(d, "essential-tree");
  fs.mkdirSync(path.join(tree, "Lean/Elab"), { recursive: true });
  // the selection hard-links the core's own files (mathlib-select.py): older than the stamp, judged by content
  for (const f of FACETS) fs.linkSync(path.join(core, "lib/lean/Lean/Elab/App" + f), path.join(tree, "Lean/Elab/App" + f));
  const old = new Date(Date.now() - 600_000);
  for (const f of FACETS) fs.utimesSync(path.join(tree, "Lean/Elab/App" + f), old, old);
  write(path.join(tree, "Mathlib/Logic.olean"), facet("4.36.0", "m"));
  let r = pair("trees", tree, "--core", path.join(core, "lib/lean"), "--after", stamp);
  assert.equal(r.status, 0, r.stdout);
  // every tree is judged (mathlib-tree.sh passes each <tier>-tree the selection wrote): a replayed olean in a second one fails
  const extra = path.join(d, "extra-tree");
  write(path.join(extra, "Mathlib/Order.olean"), facet("4.36.0", "x"));
  assert.equal(pair("trees", tree, extra, "--core", path.join(core, "lib/lean"), "--after", stamp).status, 0);
  const replayed = new Date(Date.now() - 120_000); fs.utimesSync(path.join(extra, "Mathlib/Order.olean"), replayed, replayed);
  r = pair("trees", tree, extra, "--core", path.join(core, "lib/lean"), "--after", stamp);
  assert.equal(r.status, 1); assert.match(r.stdout, /older than the stage2 toolchain \(replayed from another core\?\): 1, e\.g\. \S*extra-tree\/Mathlib\/Order\.olean/);
  // a core file that is not the core's (another core) …
  fs.rmSync(path.join(tree, "Lean/Elab/App.olean")); write(path.join(tree, "Lean/Elab/App.olean"), facet("4.36.0-pre", "Lean.Elab.App.olean"));
  r = pair("trees", tree, "--core", path.join(core, "lib/lean"), "--after", stamp);
  assert.equal(r.status, 1); assert.match(r.stdout, /not the core's bytes: 1/);
  // … or an olean older than the stamp (replayed)
  fs.copyFileSync(path.join(core, "lib/lean/Lean/Elab/App.olean"), path.join(tree, "Lean/Elab/App.olean"));
  const older = new Date(Date.now() - 120_000); fs.utimesSync(path.join(tree, "Mathlib/Logic.olean"), older, older);
  r = pair("trees", tree, "--core", path.join(core, "lib/lean"), "--after", stamp);
  assert.equal(r.status, 1); assert.match(r.stdout, /older than the stage2 toolchain/);
});

test("release: every core artifact of every pack and native64's core are the runtime build's own", { skip: noPython }, () => {
  const d = tmp(), R = stage(path.join(d, "runtime"), CORE, { symtab: true }), N = stage(path.join(d, "native"), CORE);
  const profiles = path.join(d, "profiles");
  const manifest = (id, mods, lib) => write(path.join(profiles, `${id}.manifest.json`), JSON.stringify({ content: { modules: Object.fromEntries(mods.map((m) => [m, {
    imports: [], artifacts: Object.fromEntries(FACETS.map((f) => { const rel = m.split(".").join("/") + f; return [f.slice(1), { filename: rel, digest: `sha256:${sha(fs.readFileSync(path.join(lib, rel)))}` }]; })) }])) } }));
  manifest("lean-lib", CORE, path.join(R, "lib/lean"));
  const ess = path.join(d, "ess"); for (const f of FACETS) write(path.join(ess, "Lean/Elab/App" + f), fs.readFileSync(path.join(R, "lib/lean/Lean/Elab/App" + f)));
  write(path.join(ess, "Mathlib/Logic.olean"), facet("4.36.0", "m")); write(path.join(ess, "Mathlib/Logic.ir"), facet("4.36.0", "m"));
  manifest("mathlib-essential", ["Lean.Elab.App"], ess);
  let r = pair("release", "--runtime", R, "--native", N, "--profiles", profiles);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  // another core's file in a pack (stage2 oleans beside a stage0-compiled lean.wasm, or the reverse)
  write(path.join(ess, "Lean/Elab/App.olean"), facet("4.36.0-pre", "Lean.Elab.App.olean")); manifest("mathlib-essential", ["Lean.Elab.App"], ess);
  r = pair("release", "--runtime", R, "--native", N, "--profiles", profiles);
  assert.equal(r.status, 1); assert.match(r.stdout, /mathlib-essential:olean/);
  // native64's generated C from another core
  manifest("mathlib-essential", ["Lean.Elab.App"], path.join(R, "lib/lean"));
  const N2 = stage(path.join(tmp(), "native"), CORE, { tweak: { "Init.Prelude.c": "x" } });
  r = pair("release", "--runtime", R, "--native", N2, "--profiles", profiles);
  assert.equal(r.status, 1); assert.match(r.stdout, /native64 C:Init\/Prelude\.c/);
});

// the reference native64.sh's stage2 pass compares against: the committed official-<tag>.tsv (the newest)
const REFS = path.join(BUILD, "core-exports");
const REF = fs.readdirSync(REFS).filter((f) => /^official-v\d+\.\d+\.\d+\.tsv$/.test(f)).sort().at(-1);
test("core-exports compare: our dump against the official reference; differences only on the allowlist", { skip: noPython || (REF ? false : "no official reference committed") }, () => {
  const tag = REF.slice("official-".length, -".tsv".length);
  const rows = fs.readFileSync(path.join(REFS, REF), "utf8").split("\n").filter((l) => l && !l.startsWith("#")).map((l) => l.split("\t"));
  const d = tmp(), dump = path.join(d, "dump.tsv"), allow = path.join(d, "allow.txt");
  // Dump.lean's output: each module's olean path, exported and private counts, the exported names' digest
  const raw = (rs) => rs.map(([m, ...r]) => [`/x/lib/lean/${m.split(".").join("/")}.olean`, ...r].join("\t")).join("\n") + "\n";
  // --repo: an empty dir by default (no allowlist entry, so git is never asked), or a scratch repository
  const compare = (repo = d, ...more) => spawnSync(python, ["-I", path.join(BUILD, "core-exports.py"), "compare", dump, tag, "--allow", allow, "--repo", repo, ...more], { encoding: "utf8" });
  write(allow, "# none\n"); write(dump, raw(rows));
  let r = compare();
  assert.equal(r.status, 0, r.stdout + r.stderr);
  // one module's exported names differ: outside the allowlist
  const m = rows[1][0];
  write(dump, raw(rows.map((x) => (x[0] === m ? [m, x[1], x[2], `${x[3]}0`] : x))));
  r = compare();
  assert.equal(r.status, 1); assert.match(r.stdout, new RegExp(`OUTSIDE the allowlist: 1: ${m.replaceAll(".", "\\.")}$`, "m"));
  // allowed, and an entry must still be fork-patched: its source differs between <tag> and --rev, read from the
  // repository's commits, never its working tree. A scratch repository: <tag> holds m's and m2's sources; the
  // next commit (the fork) changes m's
  const g = tmp(), m2 = rows[2][0], src = (x) => path.join(g, "src", `${x.split(".").join("/")}.lean`);
  const git = (...args) => {
    const x = spawnSync("git", ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main", ...args], { cwd: g, encoding: "utf8" });
    assert.equal(x.status, 0, `git ${args.join(" ")}: ${x.stderr}`);
    return x.stdout.trim();
  };
  git("init", "-q"); write(src(m), "-- the tag's\n"); write(src(m2), "-- unchanged\n");
  git("add", "-A"); git("commit", "-q", "-m", "tag"); git("tag", tag);
  write(src(m), "-- the fork's\n"); git("commit", "-q", "-am", "fork");
  const rev = git("rev-parse", "HEAD");
  write(allow, `${m} fork-patched\n`);
  r = compare(g);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  // a working tree that lacks the file changes nothing (--rev's tree is read, here given explicitly)
  fs.rmSync(src(m));
  r = compare(g, "--rev", rev);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  // an entry whose source the fork left as the tag's, or that has no source in either tree, is stale
  write(allow, `${m} fork-patched\n${m2} unchanged\nInit.NoSuchModule nowhere\n`);
  r = compare(g);
  assert.equal(r.status, 1); assert.match(r.stdout, /stale allowlist entries \(not fork-patched\): 2: /); assert.doesNotMatch(r.stdout, /OUTSIDE/);
  // a --repo git cannot read is a failed diff, never "fork-patched" or "stale": exit 2
  r = compare(d);
  assert.equal(r.status, 2, r.stdout + r.stderr); assert.match(r.stderr, /^core-exports: git diff .* failed \(exit \d+\)/m);
  // a module Dump.lean could not read (its ERR line has three fields) is reported as such
  write(allow, "# none\n"); write(dump, raw(rows).replace(/^(\S+)\t.*$/m, "$1\tERR\tsome error"));
  r = compare();
  assert.equal(r.status, 1, r.stdout + r.stderr); assert.match(r.stdout, /unreadable: 1: /);
  // an allowlist or a dump that is not there is unreadable input, not a difference: exit 2, no traceback
  write(dump, raw(rows));
  for (const [what, args] of [["allowlist", [dump, tag, "--allow", path.join(d, "none.txt")]], ["dump", [path.join(d, "none.tsv"), tag, "--allow", allow]]]) {
    r = spawnSync(python, ["-I", path.join(BUILD, "core-exports.py"), "compare", ...args, "--repo", d], { encoding: "utf8" });
    assert.equal(r.status, 2, `${what}: ${r.stdout}${r.stderr}`); assert.match(r.stderr, /^core-exports: cannot read /m); assert.doesNotMatch(r.stderr, /Traceback/);
  }
});
