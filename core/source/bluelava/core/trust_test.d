// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.trust_test;

import bluelava.core.trust;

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
