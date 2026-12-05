// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.module_discovery;

import bluelava.core.module_descriptors : ModuleDescriptor, ModuleDiscovery;
import bluelava.core.module_registry : ModuleRegistry;
import bluelava.core.native_modules : NativeLibrary, NativeModuleCandidate, NativeModuleDenial,
    NativeModuleSource, ExecutionTrustPolicy;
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

/// Native modules stored in a Wardrobe `module` drawer. Discovery, authorization and loading are
/// separate steps: `discoverCandidates` only lists the stored modules, an `ExecutionTrustPolicy`
/// decides which may load, and `loadCandidate` loads one. `discoverDescriptors` runs the three
/// steps with the policy given at construction and records every candidate it did not permit.
final class WardrobeModuleDiscovery : ModuleDiscovery
{
    private WardrobeResourceProvider provider;
    private ModuleRegistry modules;
    private TypeRegistry types;
    private string[] explicitPointers;
    private NativeModuleSource moduleSource;
    private string moduleOrigin;
    private ExecutionTrustPolicy trustPolicy;
    private NativeLibrary[] loadedLibraries;
    private NativeModuleDenial[] deniedCandidates;
    private string failure;

    /// `source` and `origin` describe where `wardrobeProvider`'s content came from, such as the
    /// installed game database and its location.
    this(WardrobeResourceProvider wardrobeProvider, ModuleRegistry moduleRegistry,
        TypeRegistry typeRegistry, NativeModuleSource source, string origin,
        ExecutionTrustPolicy policy, string[] pointers = null)
    {
        provider = wardrobeProvider;
        modules = moduleRegistry;
        types = typeRegistry;
        moduleSource = source;
        moduleOrigin = origin;
        trustPolicy = policy;
        explicitPointers = pointers is null ? null : pointers.dup;
    }

    /// Lists the stored native modules, or the pointers given at construction, without loading any.
    bool discoverCandidates(out NativeModuleCandidate[] candidates, out string error)
    {
        if (provider is null)
        {
            error = "Wardrobe module discovery has no provider";
            return false;
        }
        string[] targets = explicitPointers;
        if (targets.length == 0)
        {
            string listError;
            if (!provider.listPointers("module", targets, listError))
            {
                error = "Unable to list stored modules: " ~ listError;
                return false;
            }
        }
        foreach (ptr; targets)
        {
            string pointer = normalizeModulePointer(ptr);
            if (pointer is null)
            {
                error = "Stored module pointer '" ~ ptr ~ "' is not valid";
                return false;
            }
            candidates ~= NativeModuleCandidate(moduleSource, moduleOrigin, pointer);
        }
        return true;
    }

    /// Loads one candidate that the caller has already authorized and describes it for registration.
    bool loadCandidate(const NativeModuleCandidate candidate, out ModuleDescriptor descriptor,
        out string error)
    {
        if (provider is null || modules is null)
        {
            error = "Wardrobe module discovery has no provider or module registry";
            return false;
        }
        ResourceId resId = ResourceId(candidate.identifier);
        OwnedResource owned = provider.retrieve(resId);
        scope (exit) provider.release(resId);
        if (owned.bytes.length == 0)
        {
            error = "Stored module '" ~ resId.value ~ "' has no binary payload";
            return false;
        }
        NativeLibrary lib = new NativeLibrary();
        string loadError;
        if (!lib.loadFromBytes(owned.bytes, resId.value, loadError))
        {
            error = "Unable to load stored module '" ~ resId.value ~ "': " ~ loadError;
            return false;
        }
        loadedLibraries ~= lib;
        descriptor = lib.toModuleDescriptor(modules, types, true);
        return true;
    }

    ModuleDescriptor[] discoverDescriptors()
    {
        failure = null;
        deniedCandidates = null;
        NativeModuleCandidate[] candidates;
        if (!discoverCandidates(candidates, failure))
        {
            return null;
        }
        ModuleDescriptor[] descriptors;
        foreach (candidate; candidates)
        {
            string reason;
            if (!trustPolicy.permitsNativeModule(candidate, reason))
            {
                deniedCandidates ~= NativeModuleDenial(candidate, reason);
                continue;
            }
            ModuleDescriptor descriptor;
            if (!loadCandidate(candidate, descriptor, failure))
            {
                return null;
            }
            descriptors ~= descriptor;
        }
        return descriptors;
    }

    NativeLibrary[] libraries()
    {
        return loadedLibraries;
    }

    /// Candidates the trust policy did not permit during the last `discoverDescriptors` call.
    const(NativeModuleDenial)[] denials() const
    {
        return deniedCandidates;
    }

    /// Why the last `discoverDescriptors` call failed, or null when it succeeded.
    string error()
    {
        return failure;
    }
}
