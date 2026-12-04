# 003: Execution-policy grants for a binding namespace

Requested by: Blue Lava Core scripting (`buildScriptExecutionPolicy`).
Owner: Sulfur execution policy (`<sulfur/execution_policy.h>`, `src/sandbox/policy.c`).

## Problem

`SULFUR_EXECUTION_BINDING` grants match one qualified binding name exactly, and
`sulfur_execution_policy_validate` rejects `descendants` for non-file access. Granting an API
surface therefore requires one grant per function, and Blue Lava expands each enabled surface
into its function list. The policy cannot express "all current and future functions of
`bluelava.entity`", so a policy stored with a game must be regenerated whenever the engine adds
a function.

## Proposal

Allow `descendants = true` on `SULFUR_EXECUTION_BINDING` (and `SULFUR_EXECUTION_MODULE`) grants,
matching names that continue with `.` after the granted prefix, mirroring the `/` rule for file
grants. `sulfur_execution_policy_allows`, `sulfur_embed_register_bindings`, the WebAssembly import
check and the sandbox broker would all honour it through the existing function.

## Blue Lava impact

Blue Lava would name surfaces as binding spaces (`bluelava.entity`, …) and emit one descendant
grant per enabled surface. That renames the bindings scripts see, so it would be a deliberate,
versioned API change on the Blue Lava side.
