// ../mathlib-select.py, the release's Mathlib selection, on synthetic Lake trees: a module header has
// no size limit (until 2026-11-24 the script read only the first 20,000 characters of a file, which
// cut a module name in two, or silently dropped the imports past the cut; Mathlib.lean's header is
// about 476 KB, Mathlib/Tactic.lean's about 19.5 KB). The third tier (rest roots: mathlib-rest, the
// rest of Mathlib) leaves essential and extra as they are without it, is disjoint from both, and
// refuses a stale umbrella. The script needs python3; its tests skip without it.
import { test, after } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const BUILD = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const SELECT = path.join(BUILD, "mathlib-select.py");
const made = [];
const tmp = () => { const d = fs.mkdtempSync(path.join(os.tmpdir(), "l4w-select-")); made.push(d); return d; };
after(() => { for (const d of made) fs.rmSync(d, { recursive: true, force: true }); });
const write = (file, text) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
const python = spawnSync("python3", ["--version"]).status === 0 ? "python3" : null;
const noPython = python ? false : "python3 is not on PATH";

const OLD_LIMIT = 20000;
const leaf = (k) => `Mathlib.Tactic.M${String(k).padStart(4, "0")}`;

/** A Mathlib checkout with a Lake build and an empty package dir, plus a core src/lib with Init.
 * `modules`: {Module.Name: source text}; every module gets a built .olean and .ir. */
function lakeTree(modules) {
  const root = tmp(), ml = path.join(root, "mathlib4"), lib = path.join(ml, ".lake", "build", "lib", "lean");
  fs.mkdirSync(path.join(ml, ".lake", "packages"), { recursive: true });
  const coreSrc = path.join(root, "core", "src"), coreLib = path.join(root, "core", "lib", "lean");
  write(path.join(coreSrc, "Init.lean"), "prelude\n");
  write(path.join(coreLib, "Init.olean"), "init");
  for (const [mod, text] of Object.entries(modules)) {
    const rel = mod.split(".").join("/");
    write(path.join(ml, `${rel}.lean`), text);
    write(path.join(lib, `${rel}.olean`), mod);
    write(path.join(lib, `${rel}.ir`), mod);
  }
  return { root, ml, coreSrc, coreLib, out: path.join(root, "out") };
}

function run(t, mode, roots, extraRoots = "", restRoots = null) {
  fs.mkdirSync(t.out, { recursive: true });
  const rest = restRoots === null ? [] : [restRoots];
  return spawnSync(python, ["-I", SELECT, mode, t.ml, t.coreLib, t.coreSrc, t.out, roots, extraRoots, ...rest], { encoding: "utf8" });
}
const listed = (t, name) => fs.readFileSync(path.join(t.out, `${name}-modules.txt`), "utf8").split("\n").filter(Boolean);

test("mathlib-select: a header far past 20,000 characters selects every import, the last one included", { skip: noPython }, () => {
  const N = 1500;
  const head = ["module", "", "/-! The umbrella: one import per tactic. -/", ""];
  for (let k = 0; k < N; k++) head.push(`public import ${leaf(k)}`);
  const umbrella = head.join("\n") + "\n";
  assert.ok(umbrella.length > 2 * OLD_LIMIT);
  const modules = { "Mathlib.Tactic": umbrella };
  for (let k = 0; k < N; k++) modules[leaf(k)] = "module\n\ntheorem t : True := trivial\n";
  const t = lakeTree(modules);
  const r = run(t, "select", "Mathlib.Tactic");
  assert.equal(r.status, 0, r.stderr);
  const got = listed(t, "essential");
  assert.equal(got.length, N + 1);
  assert.ok(got.includes(leaf(N - 1)) && got.includes("Mathlib.Tactic"));
  assert.ok(!got.includes("Init"), "Init is the lean-core pack's");
  const last = path.join(t.out, "essential-tree", leaf(N - 1).split(".").join("/"));
  assert.ok(fs.existsSync(`${last}.olean`) && fs.existsSync(`${last}.ir`));
});

