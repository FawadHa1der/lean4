// ../mathlib-select.py, the release's Mathlib selection, on synthetic Lake trees: a module header has
// no size limit (until 2026-11-24 the script read only the first 20,000 characters of a file, which
// cut a module name in two, or silently dropped the imports past the cut; Mathlib.lean's header is
// about 476 KB, Mathlib/Tactic.lean's about 19.5 KB). The script needs python3; its tests skip without it.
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

function run(t, mode, roots, extraRoots = "") {
  fs.mkdirSync(t.out, { recursive: true });
  return spawnSync(python, ["-I", SELECT, mode, t.ml, t.coreLib, t.coreSrc, t.out, roots, extraRoots], { encoding: "utf8" });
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
