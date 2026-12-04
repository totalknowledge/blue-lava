# 005: Several WebAssembly contexts per process

Requested by: Blue Lava Core scripting (`bluelava.core.scripting_runtime`, parallel script systems).
Owner: Sulfur Embed (`<sulfur/embed/webassembly.h>`, `src/embed/webassembly.c`).

## Problem

WebAssembly is Blue Lava's default script language, but a process can hold only one
initialized WebAssembly context:

1. `initialize` claims the process-wide `engine_active` flag and calls `wasm_runtime_full_init`
   with a pool carved out of that context's memory limit. A second context fails with
   `SULFUR_STATUS_RESOURCE_BUSY` ("A WebAssembly context is already initialized"), and
   `destroy` calls `wasm_runtime_destroy` for the whole process.
2. `sulfur_embed_webassembly_register_import` registers each import with
   `wasm_runtime_register_natives_raw`, which is process-global and keyed by module and name.
   The attachment carries the registering context, so a second context importing the same
   `bluelava.entity_create` would collide (`SULFUR_STATUS_RESOURCE_BUSY` today) or call into
   the wrong context.
3. The adapter advertises neither `SULFUR_EMBED_MULTIPLE_CONTEXTS` nor
   `SULFUR_EMBED_CONCURRENT_CONTEXTS`.

Blue Lava gives each parallel script system its own context so systems in one wave can run on
different scheduler workers. That is impossible for WebAssembly while only one context exists.
Re-entrancy (`SULFUR_EMBED_REENTRANT`) is not needed: each system context only runs its own
system.

## Proposal

1. Initialize the WAMR runtime once per process with a reference count (first context
   initializes, last destroys) instead of the exclusive flag. Keep the memory limit per
   context through each instance's linear memory and heap sizes (`memory_pages`, the
   instantiation heap) rather than a per-context runtime pool; if WAMR requires a single global
   allocator, use `Alloc_With_System_Allocator` and enforce the per-context limit at
   instantiation.
2. Register each distinct `(module, name, signature)` import once per process with a
   dispatcher native, and resolve the calling context per call: store the context's binding
   table on its module instance with `wasm_runtime_set_custom_data` (or on its execution
   environment with `wasm_runtime_set_user_data`) and look the binding up there. Two contexts
   may then import the same name with different native functions and users. Unregister the
   dispatcher when the last context importing it is destroyed.
3. Call `wasm_runtime_init_thread_env` on threads that run WebAssembly but were not created by
   WAMR, as WAMR requires, together with request 004's thread hand-off.
4. Advertise `SULFUR_EMBED_MULTIPLE_CONTEXTS` and `SULFUR_EMBED_CONCURRENT_CONTEXTS`, and,
   with request 004, `SULFUR_EMBED_TRANSFERABLE_CONTEXTS`.

## Blue Lava impact

None in code. Core refuses a `parallel` script system unless the adapter advertises
`SULFUR_EMBED_MULTIPLE_CONTEXTS` and `SULFUR_EMBED_CONCURRENT_CONTEXTS`, so WebAssembly systems
become eligible as soon as the adapter does. `docs/scripting.md` would drop the one-context note.
Each parallel system costs one module instance and its linear memory.
