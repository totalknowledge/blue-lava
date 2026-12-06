// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.content_verification_test;

import bluelava.core.content_verification;

// The canonical manifest is sorted by pointer and independent of declaration order.
unittest
{
    ContentDigest first = ContentDigest("@module:b");
    first.sha256[0] = 0xAB;
    ContentDigest second = ContentDigest("@asset:a");
    second.sha256[31] = 0x01;
    SignedContentManifest manifest = SignedContentManifest("example.expansion", [first, second]);
    string expected = "bluelava-content-manifest-v1\nexample.expansion\n" ~
        "0000000000000000000000000000000000000000000000000000000000000001  @asset:a\n" ~
        "ab00000000000000000000000000000000000000000000000000000000000000  @module:b\n";
    assert(cast(string) canonicalManifestBytes(manifest) == expected);
    SignedContentManifest reordered = SignedContentManifest("example.expansion", [second, first]);
    assert(canonicalManifestBytes(reordered) == canonicalManifestBytes(manifest));
    assert(manifest.digests[0].pointer == "@module:b");
}

// Verification fails closed: unsigned, malformed and wrongly signed packages are left unverified.
unittest
{
    ubyte[ed25519PublicKeyLength] publicKey;
    const(ubyte)[] retrieve(string pointer) { return null; }

    SignedContentManifest unsigned = SignedContentManifest("example.expansion", [ContentDigest("@asset:a")]);
    ContentVerificationResult result = verifySignedContent(unsigned, publicKey[], &retrieve);
    assert(result.status == ContentVerificationStatus.missingSignature && !result.isVerified());

    SignedContentManifest truncated = unsigned;
    truncated.signature = new ubyte[](12);
    result = verifySignedContent(truncated, publicKey[], &retrieve);
    assert(result.status == ContentVerificationStatus.malformedSignature && !result.isVerified());
    ubyte[ed25519SignatureLength] signature;
    truncated.signature = signature[];
    result = verifySignedContent(truncated, publicKey[0 .. 8], &retrieve);
    assert(result.status == ContentVerificationStatus.malformedSignature);

    import std.conv : hexString;
    SignedContentManifest signed = unsigned;
    signed.signature = signature[];
    result = verifySignedContent(signed, cast(immutable(ubyte)[]) hexString!
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", &retrieve);
    assert(result.status == ContentVerificationStatus.invalidSignature);
    assert(!result.isVerified());
    assert(ContentVerificationResult.init.status == ContentVerificationStatus.verificationUnavailable);
}

// A package signed with the key's private half verifies once every resource matches its digest; a
// changed resource, a missing resource or a changed manifest is refused. The key is RFC 8032's
// first test key; the signature was made over the canonical manifest below.
unittest
{
    import std.conv : hexString;

    immutable ubyte[] publicKey = cast(immutable(ubyte)[]) hexString!
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";
    immutable ubyte[] signature = cast(immutable(ubyte)[]) hexString!(
        "950c106e3ba20ac054fabb2a9e090ecb028576837a7991f82e3b114361d83e5f" ~
        "89ab2c8e6874d81ea04390ba5134f469d4b2a23c19a199e5304c29e233dff50c");
    ContentDigest first = ContentDigest("@asset:a");
    first.sha256 = cast(ubyte[32]) hexString!"1974d92bd968cd5723d7eafd3c5ed66642777c6119fbf81ef42e0cb6af6bc405";
    ContentDigest second = ContentDigest("@module:b");
    second.sha256 = cast(ubyte[32]) hexString!"c93670b73c75680dac14ae7e3a6220ac32af4c41c94ed97eb116a3c3a54037ef";
    SignedContentManifest manifest = SignedContentManifest("example.expansion", [second, first], signature);

    const(ubyte)[][string] package_ = ["@asset:a": cast(const(ubyte)[]) "first resource",
        "@module:b": cast(const(ubyte)[]) "second resource bytes"];
    const(ubyte)[] retrieve(string pointer)
    {
        auto found = pointer in package_;
        return found is null ? null : *found;
    }

    ContentVerificationResult result = verifySignedContent(manifest, publicKey, &retrieve);
    assert(result.isVerified(), result.reason);

    package_["@module:b"] = cast(const(ubyte)[]) "second resource bytez";
    result = verifySignedContent(manifest, publicKey, &retrieve);
    assert(result.status == ContentVerificationStatus.digestMismatch && result.pointer == "@module:b");

    package_.remove("@module:b");
    result = verifySignedContent(manifest, publicKey, &retrieve);
    assert(result.status == ContentVerificationStatus.missingContent && result.pointer == "@module:b");

    SignedContentManifest renamed = manifest;
    renamed.contentIdentifier = "example.other";
    result = verifySignedContent(renamed, publicKey, &retrieve);
    assert(result.status == ContentVerificationStatus.invalidSignature);
}
