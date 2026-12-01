/-!
The gate's heap-ceiling probe (kernel patch 0049, PATCHES.md): the W1 heavy pass's M1 program,
its lines renamed `[thread-cap]`.
`lean --run thread-cap.lean [n=48] [gapMs=20] [holdMs=6000]` starts `n` dedicated tasks, one every
`gapMs` ms; each holds its own pthread (an 8 MiB thread block on wasm) for `holdMs` ms. With the
heap capped close to the start-up size (thread-cap.preload.mjs), the later thread creations meet
the cap. thread-cap.preload.mjs reads the `spawned` and `done` lines.
-/

def argNat (args : List String) (i dflt : Nat) : Nat :=
  ((args[i]?).bind String.toNat?).getD dflt

def main (args : List String) : IO UInt32 := do
  let n := argNat args 0 48
  let gapMs := argNat args 1 20
  let holdMs := argNat args 2 6000
  -- warm the natives the loop uses (task creation, wait, sleep, printing) before the heap is near the cap
  let w ← IO.asTask (prio := .dedicated) (IO.sleep 1)
  let _ ← IO.wait w
  IO.eprintln s!"[thread-cap] start n={n} gap={gapMs} hold={holdMs}"
  let mut ts : Array (Task (Except IO.Error Unit)) := #[]
  for i in [0:n] do
    ts := ts.push (← IO.asTask (prio := .dedicated) (IO.sleep holdMs.toUInt32))
    IO.eprintln s!"[thread-cap] spawned {i+1}"
    IO.sleep gapMs.toUInt32
  let mut errs := 0
  for t in ts do
    match ← IO.wait t with
    | .ok _ => pure ()
    | .error e =>
      errs := errs + 1
      IO.eprintln s!"[thread-cap] task error: {e}"
  IO.eprintln s!"[thread-cap] done errors={errs}"
  return 0
