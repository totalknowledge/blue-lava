// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.content_verification;

import bluelava.sulfur.native;
import std.algorithm.sorting : sort;
import std.array : appender;
import std.digest : toHexString, LetterCase;

/// Length of an Ed25519 public key in bytes.
enum ed25519PublicKeyLength = 32;

/// Length of an Ed25519 signature in bytes.
enum ed25519SignatureLength = 64;

/// SHA-256 digest of one stored resource of a content package.
struct ContentDigest
{
    /// Resource pointer within the package, such as `@module:example.expansion`.
    string pointer;
    ubyte[32] sha256;
}

/// Manifest that lists the SHA-256 digest of every resource in a content package, such as an
/// official expansion, with an Ed25519 signature over its canonical bytes.
struct SignedContentManifest
{
    string contentIdentifier;
    ContentDigest[] digests;
    /// Ed25519 signature over `canonicalManifestBytes(this)`; empty when the package is unsigned.
    const(ubyte)[] signature;
}

enum ContentVerificationStatus
{
    verified,
    /// The package carries no signature.
    missingSignature,
    /// The signature or public key does not have the Ed25519 length.
    malformedSignature,
    /// Signature verification or hashing failed to run, so the package cannot be verified.
    verificationUnavailable,
    /// The signature does not match the manifest and public key.
    invalidSignature,
    /// A resource listed in the manifest is missing from the package.
    missingContent,
    /// A resource's SHA-256 digest differs from the manifest.
    digestMismatch,
}

/// Outcome of verifying a content package. Only `ContentVerificationStatus.verified` may mark the
/// package's content as verified first-party content.
struct ContentVerificationResult
{
    ContentVerificationStatus status = ContentVerificationStatus.verificationUnavailable;
    /// Resource pointer involved in a missing-content or digest failure.
    string pointer;
    string reason;

    bool isVerified() const
    {
        return status == ContentVerificationStatus.verified;
    }
}

/// The bytes an Ed25519 signature covers: a version line, the content identifier, then one line
/// per resource with the lowercase hexadecimal SHA-256 digest, two spaces and the pointer, sorted
/// by pointer. Every line ends with a line feed.
immutable(ubyte)[] canonicalManifestBytes(const SignedContentManifest manifest)
{
    ContentDigest[] ordered = manifest.digests.dup;
    sort!((left, right) => left.pointer < right.pointer)(ordered);
    auto text = appender!string();
    text.put("bluelava-content-manifest-v1\n");
    text.put(manifest.contentIdentifier);
    text.put("\n");
    foreach (digest; ordered)
    {
        text.put(toHexString!(LetterCase.lower)(digest.sha256)[]);
        text.put("  ");
        text.put(digest.pointer);
        text.put("\n");
    }
    return cast(immutable(ubyte)[]) text.data;
}

/// Verifies a signed content package: the Ed25519 signature over the canonical manifest with the
/// public key embedded in the Player or installer, then the SHA-256 digest of every listed
/// resource, read through `retrieve`, which returns null for a missing resource. Sulfur Math
/// verifies and hashes on the CPU, without Graphics, Compute or Vulkan. It fails closed: anything
/// short of a successful verification leaves the package untrusted.
ContentVerificationResult verifySignedContent(const SignedContentManifest manifest,
    const(ubyte)[] publicKey, scope const(ubyte)[] delegate(string pointer) retrieve)
{
    ContentVerificationResult result;
    if (manifest.signature.length == 0)
    {
        result.status = ContentVerificationStatus.missingSignature;
        result.reason = "the content '" ~ manifest.contentIdentifier ~ "' is not signed";
        return result;
    }
    if (manifest.signature.length != ed25519SignatureLength ||
        publicKey.length != ed25519PublicKeyLength)
    {
        result.status = ContentVerificationStatus.malformedSignature;
        result.reason = "the signature or public key of the content '" ~ manifest.contentIdentifier ~
            "' does not have the Ed25519 length";
        return result;
    }
    immutable(ubyte)[] canonical = canonicalManifestBytes(manifest);
    bool valid;
    if (sulfur_ed25519_verify(publicKey.ptr, manifest.signature.ptr, canonical.ptr, canonical.length, &valid) !=
        SULFUR_STATUS_SUCCESS)
    {
        result.reason = "the signature of the content '" ~ manifest.contentIdentifier ~ "' could not be verified";
        return result;
    }
    if (!valid)
    {
        result.status = ContentVerificationStatus.invalidSignature;
        result.reason = "the signature does not match the content '" ~ manifest.contentIdentifier ~ "'";
        return result;
    }
    foreach (digest; manifest.digests)
    {
        result.pointer = digest.pointer;
        const(ubyte)[] bytes = retrieve(digest.pointer);
        if (bytes is null)
        {
            result.status = ContentVerificationStatus.missingContent;
            result.reason = "the content '" ~ manifest.contentIdentifier ~ "' lacks '" ~ digest.pointer ~ "'";
            return result;
        }
        sulfur_sha256_digest computed;
        if (sulfur_sha256_single(bytes.ptr, bytes.length, &computed) != SULFUR_STATUS_SUCCESS)
        {
            result.status = ContentVerificationStatus.verificationUnavailable;
            result.reason = "'" ~ digest.pointer ~ "' could not be hashed";
            return result;
        }
        if (computed.bytes != digest.sha256)
        {
            result.status = ContentVerificationStatus.digestMismatch;
            result.reason = "'" ~ digest.pointer ~ "' differs from the signed manifest";
            return result;
        }
    }
    result.pointer = null;
    result.status = ContentVerificationStatus.verified;
    result.reason = null;
    return result;
}