test("mathlib-select: the old cut points all select in full", { skip: noPython }, async (t) => {
  // Pad the text before the imports so that the old read's first unread character (index 20,000)
  // falls at the given offset in the import lines.
  const variants = {
    "inside a module name": (imp) => imp.indexOf("M0001") + 3,
    "inside the keyword import": (imp) => imp.indexOf(`import ${leaf(1)}`) + 3,
    "between two imports": (imp) => imp.indexOf(`import ${leaf(1)}`),
  };
  for (const [what, at] of Object.entries(variants)) {
    await t.test(what, () => {
      const imports = [0, 1, 2].map((k) => `import ${leaf(k)}`).join("\n") + "\n";
      const before = "module\n/- ", close = " -/\n";
      const pad = OLD_LIMIT - at(imports) - before.length - close.length;
      assert.ok(pad > 0);
      const text = before + "c".repeat(pad) + close + imports;
      assert.equal(text.indexOf(imports) + at(imports), OLD_LIMIT);
      const modules = { "Mathlib.Tactic": text };
      for (const k of [0, 1, 2]) modules[leaf(k)] = "module\n";
      const tree = lakeTree(modules);
      const r = run(tree, "select", "Mathlib.Tactic");
      assert.equal(r.status, 0, r.stderr);
      assert.deepEqual(listed(tree, "essential"), ["Mathlib.Tactic", leaf(0), leaf(1), leaf(2)]);
    });
  }
  await t.test("inside a nested block comment, with an import after it", () => {
    const text = `module\n/- outer /- inner -/ still outer ${"x".repeat(OLD_LIMIT + 5000)} -/\nimport ${leaf(7)}\n`;
    const tree = lakeTree({ "Mathlib.Tactic": text, [leaf(7)]: "module\n" });
    const r = run(tree, "select", "Mathlib.Tactic");
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(listed(tree, "essential"), ["Mathlib.Tactic", leaf(7)]);
  });
});

test("mathlib-select: the header ends at the first command (a later import, commented or not, an unterminated comment)", { skip: noPython }, () => {
  const t = lakeTree({
    "Mathlib.Tactic": [
      "module", `import ${leaf(4)}`, "", "theorem t : True := trivial",
      "import Mathlib.Tactic.Nope",          // after the first command: body, never header
      "-- import Mathlib.Tactic.Nope", "/- unterminated", "import Mathlib.Tactic.Nope",
    ].join("\n") + "\n",
    [leaf(4)]: "module\n",
  });
  const r = run(t, "select", "Mathlib.Tactic");
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(listed(t, "essential"), ["Mathlib.Tactic", leaf(4)]);
});

test("mathlib-select: the header grammar (prelude, private/meta/all, a comment right after a name, no trailing newline)", { skip: noPython }, () => {
  const t = lakeTree({
    "Mathlib.Tactic": [
      "module", "prelude",
      `private import ${leaf(1)}`, `meta import ${leaf(2)}`, `public meta import all ${leaf(3)}`,
      `import ${leaf(4)}-- a comment right after the name`,
      `import ${leaf(5)}`,
      "theorem t : True := trivial",
    ].join("\n") + "\n",
    [leaf(1)]: "module\n", [leaf(2)]: "module\n", [leaf(3)]: "module\n", [leaf(4)]: "module\n",
    [leaf(5)]: `module\nimport ${leaf(6)}`,      // no trailing newline: the last word still counts
    [leaf(6)]: "module\n",
  });
  const r = run(t, "select", "Mathlib.Tactic");
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(listed(t, "essential"), ["Mathlib.Tactic", leaf(1), leaf(2), leaf(3), leaf(4), leaf(5), leaf(6)]);
});

