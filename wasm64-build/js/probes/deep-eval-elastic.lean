-- Elastic Stack (lean-emscripten Profile A): non-tail interpreted recursion at depth 8000 must
-- succeed cleanly at Chrome's 0.68 MiB Wasm engine stack.
def deepElastic : Nat → Nat
  | 0 => 0
  | n + 1 => deepElastic n + 1

#eval deepElastic 8000
