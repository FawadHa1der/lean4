import Mathlib
-- The whole-Mathlib cell [WM] (gate block 7): `import Mathlib` from --mathlib-lib, run only when that
-- tree holds the umbrella (lean-core + mathlib-essential + mathlib-game-extra + mathlib-rest, slim).
-- Elaborated only: the gate never saves a whole-Mathlib snapshot (its region is over 2^31 bytes; K8
-- row 17 is deferred). Its facts are read as R10's are (gate.mjs r10FactsOf): the PARITY line below,
-- and the lines marked at their end.
open Lean Elab Command in
#eval show CommandElabM Unit from do
  let env ← getEnv
  logInfo m!"PARITY isModule={env.header.isModule} modules={env.header.moduleNames.size}"
example (a b : ℝ) : a + b = b + a := add_comm a b  -- R10:mathlibUse
#check Nat  -- R10:reached
