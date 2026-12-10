// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.authentication;

import bluelava.core.participant : ParticipantInfo;
import bluelava.core.types : validIdentifier;
import bluelava.sulfur.native : SULFUR_STATUS_SUCCESS, sulfur_sha256_digest, sulfur_sha256_single;

/// Credential a remote participant presents during authentication. `scheme` selects the
/// authenticator, `principal` is the identity the participant claims, and `secret` is the
/// scheme-specific proof. The registry never stores the secret.
struct ParticipantCredential
{
    string scheme;
    string principal;
    immutable(ubyte)[] secret;
}

/// Decision of an authenticator.
enum AuthenticationOutcome : uint
{
    /// The credential proves the principal. The participant joins.
    accepted = 0,
    /// The credential is refused. The participant is disconnected.
    rejected = 1,
    /// The authenticator cannot decide now, for example because its backing service is down.
    /// The participant stays `authenticating` and the caller may retry or disconnect it.
    unavailable = 2,
}

/// Result of one authentication attempt. On acceptance `principal` is the stable identity the
/// participant acts as and `permissions` are the permission identifiers it is granted, which
/// `ParticipantRegistry.permits` checks. A permission ending in `*` grants every permission with
/// that prefix.
struct AuthenticationResult
{
    AuthenticationOutcome outcome = AuthenticationOutcome.rejected;
    string principal;
    string[] permissions;
    string diagnostic;
}

/// Authentication and authorization provider for remote participants. Applications and modules
/// register providers on `ParticipantRegistry`. Server-side credentials, such as accepted tokens or
/// keys, come from deployment configuration and never from distributed game content.
interface ParticipantAuthenticator
{
    /// Stable provider identifier, such as `bluelava.authentication.token`.
    string authenticatorIdentifier() const;

    /// Credential schemes this provider decides. Each scheme has at most one provider per registry.
    const(string)[] credentialSchemes() const;

    /// Decides a credential presented by `participant`, which is `authenticating`.
    AuthenticationResult authenticate(const ParticipantInfo participant,
        const ParticipantCredential credential);
}

/// One principal accepted by `DeploymentTokenAuthenticator`: the SHA-256 digest of its token and
/// the permissions it is granted. Only the digest is configured, so the token itself is never held
/// by the server's configuration.
struct DeploymentTokenGrant
{
    string principal;
    ubyte[32] tokenDigest;
    string[] permissions;
}

/// Authenticator for the `token` credential scheme. A participant presents its principal and token;
/// the token is accepted when its SHA-256 digest, computed with Sulfur Math, equals the digest
/// configured for that principal by the deployment.
final class DeploymentTokenAuthenticator : ParticipantAuthenticator
{
    enum identifier = "bluelava.authentication.token";
    enum scheme = "token";

    private DeploymentTokenGrant[string] grants;

    /// `configuredGrants` comes from deployment configuration. Grants with an invalid principal are
    /// skipped; a later grant for the same principal replaces an earlier one.
    this(const DeploymentTokenGrant[] configuredGrants)
    {
        foreach (ref grant; configuredGrants)
        {
            if (validIdentifier(grant.principal))
            {
                grants[grant.principal] = DeploymentTokenGrant(grant.principal.idup,
                    grant.tokenDigest, grant.permissions.dup);
            }
        }
    }

    override string authenticatorIdentifier() const
    {
        return identifier;
    }

    override const(string)[] credentialSchemes() const
    {
        static immutable string[] schemes = [scheme];
        return schemes;
    }

    override AuthenticationResult authenticate(const ParticipantInfo participant,
        const ParticipantCredential credential)
    {
        AuthenticationResult result;
        const(DeploymentTokenGrant)* grant = credential.principal in grants;
        if (grant is null || credential.secret.length == 0)
        {
            result.diagnostic = "unknown principal or empty token";
            return result;
        }
        sulfur_sha256_digest digest;
        if (sulfur_sha256_single(credential.secret.ptr, credential.secret.length, &digest) !=
            SULFUR_STATUS_SUCCESS)
        {
            result.outcome = AuthenticationOutcome.unavailable;
            result.diagnostic = "token digest could not be computed";
            return result;
        }
        ubyte difference = 0;
        foreach (index; 0 .. digest.bytes.length)
        {
            difference |= cast(ubyte)(digest.bytes[index] ^ grant.tokenDigest[index]);
        }
        if (difference != 0)
        {
            result.diagnostic = "token does not match";
            return result;
        }
        result.outcome = AuthenticationOutcome.accepted;
        result.principal = grant.principal;
        result.permissions = grant.permissions.dup;
        return result;
    }
}
