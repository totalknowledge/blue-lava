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

// Verification fails closed: unsigned, malformed and, while Ed25519 is unavailable, well-formed
// signed packages are all left unverified.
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

    SignedContentManifest signed = unsigned;
    signed.signature = signature[];
    result = verifySignedContent(signed, publicKey[], &retrieve);
    assert(result.status == ContentVerificationStatus.verificationUnavailable);
    assert(!result.isVerified());
    assert(ContentVerificationResult.init.status == ContentVerificationStatus.verificationUnavailable);
}
