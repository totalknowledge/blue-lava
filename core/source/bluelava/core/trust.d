// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.trust;

import std.format : format;

/// How far code from a source is trusted. Each tier is configured independently.
enum TrustTier
{
    /// The installed game and verified official expansions: trusted by default.
    firstParty,
    /// Community modifications: untrusted until authorized per mod.
    publicMod,
    /// Scripts embedded in documents, such as ECMAScript in X3D: run only in Sulfur's sandbox,
    /// and only where enabled.
    embeddedDocument,
}

/// Kind of executable content an authorization applies to.
enum ExecutableKind
{
    nativeModule,
    script,
}

/// One authorization decision for a mod or document origin. `origin` is a mod identifier for
/// `TrustTier.publicMod` and a document origin for `TrustTier.embeddedDocument`; `"*"` applies to
/// every origin of the tier. Stored decisions come from the user's preferences database and
/// command-line decisions override them.
struct ExecutionAuthorization
{
    TrustTier tier;
    ExecutableKind kind;
    string origin;
    bool allowed;
}

/// Origin that makes an authorization apply to every origin of its tier.
enum everyOrigin = "*";

/// Where a native module candidate was found. Native code runs with the full privileges of the
/// process, so the source decides the candidate's trust tier.
enum NativeModuleSource
{
    /// Named by the user on the command line, such as with the Player's `--module`.
    explicitArgument,
    /// Stored in the installed game content the user chose to run.
    installedGame,
    /// Stored in an official expansion of the installed game.
    officialExpansion,
    /// Stored in a community modification.
    communityModification,
}

/// A native module found by discovery that has been neither authorized nor loaded.
struct NativeModuleCandidate
{
    NativeModuleSource source;
    /// The database location or directory that supplied the candidate. For
    /// `NativeModuleSource.communityModification` it is the mod identifier, which stored and
    /// command-line authorizations name.
    string origin;
    /// The resource pointer or file path that identifies the module within `origin`.
    string identifier;
    /// Whether the content holding the candidate passed signature or content-hash verification.
    /// Only verified official expansions are trusted as first-party content.
    bool integrityVerified;
}

/// A candidate that a trust policy did not permit, with the reason.
struct NativeModuleDenial
{
    NativeModuleCandidate candidate;
    string reason;
}

/// Execution trust across the three tiers. Discovery produces candidates, this policy decides,
/// and loading or execution happens only afterwards for what it permits.
///
/// The `standard` policy trusts first-party content (the installed game, and official expansions
/// whose integrity was verified) and modules the user names on the command line, refuses public
/// mods until authorized, and enables embedded document scripts, which always run sandboxed.
/// Authorizations for a specific origin take precedence over those for `everyOrigin`, and a
/// later authorization for the same tier, kind and origin replaces an earlier one, so
/// command-line decisions applied after stored ones override them. `disableDocumentScripts`
/// overrides every document script authorization.
struct ExecutionTrustPolicy
{
    private bool trustExplicitArguments;
    private bool trustInstalledGame;
    private bool trustVerifiedExpansions;
    private bool documentScriptsByDefault;
    private bool documentScriptsDisabled;
    private bool[string] decisions;
    private bool[NativeModuleCandidate] authorizedCandidates;

    /// The default policy described above.
    static ExecutionTrustPolicy standard()
    {
        ExecutionTrustPolicy policy;
        policy.trustExplicitArguments = true;
        policy.trustInstalledGame = true;
        policy.trustVerifiedExpansions = true;
        policy.documentScriptsByDefault = true;
        return policy;
    }

    /// Records a stored or command-line decision. First-party content is not configured here.
    void apply(const ExecutionAuthorization authorization)
    {
        decisions[decisionKey(authorization.tier, authorization.kind, authorization.origin)] =
            authorization.allowed;
    }

    /// Permits one native module candidate exactly, whatever its source.
    void authorize(NativeModuleCandidate candidate)
    {
        authorizedCandidates[candidate] = true;
    }

    /// Disables every embedded document script, overriding all document script authorizations.
    void disableDocumentScripts()
    {
        documentScriptsDisabled = true;
    }

    bool permitsNativeModule(const NativeModuleCandidate candidate, out string reason) const
    {
        if ((candidate in authorizedCandidates) !is null)
        {
            return true;
        }
        final switch (candidate.source)
        {
        case NativeModuleSource.explicitArgument:
            if (trustExplicitArguments)
                return true;
            reason = "native modules named on the command line are not trusted by this policy";
            return false;
        case NativeModuleSource.installedGame:
            if (trustInstalledGame)
                return true;
            reason = format("native modules from the installed game '%s' are not trusted by this policy",
                candidate.origin);
            return false;
        case NativeModuleSource.officialExpansion:
            if (trustVerifiedExpansions && candidate.integrityVerified)
                return true;
            reason = candidate.integrityVerified
                ? format("native modules from the official expansion '%s' are not trusted by this policy",
                    candidate.origin)
                : format("the official expansion '%s' has not passed signature or content-hash verification",
                    candidate.origin);
            return false;
        case NativeModuleSource.communityModification:
            return permitsTier(TrustTier.publicMod, ExecutableKind.nativeModule, candidate.origin,
                false, "native modules", reason);
        }
    }

    /// Whether scripts from the public mod `modIdentifier` may run.
    bool permitsModScripts(string modIdentifier, out string reason) const
    {
        return permitsTier(TrustTier.publicMod, ExecutableKind.script, modIdentifier, false,
            "scripts", reason);
    }

    /// Whether scripts embedded in the document from `documentOrigin` may run. Permitted scripts
    /// still run only inside Sulfur's sandbox.
    bool permitsDocumentScripts(string documentOrigin, out string reason) const
    {
        if (documentScriptsDisabled)
        {
            reason = "embedded document scripts are disabled";
            return false;
        }
        return permitsTier(TrustTier.embeddedDocument, ExecutableKind.script, documentOrigin,
            documentScriptsByDefault, "embedded scripts", reason);
    }

    private bool permitsTier(TrustTier tier, ExecutableKind kind, string origin, bool byDefault,
        string what, out string reason) const
    {
        const(bool)* decision = decisionKey(tier, kind, origin) in decisions;
        if (decision is null)
        {
            decision = decisionKey(tier, kind, everyOrigin) in decisions;
        }
        bool allowed = decision is null ? byDefault : *decision;
        if (!allowed)
        {
            reason = decision is null
                ? format("%s from '%s' are not authorized", what, origin)
                : format("%s from '%s' are denied", what, origin);
        }
        return allowed;
    }

    private static string decisionKey(TrustTier tier, ExecutableKind kind, string origin)
    {
        return format("%s\x1f%s\x1f%s", tier, kind, origin);
    }
}
