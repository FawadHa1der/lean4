#!/usr/bin/env python3
"""Select the olean trees the apps pack, from a finished Mathlib Lake build.

  mathlib-select.py shims  <mathlib4> <core lib> <core src> <out> "<roots>" "<extra roots>" ["<rest roots>"]
      print `<tier> <Module>` for every deprecated_module shim worth shipping
  mathlib-select.py select <mathlib4> <core lib> <core src> <out> "<roots>" "<extra roots>" ["<rest roots>"]
      stage <out>/essential-tree (and <out>/extra-tree, <out>/rest-tree) + the module lists
  mathlib-select.py lists  <the same arguments>
      the selection only: print the counts and write <out>/<tier>-modules.txt and
      <tier>-selection.json ("files": null); no tree, nothing linked, no olean read

essential = import closure of the roots, minus Init and Init.* (the lean-core
pack). extra = closure of the extra roots minus essential: a second, additive
tree for consumers that want it (the games), never paid for by the others.
rest = closure of the rest roots (the "Mathlib" umbrella: every Mathlib module)
minus essential, extra and their shims: a third, additive tree; lean-core +
essential + extra + rest is the whole library. essential and extra, shims
included, are computed exactly as without rest roots: a rest root never moves a
module or a shim between them (Phase 0, which took "Mathlib" as an extra root,
moved 95 essential shims to extra, because Mathlib.lean imports every shim).
With rest roots, every .lean file under a rest root's directory (Mathlib/ for
"Mathlib") must be in a tier: Mathlib.lean is mk_all's list of the files, and a
stale one would leave modules out of "all of Mathlib" without a word.
The tiers are disjoint (checked: pack-set.mjs refuses a module two packs share).
A tier the run does not select leaves no output of an earlier run behind
(mathlib-tree.sh checks, and pack-set.mjs packs, every <tier>-tree it finds).

Shims. When Mathlib moves a module it leaves the old name behind as a
`deprecated_module` file that only imports the new one (148 of them at
v4.34.0, e.g. Mathlib.Data.Real.Basic -> Mathlib.Basic.Real.Basic). NOTHING
imports a shim, so an import closure never contains one — and every user file,
doc snippet and game level written against the old names would be refused,
while stock Lean merely warns. A shim is added to a tier iff everything it
imports is already inside that tier (so it pulls in nothing new and costs a
few hundred bytes); shims whose target lies outside are reported and skipped.
Only shims get this treatment: "any module whose imports are covered" would
quietly grow the pack by whatever happens to be built. (Mathlib.lean imports
every Mathlib file, shims included, so with the rest roots every Mathlib shim is
shipped: in essential or extra by the rule above, else in rest by its closure.)
"""
import json
import os
import shutil
import sys

# a mistyped mode would otherwise stage trees (hard links into the build)
if len(sys.argv) not in (8, 9) or sys.argv[1] not in ("shims", "select", "lists"):
    sys.exit('usage: mathlib-select.py shims|select|lists <mathlib4> <core lib> <core src> <out> "<roots>" "<extra roots>" ["<rest roots>"]')
mode, ml, corelib, coresrc, out = sys.argv[1:6]
roots, extra_roots = sys.argv[6].split(), sys.argv[7].split()
rest_roots = sys.argv[8].split() if len(sys.argv) > 8 else []
FACETS = (".olean", ".olean.server", ".olean.private", ".ir", ".ir.sig")

# (source root, olean root) per origin, in lookup order
origins = [(ml, os.path.join(ml, ".lake/build/lib/lean"))]
pk = os.path.join(ml, ".lake/packages")
for d in sorted(os.listdir(pk)):
    origins.append((os.path.join(pk, d), os.path.join(pk, d, ".lake/build/lib/lean")))
origins += [(coresrc, corelib), (os.path.join(coresrc, "lake"), corelib)]


def rel_of(mod):
    return mod.replace("«", "").replace("»", "").replace(".", "/")


def source_of(mod):
    for src, ol in origins:
        p = os.path.join(src, rel_of(mod) + ".lean")
        if os.path.exists(p):
            return p, ol
    return None, None


def tokens(text):
    """The whitespace-separated words of `text` outside comments, lazily: a
    caller that stops at the end of the header never scans the body.
    Lean block comments NEST (a module doc may quote a whole `/- … -/` header,
    "import statements*" included), so a flag is not enough: count depth.
    Removing a comment joins the text on either side, as it always did here."""
    i, depth, n, word = 0, 0, len(text), []
    while i < n:
        two = text[i:i + 2]
        if two == "/-":
            depth += 1; i += 2
        elif two == "-/" and depth:
            depth -= 1; i += 2
        elif depth:
            i += 1
        elif two == "--":
            j = text.find("\n", i); i = n if j < 0 else j
        elif text[i].isspace():
            if word:
                yield "".join(word); word = []
            i += 1
        else:
            word.append(text[i]); i += 1
    if word:
        yield "".join(word)


