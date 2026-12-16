-- Profile A (Elastic Stack) kernel recursion probe: `decide +kernel` over Fin 600
-- recurses ~2x deeper than Fin 320 (exhausting Chrome's 500 KiB stack without Elastic
-- Stack) while doing O(600) linear work so an Elastic-Stack-enabled build proves it
-- cleanly in seconds instead of running 102,400 quadratic pairs.
theorem deepKernel600 : ∀ n : Fin 600, n + 0 = n := by decide +kernel
#eval "DEEP SURVIVED"
