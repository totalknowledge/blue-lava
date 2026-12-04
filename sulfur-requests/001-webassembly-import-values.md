# 001: WebAssembly imports carrying strings, bytes, booleans and callbacks

Requested by: Blue Lava Core scripting (`bluelava.core.scripting`, `docs/scripting.md`).
Owner: Sulfur Embed (`<sulfur/embed/webassembly.h>`, `src/embed/webassembly.c`).

## Problem

`sulfur_embed_webassembly_register_import` accepts only `i`, `I`, `f` and `F` signature codes.
The same `sulfur_embed_binding` that works unchanged in JavaScript and Python therefore cannot
be imported by WebAssembly when it takes a string, bytes or a callback. Blue Lava's
language-neutral API keeps one native implementation per function, so WebAssembly scripts,
the default language, see only the numeric subset: no `domain_find`, no component access by
type identifier, no `system_register` and no `event_on`.

Booleans are also rejected: `put_operand` converts results with `sulfur_embed_value_to_i64`,
which returns `SULFUR_STATUS_UNSUPPORTED` for `SULFUR_EMBED_BOOL`, so a binding returning a
boolean traps under an `i` result. Blue Lava returns `1`/`0` integers for predicates to work
around this.

## Proposal

1. Signature code for a UTF-8 string argument passed as `(i32 pointer, i32 length)` in the
   instance's linear memory. Sulfur bounds-checks the range and hands the native function a
   borrowed `SULFUR_EMBED_STRING` valid for the call. A matching code for bytes
   (`SULFUR_EMBED_BYTES`).
2. Convert `SULFUR_EMBED_BOOL` to `0`/`1` for `i`/`I` operands, for both arguments and results.
3. A way to pass a callback: a signature code taking an exported function name as a string,
   or a table index for a `funcref`, delivered as a value that `sulfur_embed_execute` with
   `SULFUR_EMBED_CALL` and the `<sulfur/embed/runtime.h>` registrations accept.
4. Optionally, string and bytes results written into a guest-provided buffer
   `(pointer, capacity) -> length`.

## Blue Lava impact

Blue Lava adds signatures to the functions in `ScriptApi.functions()` and
`ScriptRuntime.functions()` that currently have none; no marshalling moves into Blue Lava.