def parse_header(text):
    """([imports], prelude?, deprecated_module?) — header grammar:
    [module] [prelude] ([public|private] [meta] import [all] Name)*"""
    toks = tokens(text)
    t, mods, prelude = next(toks, None), [], False
    while t is not None:
        if t == "module":
            t = next(toks, None)
        elif t == "prelude":
            prelude = True; t = next(toks, None)
        elif t in ("public", "private", "meta"):
            t = next(toks, None)
        elif t == "import":
            t = next(toks, None)
            if t == "all":
                t = next(toks, None)
            if t is not None:
                mods.append(t); t = next(toks, None)
        else:
            break
    return mods, prelude, t == "deprecated_module"


def read_source(path):
    # The whole file: a header has no size limit (Mathlib.lean's runs to about
    # 476 KB, Mathlib/Tactic.lean's to about 19.5 KB). A fixed-size read cut a
    # module name in two, or silently dropped every import past the cut.
    with open(path, encoding="utf-8", errors="replace") as fh:
        return fh.read()


def header(path):
    return parse_header(read_source(path))


def closure(start):
    seen, todo, missing = {}, list(start) + ["Init"], []
    while todo:
        m = todo.pop()
        if m in seen:
            continue
        src, ol = source_of(m)
        if src is None:
            missing.append(m); seen[m] = None; continue
        seen[m] = ol
        imps, prelude, _ = header(src)
        if not prelude:
            imps.append("Init")
        todo += imps
    if missing:
        sys.exit(f"mathlib-select: no source for {len(missing)} imported modules, e.g. {missing[:5]}")
    return seen


def core(m):
    return m == "Init" or m.startswith("Init.")


def all_shims():
    """{shim module: ([imports], olean root)} over Mathlib and its Lake packages."""
    found = {}
    for src, ol in origins[:-2]:
        for r, dirs, files in os.walk(src):
            dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("test", "tests", "MathlibTest", "Archive", "Counterexamples", "scripts", "docs")]
            for f in files:
                if not f.endswith(".lean"):
                    continue
                p = os.path.join(r, f)
                text = read_source(p)
                if "deprecated_module" not in text:
                    continue
                imps, _, dep = parse_header(text)
                if dep:
                    mod = os.path.relpath(p, src)[:-5].replace("/", ".")
                    if source_of(mod)[0] == p:        # not shadowed by an earlier origin
                        found[mod] = (imps, ol)
    return found


ess = closure(roots)
wide = closure(roots + extra_roots) if extra_roots else ess
# the whole library: only with rest roots; essential and extra below never look at it
full = closure(roots + extra_roots + rest_roots) if rest_roots else wide
shims = all_shims()
tier = {}       # shim -> "essential" | "extra" | "rest"
skipped = []
# shims may chain (old -> older): iterate to a fixed point. essential and extra first, exactly as
# without rest roots, so their lists (and packs) do not depend on whether rest is selected.
changed = True
while changed:
    changed = False
    for s, (imps, _) in shims.items():
        if s in tier or s in ess or s in wide:
            continue
        def inside(scope):
            return all(i in scope or core(i) or tier.get(i) == "essential" or (scope is wide and i in tier) for i in imps)
        if inside(ess):
            tier[s] = "essential"; changed = True
        elif extra_roots and inside(wide):
            tier[s] = "extra"; changed = True
# then rest: a shim outside the whole closure whose imports all lie inside it (none at v4.36: Mathlib.lean
# imports every Mathlib shim, so they are rest's by closure)
changed = bool(rest_roots)
while changed:
    changed = False
    for s, (imps, _) in shims.items():
        if s in tier or s in full:
            continue
        if all(i in full or core(i) or i in tier for i in imps):
            tier[s] = "rest"; changed = True
skipped = sorted(s for s in shims if s not in tier and s not in full)

if mode == "shims":
    for s in sorted(tier):
        print(tier[s], s)
    # five disjoint counts that add up to the shims found: with rest roots the whole closure also holds
    # the shims essential and extra took (Mathlib.lean imports them), counted there and only there
    print(f"# shims: {len(shims)} found; {sum(1 for t in tier.values() if t == 'essential')} -> essential, "
          f"{sum(1 for t in tier.values() if t == 'extra')} -> extra, "
          f"{sum(1 for t in tier.values() if t == 'rest')} -> rest, "
          f"{len([s for s in shims if s in full and s not in tier])} already in a closure, {len(skipped)} skipped (target outside)", file=sys.stderr)
    sys.exit(0)

