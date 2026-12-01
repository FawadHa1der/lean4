#!/usr/bin/env python3
"""Exported constant names of every core module, ours against the official toolchain's (PATCHES 0050).

A module-system file imports only a module's EXPORTED part, so the exported names are what such a
file can see. A core compiled by stage0 differed from stock in 454 of 2,584 modules at v4.36.0
(realized constants private-only); a stage2 core differs only where the fork patches a module.

  core-exports.py official <tag> [--toolchain <dir>] [--out <file>]
      once per import: core-exports/Dump.lean run by the official toolchain (by path: never a bare
      `lean`, which elan would resolve, or install) on its own lib/lean; writes
      core-exports/official-<tag>.tsv (commit it)
  core-exports.py normalize <raw dump> <out>
      a Dump.lean output (paths) in the reference's form (module names, sorted)
  core-exports.py compare <dump> <tag> [--allow <file>] [--repo <dir>] [--rev <commit>]
      native64.sh stage2: our core's Dump.lean output against official-<tag>.tsv. A module whose
      exported names (count, digest) differ, or that only one side has, must be in core-exports/
      allow.txt, and every entry there must still be fork-patched: its source (src/<M>.lean or
      src/lake/<M>.lean) at <commit> (default HEAD; native64.sh passes the commit whose sources
      stage2 compiled) differs from <tag>'s, changed, added or deleted. Both sides are commits read
      from <repo> (default this checkout): its working tree is never read
Exit 0 ok; 1 a difference outside the allowlist, a stale entry, or a module the dump could not read;
2 usage, unreadable input, or a git diff that failed (the tag not in the repository).
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DIR = os.path.join(HERE, "core-exports")


def read_lines(path):
    """The file's lines; one that cannot be read is input, not a difference: exit 2."""
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.readlines()
    except (OSError, UnicodeDecodeError) as e:
        print(f"core-exports: cannot read {path}: {e}", file=sys.stderr)
        sys.exit(2)


def load(path):
    """{module: (exported, private, digest)} from a raw dump (paths) or a reference (module names).
    A module Dump.lean could not read is a row ("ERR", why, "") (its line has three fields)."""
    rows = {}
    for line in read_lines(path):
        if not line.strip() or line.startswith("#"):
            continue
        f = line.rstrip("\n").split("\t")
        if len(f) >= 2 and f[1] == "ERR":
            f = [f[0], "ERR", " ".join(f[2:]), ""]
        if len(f) != 4:
            print(f"core-exports: {path}: unreadable line: {line.strip()[:120]}", file=sys.stderr)
            sys.exit(2)
        key = f[0]
        if key.endswith(".olean"):   # a raw dump: /…/lib/lean/Init/Data/Nat.olean -> Init.Data.Nat
            key = re.sub(r"^.*/lib/lean/", "", key)[: -len(".olean")].replace("/", ".")
        rows[key] = (f[1], f[2], f[3])
    return rows


def write_ref(rows, out, comment):
    with open(out, "w", encoding="utf-8") as fh:
        for c in comment:
            fh.write(f"# {c}\n")
        for m in sorted(rows):
            fh.write("\t".join((m,) + rows[m]) + "\n")


def sources_of(module):
    """The paths a core module's source can have in the repository: the library's, or Lake's."""
    rel = module.replace(".", "/") + ".lean"
    return [f"src/{rel}", f"src/lake/{rel}"]


def cmd_official(a):
    tc = a.toolchain or os.path.expanduser(f"~/.elan/toolchains/leanprover--lean4---{a.tag}")
    lean = os.path.join(tc, "bin", "lean")
    if not os.access(lean, os.X_OK):
        sys.exit(f"core-exports: {lean} missing: install the official toolchain first "
                 f"(elan toolchain install leanprover/lean4:{a.tag}; about 2.8 GB) — never run a bare `lean`")
    out = a.out or os.path.join(DIR, f"official-{a.tag}.tsv")
    with tempfile.TemporaryDirectory() as d:   # a cwd with no lean-toolchain or lakefile in reach
        raw = os.path.join(d, "official.raw.tsv")
        env = dict(os.environ, LIBROOT=os.path.join(tc, "lib", "lean"), OUT=raw)
        subprocess.run([lean, os.path.join(DIR, "Dump.lean")], cwd=d, env=env, check=True)
        version = subprocess.run([lean, "--version"], cwd=d, capture_output=True, text=True, check=True).stdout.strip()
        githash = subprocess.run([lean, "--githash"], cwd=d, capture_output=True, text=True, check=True).stdout.strip()
        rows = load(raw)
    errs = [m for m, r in rows.items() if r[0] == "ERR"]
    if errs:
        sys.exit(f"core-exports: the official dump could not read {len(errs)} modules, e.g. {errs[:5]}")
    write_ref(rows, out, [f"official {a.tag}: {version}, githash {githash}",
                          "module, exported constants, private constants, digest of the sorted exported names (Dump.lean)"])
    print(f"core-exports: {len(rows)} modules -> {out}")
    return 0


