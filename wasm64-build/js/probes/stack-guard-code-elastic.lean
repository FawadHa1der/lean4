-- PATCHES 0044 + 0051 (Elastic Stack): verifies LSP diagnostic codes at Chrome's stack
-- (LEAN4_WASM64_PTHREAD_STACK_MB=0.68):
--   metaSite:   Meta guard carries `wasm.stackExhausted`
--   kernelSite: Fin 600 `decide +kernel` proves cleanly under Elastic Stack (no error)
--   parserSite: 250 unbalanced `(` carries `wasm.stackExhausted` via Parser.Module.mkErrorMessage
--   plain:      ordinary error does not get `wasm.stackExhausted`
import Lean
open Lean Elab Command

set_option Elab.async false

def codeName : Option Lsp.DiagnosticCode → String
  | some (.string s) => s
  | some (.int i) => toString i
  | none => "none"

def printCode (site : Name) (text : FileMap) (m : Message) : IO Unit := do
  unless m.severity == .error do return
  let d ← Widget.msgToInteractiveDiagnostic text m false
  IO.println s!"LSP CODE {site} {codeName d.code?}"

def elabCaptured (cmd : Syntax) : CommandElabM MessageLog := do
  let saved := (← get).messages
  modify fun s => { s with messages := {} }
  try elabCommand cmd catch ex => logException ex
  let msgs := (← get).messages
  modify fun s => { s with messages := saved ++ msgs }
  return msgs

syntax (name := lspCode) "#lsp_code " ident command : command

@[command_elab lspCode] def elabLspCode : CommandElab := fun stx => do
  let msgs ← elabCaptured stx[2]
  let text ← getFileMap
  msgs.toList.forM (printCode stx[1].getId text ·)

#lsp_code metaSite theorem deepMeta : ∀ n : Fin 40, ∀ m : Fin 40, n * m = m * n := by decide
#lsp_code kernelSite theorem deepKernel : ∀ n : Fin 600, n + 0 = n := by decide +kernel
#lsp_code plain example : (2 : Nat) + 2 = 5 := by decide

-- Exercise Parser.parseCommand + Parser.Module.mkErrorMessage on 250 unbalanced '('
def checkParserCode : CommandElabM Unit := do
  let env ← getEnv
  let input := "def x := " ++ String.ofList (List.replicate 250 '(') ++ "0"
  let ictx := Parser.mkInputContext input "<parser-probe>"
  let pmctx : Parser.ParserModuleContext := { env := env, options := {} }
  let (_, _, msgs) := Parser.parseCommand ictx pmctx {} {}
  for m in msgs.toList do
    printCode `parserSite ictx.fileMap m

#eval show CommandElabM Unit from checkParserCode
#eval "CODES DONE"