e_shims = sorted(s for s, t in tier.items() if t == "essential")
x_shims = sorted(s for s, t in tier.items() if t == "extra")
r_shims = sorted(s for s, t in tier.items() if t == "rest")
selection = {"essential": (sorted([m for m in ess if not core(m)] + e_shims), roots, e_shims)}
if extra_roots:
    selection["extra"] = (sorted([m for m in wide if not core(m) and m not in ess] + x_shims), extra_roots, x_shims)
if rest_roots:
    # the whole closure minus essential, extra and every shim they took
    selection["rest"] = (sorted([m for m in full if not core(m) and m not in wide and m not in tier] + r_shims), rest_roots, r_shims)
# disjoint by construction; checked, since the packs must be
tier_of = {}
for name, (mods, _, _) in selection.items():
    for m in mods:
        if m in tier_of:
            sys.exit(f"mathlib-select: {m} is in both {tier_of[m]} and {name}")
        tier_of[m] = name
# "all the modules": every source file under each rest root's directory is in a tier (Mathlib.lean is
# mk_all's list of every Mathlib file; a stale umbrella would leave some out). Before anything is written.
for r in rest_roots:
    src, _ = source_of(r)                 # closure() refused a root without a source
    base = src[:-len(".lean")]            # <origin>/Mathlib.lean -> <origin>/Mathlib/
    if not os.path.isdir(base):
        continue
    origin = src[:-len(rel_of(r) + ".lean")]
    files, lost = 0, []
    for d, _, names in os.walk(base):
        for f in names:
            if f.endswith(".lean"):
                files += 1
                m = os.path.relpath(os.path.join(d, f), origin)[:-len(".lean")].replace(os.sep, ".")
                if m not in tier_of:
                    lost.append(m)
    if lost:
        sys.exit(f"mathlib-select: not in any tier: {len(lost)} of the {files} modules under {r}/ (is {r}.lean stale?), e.g. {sorted(lost)[:5]}")
    print(f"rest root {r}: each of the {files} modules under {base}/ is in a tier")


def stage(name, selected, where, roots_used, shim_list):
    tree = os.path.join(out, name + "-tree")
    shutil.rmtree(tree, ignore_errors=True)
    files, lacking = 0, []
    for m in selected:
        rel = rel_of(m)
        if not os.path.exists(os.path.join(where[m], rel + ".olean")):
            lacking.append(m); continue
        for f in FACETS:
            p = os.path.join(where[m], rel + f)
            if os.path.exists(p):
                d = os.path.join(tree, rel + f); os.makedirs(os.path.dirname(d), exist_ok=True)
                try:
                    os.link(p, d)
                except OSError:
                    shutil.copy2(p, d)
                files += 1
    if lacking:
        sys.exit(f"mathlib-select: {len(lacking)} selected {name} modules were not built, e.g. {lacking[:5]}")
    print(f"{name}: {len(selected)} modules ({len(shim_list)} deprecated-module shims), {files} files -> {tree}")
    write_lists(name, selected, roots_used, shim_list, files)


def write_lists(name, selected, roots_used, shim_list, files):
    open(os.path.join(out, name + "-modules.txt"), "w").write("\n".join(selected) + "\n")
    by = {}
    for m in selected:
        by[m.split(".")[0]] = by.get(m.split(".")[0], 0) + 1
    json.dump({"roots": roots_used, "modules": len(selected), "files": files, "byTopLevel": by,
               "deprecatedShims": shim_list}, open(os.path.join(out, name + "-selection.json"), "w"), indent=1)
    print("  " + ", ".join(f"{k} {v}" for k, v in sorted(by.items(), key=lambda kv: -kv[1])[:12]))


os.makedirs(out, exist_ok=True)
# what an earlier run wrote for a tier this run does not select (its tree only in select mode): left
# there, a tree would be checked and packed as if this run had cut it
for name in ("extra", "rest"):
    if name not in selection:
        for p in [name + "-modules.txt", name + "-selection.json"] + ([name + "-tree"] if mode == "select" else []):
            p = os.path.join(out, p)
            if os.path.isdir(p) and not os.path.islink(p):
                shutil.rmtree(p)
            elif os.path.lexists(p):
                os.remove(p)
            else:
                continue
            print(f"{name}: not selected; removed {p}, an earlier run's")
where = dict(full)
for s, (_, ol) in shims.items():
    where.setdefault(s, ol)
for name, (mods, used, sh) in selection.items():
    if mode == "lists":
        print(f"{name}: {len(mods)} modules ({len(sh)} deprecated-module shims) [lists only]")
        write_lists(name, mods, used, sh, None)
    else:
        stage(name, mods, where, used, sh)
skipped_file = os.path.join(out, "shims-skipped.txt")
if skipped:
    open(skipped_file, "w").write("\n".join(skipped) + "\n")
    print(f"shims skipped (their target is outside every closure): {len(skipped)} — {skipped_file}")
elif os.path.lexists(skipped_file):
    os.remove(skipped_file)                 # an earlier run's: this one skipped none
