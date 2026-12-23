// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.game_database;

import bluelava.core.configuration : ConfigurationManager;
import bluelava.core.manifest : ConfigurationLayer, ConfigurationScope, GameManifest, ManifestStatus,
    validateGameManifest;
import bluelava.core.module_descriptors : ModuleExecutionEnvironment;
import bluelava.core.persistence_model : PersistenceAccessMode;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY;
import bluelava.wardrobe.persistence_store : WardrobePersistenceStorageProvider;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.algorithm.searching : canFind;
import std.algorithm.sorting : sort;
import std.conv : to;

/// Installed game content opened read-only from one Wardrobe database, with its validated manifest.
struct GameDatabase
{
    WardrobeResourceProvider content;
    GameManifest manifest;
}

/// Opens the Wardrobe database at `target` read-only and reads its game manifest.
/// An empty `manifestIdentifier` selects the database's only manifest. On failure nothing stays open.
bool openGameDatabase(string target, string manifestIdentifier, out GameDatabase game,
    out string error)
{
    if (target.length == 0)
    {
        error = "A game database location is required.";
        return false;
    }
    WardrobeResourceProvider content = WardrobeResourceProvider.open(target,
        WARDROBE_READ_ONLY, error);
    if (content is null)
    {
        error = "Unable to open the game database '" ~ target ~ "': " ~ error;
        return false;
    }

    string identifier = manifestIdentifier;
    if (identifier.length == 0)
    {
        string[] pointers;
        if (!content.listPointers("manifest", pointers, error))
        {
            content.destroy();
            error = "Unable to list the manifests in '" ~ target ~ "': " ~ error;
            return false;
        }
        if (pointers.length != 1)
        {
            content.destroy();
            error = "The game database '" ~ target ~ "' holds " ~ pointers.length.to!string ~
                " manifests; exactly one is required unless a manifest identifier is given.";
            return false;
        }
        identifier = pointers[0];
    }

    GameManifest manifest;
    if (!content.readManifest(identifier, manifest, error))
    {
        content.destroy();
        error = "Unable to read the manifest '" ~ identifier ~ "': " ~ error;
        return false;
    }
    ManifestStatus status = validateGameManifest(manifest);
    if (status != ManifestStatus.success)
    {
        content.destroy();
        error = "The manifest '" ~ identifier ~ "' is invalid: " ~ status.to!string ~ ".";
        return false;
    }

    game.content = content;
    game.manifest = manifest;
    return true;
}

/// Applies the configuration layers stored in `store`, ordered by scope and then by source identifier.
/// A stored layer whose scope is not in `permittedScopes` is rejected rather than skipped, so a
/// database cannot supply settings it does not own.
bool applyStoredConfiguration(ConfigurationManager configuration, WardrobeResourceProvider store,
    const ConfigurationScope[] permittedScopes, ModuleExecutionEnvironment environment,
    out string error)
{
    ConfigurationLayer[] layers;
    if (!store.readAllConfigurations(layers, error))
    {
        error = "Unable to read stored configuration: " ~ error;
        return false;
    }
    layers.sort!((left, right) => left.scopeLevel != right.scopeLevel
        ? left.scopeLevel < right.scopeLevel : left.sourceIdentifier < right.sourceIdentifier);
    foreach (layer; layers)
    {
        if (!permittedScopes.canFind(layer.scopeLevel))
        {
            error = "Configuration layer '" ~ layer.sourceIdentifier ~ "' has scope " ~
                layer.scopeLevel.to!string ~ ", which this database may not supply.";
            return false;
        }
        ManifestStatus status = configuration.applyLayer(layer, environment);
        if (status != ManifestStatus.success)
        {
            error = "Configuration layer '" ~ layer.sourceIdentifier ~ "' was rejected: " ~
                status.to!string ~ ": " ~ configuration.rejectionReason() ~ ".";
            return false;
        }
    }
    return true;
}

/// Opens a Wardrobe database as a neutral PersistenceStorageProvider for Player or Server use.
bool openPersistenceDatabase(string target, PersistenceAccessMode mode,
    string destinationIdentifier, out WardrobePersistenceStorageProvider provider,
    out string error)
{
    provider = WardrobePersistenceStorageProvider.openDatabase(target, mode,
        destinationIdentifier, error);
    return provider !is null;
}
