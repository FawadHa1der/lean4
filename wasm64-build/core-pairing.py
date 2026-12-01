#!/usr/bin/env python3
"""Pairing checks of the core library (Init, Std, Lean, Lake, ...) with the runtime (PATCHES 0050).

lean.wasm runs compiled code for every core module: C that the compiler of its core generated. Every
.olean / .ir of a core module that ships beside it must be that compile's own bytes, or the IR
interpreter binds IR to compiled code it does not describe (arity, borrows), and module-system files
see another core's exports. Since 0050 the core is a stage2 core: native64's stage1 compiles it, for
the wasm build (configure-qed64.sh STAGE1_PREV_STAGE) and again for native64's stage2.

  core-pairing.py toolchain-id <stage dir>
      sha256 over the compiler's binaries (bin/lean, bin/lake, lib/lean/*.so): what compiled a core
  core-pairing.py premise --wasm <build>/build/stage1 --native <build>/native/stage2 --version <x.y.z>
                          [--stamp <file> --label <text>]
      native64.sh stage2: the two cores are one. Every facet byte for byte (headers included), the
      generated C byte for byte (lean_wasm_symtab.c aside), and every core facet's header names
      Lean <x.y.z> ('<x.y.z>-pre' is stage0's identity at v4.36.0: stage0 wrote it). --stamp writes
      '<label>-<16 hex>' (the stage2 toolchain and its core), and only when that text changes, so the
      file's mtime is when this toolchain first passed (mathlib-tree.sh: LEAN_GITHASH and freshness)
  core-pairing.py trees <tree>... --core <build>/build/stage1/lib/lean --after <stamp>
      mathlib-tree.sh, over every tree the selection wrote: a selected file whose path the core has
      must be the core's bytes; every other .olean must be newer than the stamp: nothing replayed
      from a build on another core
  core-pairing.py release --runtime <R>/build/stage1 --native <K>/native/<stage> --profiles <release>/profiles
      stage-release.sh: every core artifact of every pack manifest is the runtime build's own file
      (sha256), and native64's core facets and generated C are the runtime build's. Strict: a runtime
      whose core differs (another compiler, or changed stdlib sources) needs its own packs and native64.

Exit 0 ok; 1 a check failed (the first differences are printed); 2 usage.
"""
import argparse
import glob
import hashlib
import json
import os
import sys

FACETS = (".olean", ".olean.server", ".olean.private", ".ir", ".ir.sig")   # each one an olean-format region
WASM_ONLY_C = {"lean_wasm_symtab.c"}   # 0039's native-symbol table: compiled into the wasm link only
SHOW = 10


def files(root, exts):
    """{path relative to root: absolute path} of the files under root ending in one of exts."""
    out = {}
    for r, dirs, fs in os.walk(root):
        dirs.sort()
        for f in fs:
            if f.endswith(exts):
                p = os.path.join(r, f)
                out[os.path.relpath(p, root)] = p
    return out


_digests = {}


def sha(p):
    if p not in _digests:
        h = hashlib.sha256()
        with open(p, "rb") as fh:
            for block in iter(lambda: fh.read(1 << 20), b""):
                h.update(block)
        _digests[p] = h.hexdigest()
    return _digests[p]


def same(a, b):
    return os.path.getsize(a) == os.path.getsize(b) and sha(a) == sha(b)


def module_of(rel):
    for f in sorted(FACETS + (".c",), key=len, reverse=True):
        if rel.endswith(f):
            return rel[: -len(f)].replace(os.sep, ".")
    return rel


def header_version(p):
    """The Lean version a facet's 80-byte olean header names: [0,5) "olean", [7,40) version."""
    with open(p, "rb") as fh:
        h = fh.read(80)
    if len(h) < 80 or h[:5] != b"olean":
        return None
    return h[7:40].split(b"\0", 1)[0].decode("ascii", "replace")


def report(title, items):
    if items:
        print(f"  {title}: {len(items)}, e.g. " + ", ".join(items[:SHOW]))


def toolchain_id(stage):
    """What compiled a core: the binaries of a stage dir (bin/lean, bin/lake, lib/lean/*.so)."""
    parts = [os.path.join(stage, "bin", "lean"), os.path.join(stage, "bin", "lake")]
    parts += sorted(glob.glob(os.path.join(stage, "lib", "lean", "*.so")))
    missing = [p for p in parts[:2] if not os.path.isfile(p)]
    if missing:
        sys.exit(f"core-pairing: {', '.join(missing)} missing")
    h = hashlib.sha256()
    for p in parts:
        h.update(f"{os.path.relpath(p, stage)}\0{sha(p)}\n".encode())
    return h.hexdigest()


def compare_cores(a_lib, b_lib, a_temp, b_temp):
    """(facet differences, facets only in a, only in b, C differences, C only in one)."""
    A, B = files(a_lib, FACETS), files(b_lib, FACETS)
    bad = [k for k in sorted(set(A) & set(B)) if not same(A[k], B[k])]
    AC = {k: v for k, v in files(a_temp, (".c",)).items() if os.path.basename(k) not in WASM_ONLY_C}
    BC = {k: v for k, v in files(b_temp, (".c",)).items() if os.path.basename(k) not in WASM_ONLY_C}
    cbad = [k for k in sorted(set(AC) & set(BC)) if not same(AC[k], BC[k])]
    return A, B, bad, sorted(set(A) - set(B)), sorted(set(B) - set(A)), AC, cbad, sorted(set(AC) ^ set(BC))