def cmd_normalize(a):
    rows = load(a.raw)
    write_ref(rows, a.out, [f"normalized from {a.raw}"])
    print(f"core-exports: {len(rows)} modules -> {a.out}")
    return 0


def cmd_compare(a):
    if a.rev.startswith("-"):
        print(f"core-exports: --rev {a.rev}: not a commit", file=sys.stderr)
        return 2
    ref = os.path.join(DIR, f"official-{a.tag}.tsv")
    ours, off = load(a.dump), load(ref)
    allow_file = a.allow or os.path.join(DIR, "allow.txt")
    allow = {}
    for line in read_lines(allow_file):
        line = line.split("#", 1)[0].strip()
        if line:
            m, _, why = line.partition(" ")
            allow[m] = why.strip()
    errs = sorted(m for m, r in ours.items() if r[0] == "ERR")
    common = sorted(set(ours) & set(off))
    differ = [m for m in common if (ours[m][0], ours[m][2]) != (off[m][0], off[m][2])]
    only_ours, only_off = sorted(set(ours) - set(off)), sorted(set(off) - set(ours))
    outside = [m for m in differ + only_ours + only_off if m not in allow]
    # an entry must still be fork-patched (its source at --rev differs from the tag's), or it goes
    repo = a.repo or os.path.dirname(HERE)
    stale = []
    for m in sorted(allow):
        srcs = sources_of(m)
        # tree to tree, never the working tree (a file a later commit removed is still the --rev's):
        # exit 1 = changed, added or deleted by the fork at --rev
        rc = subprocess.run(["git", "-C", repo, "diff", "--quiet", a.tag, a.rev, "--", *srcs]).returncode
        if rc not in (0, 1):   # never read a failed diff (the tag not fetched, no repository) as "fork-patched"
            print(f"core-exports: git diff {a.tag} {a.rev} -- {' '.join(srcs)} failed (exit {rc}): are the tag {a.tag} and {a.rev} in {repo}?", file=sys.stderr)
            return 2
        if rc == 0:
            stale.append(m)
    quiet = sorted(set(allow) - set(differ) - set(only_ours) - set(only_off))
    print(f"core exports vs official {a.tag}: {len(common)} modules in both; exported names differ in {len(differ)} "
          f"({len(differ) - len([m for m in differ if m not in allow])} allowed); only ours {len(only_ours)}, only official {len(only_off)}")
    if differ:
        print("  differ: " + ", ".join(differ[:20]) + (" …" if len(differ) > 20 else ""))
    for title, xs in (("unreadable", errs), ("OUTSIDE the allowlist", outside), ("stale allowlist entries (not fork-patched)", stale),
                      ("allowed, but identical to official (fine)", quiet)):
        if xs:
            print(f"  {title}: {len(xs)}: " + ", ".join(xs[:20]) + (" …" if len(xs) > 20 else ""))
    return 1 if (errs or outside or stale) else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    o = sub.add_parser("official"); o.add_argument("tag"); o.add_argument("--toolchain"); o.add_argument("--out")
    n = sub.add_parser("normalize"); n.add_argument("raw"); n.add_argument("out")
    c = sub.add_parser("compare"); c.add_argument("dump"); c.add_argument("tag"); c.add_argument("--allow"); c.add_argument("--repo")
    c.add_argument("--rev", default="HEAD")
    a = ap.parse_args()
    return {"official": cmd_official, "normalize": cmd_normalize, "compare": cmd_compare}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
