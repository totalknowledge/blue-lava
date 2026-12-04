// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.module_discovery;

import bluelava.core.module_descriptors : ModuleDescriptor, ModuleDiscovery;
import bluelava.core.module_registry : ModuleRegistry;
import bluelava.core.native_modules : NativeLibrary;
import bluelava.core.resource : OwnedResource, ResourceId;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.wardrobe.resource : WardrobeResourceProvider;
import std.string : indexOf;

private string normalizeModulePointer(string identifier)
{
    if (identifier.length == 0)
    {
        return null;
    }
    if (identifier[0] == '@')
    {
        return identifier.indexOf(':') > 1 ? identifier : null;
    }
    return "@module:" ~ identifier;
}

/// Discovers and dynamically loads all native modules stored in a Wardrobe `module` drawer.
final class WardrobeModuleDiscovery : ModuleDiscovery
{
    private WardrobeResourceProvider provider;
    private ModuleRegistry modules;
    private TypeRegistry types;
    private string[] explicitPointers;
    private NativeLibrary[] loadedLibraries;
    private string failure;

    this(WardrobeResourceProvider wardrobeProvider, ModuleRegistry moduleRegistry,
        TypeRegistry typeRegistry = null, string[] pointers = null)
    {
        provider = wardrobeProvider;
        modules = moduleRegistry;
        types = typeRegistry;
        explicitPointers = pointers is null ? null : pointers.dup;
    }

    ModuleDescriptor[] discoverDescriptors()
    {
        ModuleDescriptor[] descriptors;
        failure = null;
        if (provider is null || modules is null)
        {
            failure = "Wardrobe module discovery has no provider or module registry";
            return descriptors;
        }

        string[] targets = explicitPointers;
        if (targets.length == 0)
        {
            string listError;
            if (!provider.listPointers("module", targets, listError))
            {
                failure = "Unable to list stored modules: " ~ listError;
                return null;
            }
        }

        foreach (ptr; targets)
        {
            ResourceId resId = ResourceId(normalizeModulePointer(ptr));
            OwnedResource owned = provider.retrieve(resId);
            scope (exit) provider.release(resId);
            if (owned.bytes.length == 0)
            {
                failure = "Stored module '" ~ resId.value ~ "' has no binary payload";
                return null;
            }
            NativeLibrary lib = new NativeLibrary();
            string loadError;
            if (!lib.loadFromBytes(owned.bytes, resId.value, loadError))
            {
                failure = "Unable to load stored module '" ~ resId.value ~ "': " ~ loadError;
                return null;
            }
            loadedLibraries ~= lib;
            descriptors ~= lib.toModuleDescriptor(modules, types, true);
        }
        return descriptors;
    }

    NativeLibrary[] libraries()
    {
        return loadedLibraries;
    }

    /// Why the last `discoverDescriptors` call returned no descriptors, or null when it succeeded.
    string error()
    {
        return failure;
    }
}
