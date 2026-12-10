# 005. Caller-chosen node budget for Sulfur Embed portable value encoding

## Status

- **Requested.** Blue Lava works around the limit by splitting replication messages.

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