def cmd_premise(a):
    W, N, bad, only_w, only_n, WC, cbad, conly = compare_cores(
        os.path.join(a.wasm, "lib", "lean"), os.path.join(a.native, "lib", "lean"),
        os.path.join(a.wasm, "lib", "temp"), os.path.join(a.native, "lib", "temp"))
    hdr = sorted(k for k in N if header_version(N[k]) != a.version)
    print(f"core facets: {len(W) - len(bad) - len(only_w)} identical, {len(bad)} differ, {len(only_w)} only in the wasm build, "
          f"{len(only_n)} only in native; generated C: {len(WC) - len(cbad)} identical, {len(cbad)} differ, {len(conly)} in one only; "
          f"olean headers not naming Lean {a.version}: {len(hdr)}")
    for t, xs in (("differ", bad), ("only in the wasm build", only_w), ("only in native", only_n),
                  ("C differs", cbad), ("C in one only", conly)):
        report(t, xs)
    report(f"header is not Lean {a.version}", [f"{k} ({header_version(N[k])})" for k in hdr])
    if not W or not WC:
        print("core-pairing: an empty core or no generated C: wrong directories?")
        return 1
    if bad or only_w or only_n or cbad or conly or hdr:
        return 1
    if a.stamp:
        h = hashlib.sha256()
        h.update(toolchain_id(a.native).encode())
        for k in sorted(N):
            h.update(f"{k}\0{sha(N[k])}\n".encode())
        text = f"{a.label}-{h.hexdigest()[:16]}"
        old = open(a.stamp, encoding="utf-8").read().strip() if os.path.exists(a.stamp) else None
        if old != text:
            with open(a.stamp + ".tmp", "w", encoding="utf-8") as fh:
                fh.write(text + "\n")
            os.replace(a.stamp + ".tmp", a.stamp)
            print(f"stamp: {text} (new)")
        else:
            print(f"stamp: {text} (unchanged; kept)")
    return 0


def cmd_trees(a):
    core = files(a.core, FACETS)
    if not core:
        print(f"core-pairing: no core facets under {a.core}")
        return 1
    after = os.stat(a.after).st_mtime_ns
    not_core, stale, n_core, n_other = [], [], 0, 0
    for t in a.trees:
        for rel, p in sorted(files(t, FACETS).items()):
            if rel in core:
                n_core += 1
                if not same(p, core[rel]):
                    not_core.append(p)
            elif rel.endswith(".olean"):
                n_other += 1
                if os.stat(p).st_mtime_ns <= after:
                    stale.append(p)
    print(f"trees: {n_core} core files, {len(not_core)} not the core's bytes; {n_other} other oleans, "
          f"{len(stale)} not newer than {a.after}")
    report("not the core's bytes", not_core)
    report("older than the stage2 toolchain (replayed from another core?)", stale)
    return 1 if (not_core or stale or n_other == 0) else 0


def cmd_release(a):
    rlib = os.path.join(a.runtime, "lib", "lean")
    R = files(rlib, FACETS)
    if not R:
        print(f"core-pairing: no core under {rlib}")
        return 1
    tops = {rel.split(os.sep)[0].split(".")[0] for rel in R}
    bad, checked = {}, 0
    manifests = sorted(glob.glob(os.path.join(a.profiles, "*.manifest.json")))
    if not manifests:
        print(f"core-pairing: no pack manifest in {a.profiles}")
        return 1
    for mf in manifests:
        pack = os.path.basename(mf)[: -len(".manifest.json")]
        with open(mf, encoding="utf-8") as fh:
            mods = json.load(fh)["content"]["modules"]
        for mod, e in mods.items():
            for facet, art in e.get("artifacts", {}).items():
                rel = art.get("filename") or (mod.replace(".", "/") + "." + facet)
                rel = rel.replace("/", os.sep)
                if rel in R:
                    checked += 1
                    if art.get("digest") != "sha256:" + sha(R[rel]):
                        bad.setdefault(mod, []).append(f"{pack}:{facet}")
                elif mod.split(".")[0] in tops:
                    bad.setdefault(mod, []).append(f"{pack}:{facet} (absent from the runtime's lib/lean)")
    # native64's core and generated C against the runtime build's (the premise, again at release time)
    _, N, nbad, only_r, only_n, _, cbad, conly = compare_cores(
        rlib, os.path.join(a.native, "lib", "lean"), os.path.join(a.runtime, "lib", "temp"), os.path.join(a.native, "lib", "temp"))
    if not N:
        print(f"core-pairing: no core under {a.native}/lib/lean")
        return 1
    for k in nbad + only_r + only_n:
        bad.setdefault(module_of(k), []).append(f"native64:{k}")
    for k in cbad + conly:
        bad.setdefault(module_of(k), []).append(f"native64 C:{k}")
    print(f"core pairing: {checked} core artifacts in {len(manifests)} pack manifests and {len(N)} native64 core facets "
          f"against {a.runtime}; modules that differ: {len(bad)}")
    report("differ", [f"{m} [{'; '.join(bad[m][:3])}]" for m in sorted(bad)])
    return 1 if bad else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    t = sub.add_parser("toolchain-id"); t.add_argument("stage")
    p = sub.add_parser("premise")
    p.add_argument("--wasm", required=True); p.add_argument("--native", required=True); p.add_argument("--version", required=True)
    p.add_argument("--stamp"); p.add_argument("--label", default="qed64-stage2")
    r = sub.add_parser("trees")
    r.add_argument("trees", nargs="+"); r.add_argument("--core", required=True); r.add_argument("--after", required=True)
    q = sub.add_parser("release")
    q.add_argument("--runtime", required=True); q.add_argument("--native", required=True); q.add_argument("--profiles", required=True)
    a = ap.parse_args()
    if a.cmd == "toolchain-id":
        print(toolchain_id(a.stage)); return 0
    return {"premise": cmd_premise, "trees": cmd_trees, "release": cmd_release}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
