# Portable Embed values for gameplay bindings

Blue Lava uses `sulfur_embed_register_typed_binding` for portable functions and the Sulfur
sandbox broker for process-isolated gameplay scripts.

The sandbox broker currently requires an exact argument count and kind for each argument.
The worker export protocol also requires fixed signatures. This prevents several existing
Blue Lava functions from presenting the same interface in-process and in a worker. Affected
functions include dynamic component properties, vector shader and compute parameters, and
UI calls with optional arguments. `SULFUR_EMBED_CALL` on the WebAssembly adapter accepts numeric
operands, so a WebAssembly callback cannot receive the same structured event payload that
other adapters receive.

Extend the generic typed binding and worker export APIs to describe portable structured
values and optional arguments. Let Embed report which parameter and return kinds an adapter
can marshal in both directions. Add a portable WebAssembly call convention for structured
arguments with explicit lifetime and bounds checks. Preserve the worker's policy checks and
value limits when forwarding these calls.

Provide a way to stream an artifact or source program into an Embed worker under the
same execution policy. The current one-packet request API limits these programs to
less than `SULFUR_SANDBOX_PACKET_BYTES` even when the worker has available memory. Provide
a policy-enforced artifact format for JavaScript and Python. The current workers accept
artifacts from WebAssembly and Java, and the restricted in-process JavaScript adapter
requires source to enforce module policy.

Blue Lava currently uses typed property accessors, indexed parameter setters and temporary
event handles. These cover portable gameplay operations while the common interface lacks
structured arguments, optional argument lists, and streamed program uploads. See `core/source/bluelava/core/scripting_runtime.d` and
`docs/scripting.md`.
