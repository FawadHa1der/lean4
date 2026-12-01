import Lean
open Lean
-- core-exports (PATCHES 0050): one line per .olean under $LIBROOT/{Init,Std,Lean,Lake} and their
-- umbrellas: its path, the EXPORTED part's constant count, the private part's, and a digest of the sorted
-- exported names (core-exports.py turns the path into the module name). Each core is read by its own
-- `lean` (the olean flags differ: official is built with GMP). Regions are never freed: a one-off
-- reader. From work/stage2-core-2026-11-30/run-stage2.sh's compare step, unchanged.
#eval show IO Unit from do
  let some root ← IO.getEnv "LIBROOT" | throw <| IO.userError "LIBROOT unset"
  let some outPath ← IO.getEnv "OUT" | throw <| IO.userError "OUT unset"
  let mut out : Array String := #[]
  for top in ["Init", "Std", "Lean", "Lake"] do
    let mut files : Array String := #[]
    let umbrella := root ++ "/" ++ top ++ ".olean"
    if ← System.FilePath.pathExists (System.FilePath.mk umbrella) then files := files.push umbrella
    for p in ← System.FilePath.walkDir (System.FilePath.mk (root ++ "/" ++ top)) do
      if p.toString.endsWith ".olean" then files := files.push p.toString
    for f in files do
      let line ← try
          let parts ← readModuleDataParts #[System.FilePath.mk f, System.FilePath.mk (f ++ ".server"), System.FilePath.mk (f ++ ".private")]
          match parts[0]?, parts[2]? with
          | some (d0, _), some (d2, _) =>
            let names := (d0.constNames.map toString).qsort (· < ·)
            pure s!"{f}\t{d0.constNames.size}\t{d2.constNames.size}\t{hash names}"
          | _, _ => pure s!"{f}\tERR\tmissing parts"
        catch e => pure s!"{f}\tERR\t{e}"
      out := out.push line
  IO.FS.writeFile (System.FilePath.mk outPath) (String.intercalate "\n" out.toList ++ "\n")