test("mathlib-select: a deprecated_module shim past 20,000 characters is still found", { skip: noPython }, () => {
  const t = lakeTree({
    "Mathlib.Tactic": `module\nimport ${leaf(2)}\n`,
    [leaf(2)]: "module\n",
    // a long copyright/doc comment before the header pushes `deprecated_module` past the old read
    "Mathlib.Old": `/- ${"c".repeat(OLD_LIMIT + 5000)} -/\nmodule\npublic import ${leaf(2)}\ndeprecated_module (since := "2026-11-24")\n`,
  });
  const r = run(t, "shims", "Mathlib.Tactic");
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^essential Mathlib\.Old$/m);
  const s = run(t, "select", "Mathlib.Tactic");
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(listed(t, "essential"), ["Mathlib.Old", "Mathlib.Tactic", leaf(2)]);
});

// A Mathlib whose umbrella (Mathlib.lean, mk_all's list) imports its files: A is essential's root, B the
// extra root, and only the umbrella reaches Sub.C (in a subdirectory, as nearly every Mathlib file is) and
// D. A shim points into each tier: Old -> A (essential), OldB -> B (extra), OldC -> Sub.C, which the
// umbrella imports, as Mathlib.lean imports every shim (rest, by closure), and OldD -> D, which it does
// not (rest, by the shim rule).
const shim = (target) => `module\npublic import ${target}\ndeprecated_module (since := "2026-12-01")\n`;
const UMBRELLA_FILES = {
  "Mathlib.A": "module\n",
  "Mathlib.B": "module\nimport Mathlib.A\n",
  "Mathlib.Sub.C": "module\nimport Mathlib.B\n",
  "Mathlib.D": "module\n",
  "Mathlib.Old": shim("Mathlib.A"),
  "Mathlib.OldB": shim("Mathlib.B"),
  "Mathlib.OldC": shim("Mathlib.Sub.C"),
};
function wholeMathlib(more = {}) {
  const umbrella = `module\n\n${Object.keys(UMBRELLA_FILES).map((m) => `public import ${m}`).join("\n")}\n`;
  return lakeTree({ Mathlib: umbrella, ...UMBRELLA_FILES, "Mathlib.OldD": shim("Mathlib.D"), ...more });
}
const read = (t, f) => fs.readFileSync(path.join(t.out, f), "utf8");
const has = (t, f) => fs.existsSync(path.join(t.out, f));

