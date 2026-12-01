module
import Init.Data.OfScientific
-- 0050: a `module` file sees only a core module's EXPORTED part. A core compiled by stage0 (v4.36.0's
-- a58a3fea0e has #15559 without its revert #15655) kept `pack`'s realized equations private
-- (Init.Data.Float.Model.Unpacked.Pack.Lemmas exported 4 of stock's 20 constants), and `unfold pack`
-- left the `match` unreduced. Stock, and a stage2 core, reduce it: the goal opens `(have actualMantissaBits`.
-- The kernel's repro (work/stage2-core-2026-11-30/run-stage2.sh), its nine lines unchanged.
public section
namespace Float.Model.UnpackedFloat
theorem probe (spec : Format) (s : Sign) (m : Nat) (e : Int) (h : 0 < m) : pack spec (.finite s m e h) = pack spec (.finite s m e h) := by
  unfold pack
  trace_state
  rfl
end Float.Model.UnpackedFloat
