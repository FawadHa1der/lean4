-- IR interpreter stack_space_exception catch: non-tail recursion hitting the C shadow stack limit
-- must be caught in lean_eval_const and reported as a Lean error (never an uncaught
-- WebAssembly.Exception), keeping the thread alive for subsequent commands.
def deepShadowCap : Nat → Nat
  | 0 => 0
  | n + 1 => deepShadowCap n + 1

#eval deepShadowCap 100000
#eval "DEEP EVAL CAP SURVIVED"
