# Sulfur request 009: Ed25519 verification and SHA-256 hashing without the compute library

## Requested by

Blue Lava, for verifying official expansions (ARCHITECTURE.md AD-22).

## Need

The project owner decided that an official expansion is trusted only after verification:

- The expansion carries a manifest listing the SHA-256 digest of each of its resources.
- An Ed25519 signature covers the manifest's canonical bytes.
- The public key is embedded in the Player and installer.
- An expansion is untrusted whenever verification is unavailable or fails.

Blue Lava defines the manifest format and the policy (`bluelava.core.content_verification`). It must not implement cryptographic primitives itself. The acquired Sulfur SDK has two gaps:

1. **No Ed25519 verification.** No Sulfur header or library exports Ed25519.
2. **SHA-256 needs the compute library.** `sulfur_sha256_single` is declared in `<sulfur/math/hash.h>`, but it is exported only by `libsulfur-compute`. The headless Player and the dedicated server must not load Sulfur's compute library, so they cannot hash expansion content today.

Until both are available, Blue Lava's verification fails closed and every expansion stays untrusted.

## Proposed capability

Export these from a library the headless Player already loads, such as `libsulfur-core` or `libsulfur-math`, with no GPU or compute dependency:

```c
/* Returns SULFUR_STATUS_SUCCESS when the signature is valid, and a failure status otherwise.
 * Constant-time with respect to secret data; verification uses no secret data. */
sulfur_status sulfur_ed25519_verify(const uint8_t public_key[32], const void *message,
    uint64_t message_length, const uint8_t signature[64]);

sulfur_status sulfur_sha256_single(const void *data, uint64_t length, sulfur_sha256_digest *out);

/* Streaming form, so large resources can be hashed without holding them in memory at once. */
typedef struct sulfur_sha256_state sulfur_sha256_state;
sulfur_status sulfur_sha256_create(sulfur_sha256_state **state);
sulfur_status sulfur_sha256_update(sulfur_sha256_state *state, const void *data, uint64_t length);
sulfur_status sulfur_sha256_finish(sulfur_sha256_state *state, sulfur_sha256_digest *out);
void sulfur_sha256_destroy(sulfur_sha256_state *state);
```

Ed25519 verification should follow RFC 8032 and reject non-canonical encodings. Test vectors from RFC 8032 section 7.1 would make the contract checkable.

Signing is not required at run time. Blue Lava's builder could later use a signing function to produce expansion signatures, but the private key stays outside distributed software, and signing may remain an offline tool.

## Ownership

The cryptographic primitives stay in Sulfur. Blue Lava owns the manifest format, the embedded public key and the trust policy. Blue Lava makes no change to Sulfur for this.
