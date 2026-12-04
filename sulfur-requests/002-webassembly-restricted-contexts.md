# 002: In-process WebAssembly contexts under a restricted execution policy

Requested by: Blue Lava Core scripting (`bluelava.core.scripting_runtime`).
Owner: Sulfur Embed (`src/embed/embed.c`, `src/embed/webassembly.c`).

## Problem

A game designer choosing `SULFUR_EXECUTION_RESTRICTED` for game scripts cannot use
WebAssembly in-process, although WebAssembly is the language best suited to restricted code:

1. A restricted policy with `unrestricted_module_imports = false` makes the module policy
   active. The WebAssembly adapter does not advertise `SULFUR_EMBED_MODULE_POLICY`, so
   `sulfur_embed_context_create` returns `SULFUR_STATUS_UNSUPPORTED` ("Adapter lacks a required
   execution policy capability"). Observed with SDK 0.26.1202 from Blue Lava's
   `bluelava_scripting_runtime_test` setup.
2. With imports left unrestricted, in the current Sulfur source `sulfur_embed_webassembly_register_import` finds its state
   through `sulfur_embed_native`, which returns `NULL` unless the policy mode is
   `SULFUR_EXECUTION_TRUSTED`, so every import registration fails with
   `SULFUR_STATUS_INVALID_ARGUMENT`.

## Proposal

- Treat WebAssembly import resolution as the adapter's module policy (imports are already
  checked against `SULFUR_EXECUTION_BINDING` grants) and advertise `SULFUR_EMBED_MODULE_POLICY`.
- Reach the adapter state in `register_import`, `read_memory` and `write_memory` through the
  internal context rather than the public, trust-gated `sulfur_embed_native`.

## Blue Lava impact

None in code: `ScriptingConfig.mode = restricted` already produces a restricted Sulfur policy.
`docs/scripting.md` currently states that WebAssembly requires trusted mode in-process.
