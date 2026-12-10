# 005. Caller-chosen node budget for Sulfur Embed portable value encoding

## Status

- **Delivered.** Sulfur `07e65a5` ("Max values are configurable for embded") publishes the default limits (`SULFUR_EMBED_PORTABLE_MAX_NODES`, `_MAX_DEPTH`, `_MAX_BYTES` and `_MAX_DECODED_BYTES`) in `<sulfur/embed/value.h>`. It adds `sulfur_embed_value_limits` with a decoded-memory limit, `sulfur_embed_value_limits_default`, and `sulfur_embed_value_encode_with_limits` and `sulfur_embed_value_decode_with_limits`, and returns `SULFUR_STATUS_INVALID_RANGE` when a value exceeds a limit. Embedding contexts take limits through `sulfur_embed_config.value_limits`. The encoding is unchanged.
- Blue Lava consumes it through `bluelava.core.serialization`. Per-workload budgets (`serialization.messages|replication|scripting|data.*`) are ordinary configuration settings. The deployment limits remote input with `serialization.remote.*`. The protocol encodes and decodes with the budget of each message type's workload, and script contexts take the scripting budget. Replication no longer hard-codes 3,900 nodes: it divides messages by the replication budget, the protocol frame limit, the transport's datagram size and `replication.maxMessageBytes`.
- The workaround is removed, and the request is closed.

## Missing capability

Blue Lava's shared application protocol (`//core:bluelava_protocol`) encodes every message payload with `sulfur_embed_value_encode` and decodes it with `sulfur_embed_value_decode`. This avoids keeping a second value codec beside Sulfur Embed.

The portable encoding rejects any value with more than 4096 nodes (`MAX_VALUE_NODES` in `src/embed/value.c`). The limit is internal and not part of the public header. The failure is reported only as `SULFUR_STATUS_INVALID_ARGUMENT`, which also covers malformed values.

The limit suits values passed to untrusted script runtimes. It is far below what a protocol payload legitimately holds. A replication snapshot of one domain carries roughly 15 nodes per entity, so a domain of a few hundred entities does not fit in one value, while its encoded bytes are well under `SULFUR_EMBED_PORTABLE_MAX_BYTES`.

Blue Lava currently splits snapshots, updates and state messages to stay under 3900 nodes. That costs extra framing per message. It also hard-codes a private Sulfur constant, which breaks silently if Sulfur changes it.

## Proposed public API

- Publish the default limits:
  - `#define SULFUR_EMBED_PORTABLE_MAX_NODES 4096U`
  - `#define SULFUR_EMBED_PORTABLE_MAX_DEPTH 32U`
- Add encode and decode variants that take limits from the caller. The decoder must still enforce them, so that untrusted input cannot cause unbounded allocation:

  ```c
  typedef struct sulfur_embed_value_limits {
      size_t max_nodes;
      size_t max_depth;
      size_t max_bytes;
  } sulfur_embed_value_limits;

  sulfur_status sulfur_embed_value_encode_limited(const sulfur_embed_value *value,
      const sulfur_embed_value_limits *limits, void *data, size_t capacity, size_t *size);
  sulfur_status sulfur_embed_value_decode_limited(const void *data, size_t size,
      const sulfur_embed_value_limits *limits, sulfur_embed_value *value);
  ```

- Return a distinct status, for example `SULFUR_STATUS_INVALID_RANGE`, when a limit is exceeded, so that callers can split work instead of treating it as a malformed value.

## Ownership

This belongs to Sulfur Embed's value encoding. Blue Lava owns the protocol framing and the choice of limits per message type. It should not keep a competing codec.
