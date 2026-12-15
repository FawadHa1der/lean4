-- Parser stack guard: 250 unbalanced '(' must trip the Wasm parser stack guard cleanly
-- at Chrome's 0.68 MiB stack without overflowing the engine stack or crashing the thread.
example : Nat := (((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((0