test("mathlib-select: a rest root leaves essential and extra (their shims included) as they are without it", { skip: noPython }, () => {
  const t = wholeMathlib();
  let r = run(t, "select", "Mathlib.A", "Mathlib.B");
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(listed(t, "essential"), ["Mathlib.A", "Mathlib.Old"]);
  assert.deepEqual(listed(t, "extra"), ["Mathlib.B", "Mathlib.OldB"]);
  assert.deepEqual(read(t, "shims-skipped.txt").split("\n").filter(Boolean), ["Mathlib.OldC", "Mathlib.OldD"]);
  const before = Object.fromEntries(["essential-modules.txt", "essential-selection.json", "extra-modules.txt", "extra-selection.json"]
    .map((f) => [f, read(t, f)]));

  // the umbrella imports Old and OldB: in one closure with it they would move to rest; they stay put
  r = run(t, "select", "Mathlib.A", "Mathlib.B", "Mathlib");
  assert.equal(r.status, 0, r.stderr);
  for (const [f, text] of Object.entries(before)) assert.equal(read(t, f), text, `${f}, byte for byte`);
  assert.deepEqual(listed(t, "rest"), ["Mathlib", "Mathlib.D", "Mathlib.OldC", "Mathlib.OldD", "Mathlib.Sub.C"]);
  assert.deepEqual(JSON.parse(read(t, "rest-selection.json")).deprecatedShims, ["Mathlib.OldD"]);
  assert.ok(has(t, "rest-tree/Mathlib.olean") && has(t, "rest-tree/Mathlib/Sub/C.olean") && has(t, "rest-tree/Mathlib/OldD.ir"),
    "the rest tree: the umbrella, a nested module and the shim, every facet");
  assert.ok(!has(t, "shims-skipped.txt"), "none skipped: the earlier run's list is removed");
  assert.match(r.stdout, /^rest root Mathlib: each of the 8 modules under \S+\/Mathlib\/ is in a tier$/m);
  const shims = run(t, "shims", "Mathlib.A", "Mathlib.B", "Mathlib");
  assert.equal(shims.status, 0, shims.stderr);
  assert.deepEqual(shims.stdout.split("\n").filter(Boolean), ["essential Mathlib.Old", "extra Mathlib.OldB", "rest Mathlib.OldD"]);
  // each shim counted once: Old and OldB are in the whole closure too, but counted in their tiers
  assert.match(shims.stderr, /^# shims: 4 found; 1 -> essential, 1 -> extra, 1 -> rest, 1 already in a closure, 0 skipped \(target outside\)$/m);

  // without the rest roots again: the rest tree and its lists go, so nothing packs them as this run's
  r = run(t, "select", "Mathlib.A", "Mathlib.B");
  assert.equal(r.status, 0, r.stderr);
  for (const f of ["rest-tree", "rest-modules.txt", "rest-selection.json"]) assert.ok(!has(t, f), `${f} removed`);
  for (const [f, text] of Object.entries(before)) assert.equal(read(t, f), text, `${f}, byte for byte`);
  assert.ok(has(t, "shims-skipped.txt"));

  // and without the extra roots (mathlib-tree.sh's MATHLIB_EXTRA_ROOTS=): the extra tree and its lists go too
  r = run(t, "select", "Mathlib.A");
  assert.equal(r.status, 0, r.stderr);
  for (const f of ["extra-tree", "extra-modules.txt", "extra-selection.json"]) assert.ok(!has(t, f), `${f} removed`);
  for (const f of ["essential-modules.txt", "essential-selection.json"]) assert.equal(read(t, f), before[f], `${f}, byte for byte`);
});

test("mathlib-select: rest is disjoint from essential and extra; `lists` writes the lists and no tree", { skip: noPython }, () => {
  const t = wholeMathlib();
  const r = run(t, "lists", "Mathlib.A", "Mathlib.B", "Mathlib");
  assert.equal(r.status, 0, r.stderr);
  const all = ["essential", "extra", "rest"].flatMap((n) => listed(t, n));
  assert.equal(new Set(all).size, all.length, `a module in two tiers: ${all.join(" ")}`);
  assert.deepEqual(all.sort(), ["Mathlib", "Mathlib.OldD", ...Object.keys(UMBRELLA_FILES)].sort(), "every module under Mathlib/ and the umbrella, Init aside");
  assert.equal(JSON.parse(read(t, "rest-selection.json")).files, null);
  assert.deepEqual(fs.readdirSync(t.out).filter((f) => f.endsWith("-tree")), [], "lists mode stages no tree");
  assert.match(r.stdout, /^rest: 5 modules \(1 deprecated-module shims\) \[lists only\]$/m);
  // an unknown mode is refused, never taken for `select` (which links the build's oleans)
  const bad = run(t, "list", "Mathlib.A", "Mathlib.B", "Mathlib");
  assert.equal(bad.status, 1);
  assert.match(bad.stderr, /^usage: mathlib-select\.py shims\|select\|lists /m);
});

test("mathlib-select: a stale umbrella (a module under Mathlib/ in no tier) is refused before anything is written", { skip: noPython }, () => {
  // a file Mathlib.lean does not import (mk_all not re-run), in a subdirectory: the walk must recurse
  const t = wholeMathlib({ "Mathlib.Sub.E": "module\n" });
  const r = run(t, "select", "Mathlib.A", "Mathlib.B", "Mathlib");
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stderr, /^mathlib-select: not in any tier: 1 of the 9 modules under Mathlib\/ \(is Mathlib\.lean stale\?\), e\.g\. \['Mathlib\.Sub\.E'\]$/m);
  assert.deepEqual(fs.readdirSync(t.out), [], "no tree and no list");
  // without the rest roots the same checkout selects as before: only "all of Mathlib" needs every file
  const ok = run(t, "select", "Mathlib.A", "Mathlib.B");
  assert.equal(ok.status, 0, ok.stderr);
  assert.deepEqual(listed(t, "essential"), ["Mathlib.A", "Mathlib.Old"]);
});
