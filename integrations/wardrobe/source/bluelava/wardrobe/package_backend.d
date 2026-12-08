// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.package_backend;

import bluelava.core.content_package : ContentPackageBackend;
import bluelava.core.content_verification : SignedContentManifest;
import bluelava.core.manifest : ConfigurationLayer, GameManifest;
import bluelava.core.resource : OwnedResource, ResourceId, ResourceProvider;
import bluelava.wardrobe.native : WARDROBE_READ_ONLY;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.algorithm.sorting : sort;
import std.file : dirEntries, exists, isDir, isFile, SpanMode;
import std.path : baseName, buildPath;

/// Wardrobe implementation of Core's library-neutral `ContentPackageBackend`.
///
/// Discovers configurable Wardrobe database directories (never hard-coding `"wardrobe"`),
/// inspects manifests and integrity digests in read-only mode without executing any content,
/// and opens shared read-only `WardrobeResourceProvider` handles for activated packages.
final class WardrobePackageBackend : ContentPackageBackend
{
    bool locateDatabase(string packageDirectory, out string databasePath, out string databaseName)
    {
        databasePath = null;
        databaseName = null;
        if (packageDirectory.length == 0 || !exists(packageDirectory) || !isDir(packageDirectory))
        {
            return false;
        }

        // Case 1: `packageDirectory` itself is a Wardrobe database root (contains `.catalog.drw`).
        if (isWardrobeDatabaseDir(packageDirectory))
        {
            databasePath = packageDirectory;
            databaseName = baseName(packageDirectory);
            return true;
        }

        // Case 2: `packageDirectory` contains a named Wardrobe database subdirectory
        // (e.g. `content/game/my-game/`, `content/game/resources/`,
        // `content/expansion/northern-reaches/northern-reaches/`, `mod/enhanced-weather/enhanced-weather/`).
        string[] candidates;
        try
        {
            foreach (entry; dirEntries(packageDirectory, SpanMode.shallow))
            {
                if (entry.isDir)
                {
                    string name = baseName(entry.name);
                    if (name.length > 0 && name[0] != '.' && isWardrobeDatabaseDir(entry.name))
                    {
                        candidates ~= entry.name;
                    }
                }
            }
        }
        catch (Exception)
        {
            return false;
        }

        if (candidates.length == 0)
        {
            return false;
        }
        candidates.sort();
        databasePath = candidates[0];
        databaseName = baseName(candidates[0]);
        return true;
    }

    bool inspectPackage(string databasePath, out GameManifest manifest,
        out bool hasIntegrity, out SignedContentManifest integrity, out string error)
    {
        manifest = GameManifest.init;
        hasIntegrity = false;
        integrity = SignedContentManifest.init;

        WardrobeResourceProvider reader = WardrobeResourceProvider.open(databasePath,
            WARDROBE_READ_ONLY, error);
        if (reader is null)
        {
            return false;
        }
        scope (exit) reader.destroy();

        string[] manifestPointers;
        if (!reader.listPointers("manifest", manifestPointers, error))
        {
            error = "Unable to list manifest drawer: " ~ error;
            return false;
        }
        if (manifestPointers.length != 1)
        {
            error = "Package database must hold exactly one manifest record";
            return false;
        }
        if (!reader.readManifest(manifestPointers[0], manifest, error))
        {
            return false;
        }

        string integrityPtr = manifest.signatureMetadata.manifestPointer.length != 0
            ? manifest.signatureMetadata.manifestPointer : "@integrity:manifest";
        string ignoredErr;
        if (reader.readSignedContentManifest(integrity, ignoredErr, integrityPtr))
        {
            hasIntegrity = true;
        }

        error = null;
        return true;
    }

    bool openPackageProvider(string databasePath, out ResourceProvider provider, out string error)
    {
        WardrobeResourceProvider opened = WardrobeResourceProvider.open(databasePath,
            WARDROBE_READ_ONLY, error);
        if (opened is null)
        {
            provider = null;
            return false;
        }
        provider = opened;
        error = null;
        return true;
    }

    void closePackageProvider(ResourceProvider provider)
    {
        if (provider !is null)
        {
            provider.destroy();
        }
    }

    bool readPackageBytes(string databasePath, string pointer, out immutable(ubyte)[] bytes,
        out string error)
    {
        bytes = null;
        WardrobeResourceProvider reader = WardrobeResourceProvider.open(databasePath,
            WARDROBE_READ_ONLY, error);
        if (reader is null)
        {
            return false;
        }
        scope (exit) reader.destroy();

        OwnedResource res = reader.retrieve(ResourceId(pointer));
        scope (exit) reader.release(ResourceId(pointer));
        if (res.bytes !is null && res.bytes.length > 0)
        {
            bytes = res.bytes;
            error = null;
            return true;
        }
        // Fallback for empty binary resources that still exist in the drawer.
        if (reader.exists(ResourceId(pointer)))
        {
            bytes = [];
            error = null;
            return true;
        }
        error = "Resource '" ~ pointer ~ "' not found in package database";
        return false;
    }

    bool readPackageConfigurations(ResourceProvider provider, out ConfigurationLayer[] layers,
        out string error)
    {
        layers = null;
        auto wr = cast(WardrobeResourceProvider) provider;
        if (wr is null)
        {
            error = null;
            return true;
        }
        string[] ptrs;
        string listErr;
        if (!wr.listPointers("configuration", ptrs, listErr) || ptrs.length == 0)
        {
            error = null;
            return true;
        }
        return wr.readAllConfigurations(layers, error);
    }

    private static bool isWardrobeDatabaseDir(string dirPath)
    {
        string catalog = buildPath(dirPath, ".catalog.drw");
        return exists(catalog) && isFile(catalog);
    }
}
