// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.trust_test;

import bluelava.core.trust;
import std.string : indexOf;

// The standard policy separates the three tiers and lets later decisions override earlier ones.
unittest
{
    ExecutionTrustPolicy policy = ExecutionTrustPolicy.standard();
    string reason;

    assert(policy.permitsNativeModule(NativeModuleCandidate(NativeModuleSource.installedGame,
        "game.wardrobe", "@module:a"), reason));
    assert(policy.permitsNativeModule(NativeModuleCandidate(NativeModuleSource.explicitArgument,
        "--module", "/a.so"), reason));
    assert(!policy.permitsNativeModule(NativeModuleCandidate(NativeModuleSource.officialExpansion,
        "expansion", "@module:b"), reason));
    assert(reason == "the official expansion 'expansion' has not passed signature or content-hash verification");
    assert(policy.permitsNativeModule(NativeModuleCandidate(NativeModuleSource.officialExpansion,
        "expansion", "@module:b", true), reason));

    NativeModuleCandidate modModule = NativeModuleCandidate(NativeModuleSource.communityModification,
        "example.mod", "@module:c");
    assert(!policy.permitsNativeModule(modModule, reason));
    assert(reason == "native modules from 'example.mod' are not authorized");
    assert(!policy.permitsModScripts("example.mod", reason));

    // Stored per-mod authorization, then a command-line denial that overrides it.
    policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.nativeModule, "example.mod", true));
    assert(policy.permitsNativeModule(modModule, reason));
    assert(!policy.permitsModScripts("example.mod", reason));
    policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.nativeModule, "example.mod", false));
    assert(!policy.permitsNativeModule(modModule, reason));
    assert(reason == "native modules from 'example.mod' are denied");

    // Embedded document scripts are enabled by default; per-origin settings beat global ones,
    // and disabling document scripts beats both.
    assert(policy.permitsDocumentScripts("@asset:scenes/a.x3d", reason));
    policy.apply(ExecutionAuthorization(TrustTier.embeddedDocument, ExecutableKind.script, everyOrigin, false));
    assert(!policy.permitsDocumentScripts("@asset:scenes/a.x3d", reason));
    policy.apply(ExecutionAuthorization(TrustTier.embeddedDocument, ExecutableKind.script,
        "@asset:scenes/a.x3d", true));
    assert(policy.permitsDocumentScripts("@asset:scenes/a.x3d", reason));
    assert(!policy.permitsDocumentScripts("@asset:scenes/b.x3d", reason));
    policy.disableDocumentScripts();
    assert(!policy.permitsDocumentScripts("@asset:scenes/a.x3d", reason));
    assert(reason == "embedded document scripts are disabled");

    // A policy that trusts nothing permits only exact authorizations.
    ExecutionTrustPolicy empty;
    NativeModuleCandidate game = NativeModuleCandidate(NativeModuleSource.installedGame, "g", "@module:a");
    assert(!empty.permitsNativeModule(game, reason));
    assert(!empty.permitsDocumentScripts("doc", reason));
    empty.authorize(game);
    assert(empty.permitsNativeModule(game, reason));
}

// Shader and compute programs run only from providers whose recorded content origin the policy
// trusts; public mods need a shader authorization of their own.
unittest
{
    auto trust = new ContentTrust();
    string reason;
    assert(!trust.permitsShaders("game", reason));
    assert(reason.indexOf("no recorded content origin") >= 0, reason);

    trust.recordProviderOrigin("game", ContentOrigin(NativeModuleSource.installedGame, "game", false));
    trust.recordProviderOrigin("expansion", ContentOrigin(NativeModuleSource.officialExpansion, "expansion", false));
    trust.recordProviderOrigin("mod", ContentOrigin(NativeModuleSource.communityModification, "example.mod", false));
    assert(trust.permitsShaders("game", reason), reason);
    assert(!trust.permitsShaders("expansion", reason));
    assert(reason.indexOf("verification") >= 0, reason);
    assert(!trust.permitsShaders("mod", reason));

    ExecutionTrustPolicy policy = ExecutionTrustPolicy.standard();
    policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.script, "example.mod", true));
    trust.setPolicy(policy);
    assert(!trust.permitsShaders("mod", reason), "a script authorization does not cover shaders");
    policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.shader, "example.mod", true));
    trust.setPolicy(policy);
    assert(trust.permitsShaders("mod", reason), reason);
    ContentOrigin origin;
    assert(trust.providerOrigin("mod", origin) && origin.origin == "example.mod");
}

unittest
{
    auto policy = ExecutionTrustPolicy.standard();
    string reason;
    assert(policy.permitsGameplayScripts(
        ContentOrigin(NativeModuleSource.installedGame, "installed", false), reason));
    assert(!policy.permitsGameplayScripts(
        ContentOrigin(NativeModuleSource.officialExpansion, "expansion", false), reason));
    assert(reason.length != 0);
    assert(policy.permitsGameplayScripts(
        ContentOrigin(NativeModuleSource.officialExpansion, "expansion", true), reason));

    auto source = ContentOrigin(NativeModuleSource.communityModification, "public.mod", false);
    assert(!policy.permitsGameplayScripts(source, reason));
    policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.script, "public.mod", true));
    assert(policy.permitsGameplayScripts(source, reason));
    policy.apply(ExecutionAuthorization(TrustTier.publicMod, ExecutableKind.script, "public.mod", false));
    assert(!policy.permitsGameplayScripts(source, reason));
}
