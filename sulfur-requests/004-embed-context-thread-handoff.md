# 004: Hand an idle Embed context to another thread

Requested by: Blue Lava Core scripting (`bluelava.core.scripting_runtime`, parallel script systems).
Owner: Sulfur Embed (`<sulfur/embed.h>`, `src/embed/embed.c`, the JavaScript and Python adapters).

## Problem

`sulfur_embed_context_create` records the creating thread in `context->owner`, and every
entry point except `sulfur_embed_interrupt` refuses a caller that is not that thread
(`sulfur_embed_context_is_owner`). There is no way to change the owner. A context created on
the Runtime owner thread can therefore never run on a `sulfur_scheduler_run_native` worker,
and a context cannot be created on a worker either, because the scheduler does not promise
which worker runs a given range.

Blue Lava already runs native systems of one wave in parallel on those workers. Script systems
are excluded from parallel waves only because of this restriction. JavaScript and Python
contexts are otherwise independent: each QuickJS context has its own `JSRuntime`, and each
Python context is a sub-interpreter with its own GIL (`PyInterpreterConfig_OWN_GIL`), and both
adapters already advertise `SULFUR_EMBED_CONCURRENT_CONTEXTS`.

## Proposal

1. A capability bit, `SULFUR_EMBED_TRANSFERABLE_CONTEXTS`, for adapters whose contexts may
   change thread between calls.
2. Two functions:
   - `sulfur_status sulfur_embed_context_release_thread(sulfur_embed_context *context)`: called
     by the owner. Succeeds only when the context is initialized and idle (`execution_depth`
     and `dispatch_depth` are 0) and its adapter advertises the capability. Afterwards the
     context has no owner and every owner-only call fails as it does today for a foreign
     thread.
   - `sulfur_status sulfur_embed_context_acquire_thread(sulfur_embed_context *context)`: makes
     the calling thread the owner of a released context. Returns `SULFUR_STATUS_RESOURCE_BUSY`
     when another thread owns it, so a context can never be owned by two threads.
   Release and acquire synchronize (acquire/release ordering on the owner field), so state the
   previous owner wrote is visible to the next one. Destroying still requires the owner.
3. Adapter hooks, optional in the descriptor (`struct_size` already versions it):
   `void (*thread_released)(void *state)` and `sulfur_status (*thread_acquired)(void *state)`.
   - Python: a `PyThreadState` belongs to one OS thread. On acquire, create (or reuse a cached)
     thread state for the sub-interpreter on the acquiring thread with `PyThreadState_New`, and
     swap `state->thread`; on release, detach it. The interpreter itself stays.
   - JavaScript: QuickJS records the stack top of the thread that created the runtime and
     checks recursion against it. On acquire, call `JS_UpdateStackTop` on the context's runtime.
4. Registrations made through `<sulfur/embed/runtime.h>` (events, timers, Runtime hooks, jobs)
   dispatch only on the owner, as now. While a context is released they are skipped like a
   foreign-thread dispatch; `release_thread` may alternatively refuse a context that holds
   registrations. Either rule is fine for Blue Lava, provided it is documented.

## Blue Lava impact

Core already accepts `parallel` script systems with declared read, write and exclude component
lists, gives each one its own context loaded through a Player/Server callback, and enforces the
declared access. It refuses them today because it cannot move the context to the worker. With
this request Core would require the capability bit, release each system context after loading
it, acquire it on the worker before calling the system and release it afterwards, and acquire
it on the Runtime owner thread to destroy it. The change is confined to
`contextHandoffAvailable`, `acquireScriptContext` and `ScriptSystem` in
`bluelava.core.scripting_runtime`.

WebAssembly also needs request 005, because it allows only one initialized context per
process. Java has the same one-VM limit and would need a separate request; it is not planned.
