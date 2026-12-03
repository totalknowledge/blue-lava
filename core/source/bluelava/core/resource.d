// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.resource;

/// Stable, database-independent resource identifiers.
struct ResourceId
{
    string value;
}

/// Metadata about one resource without imposing graphical or spatial semantics.
struct ResourceMetadata
{
    ResourceId identifier;
    string typeName;
    string mediaType;
}

/// Ownership token for retrieved resource data. The provider remains responsible
/// for the resource lifetime until release() is called.
struct OwnedResource
{
    ResourceId identifier;
    ResourceMetadata metadata;
    immutable(ubyte)[] bytes;
}

/// Database-independent resource provider contract.
interface ResourceProvider
{
    bool exists(ResourceId identifier);
    ResourceMetadata metadata(ResourceId identifier);
    OwnedResource retrieve(ResourceId identifier);
    void release(ResourceId identifier);
    void destroy();
}

/// Explicitly owned provider selection for an engine context or application.
final class ResourceProviderRegistry
{
    private ResourceProvider[string] providers;
    private string[] identifiers;

    bool add(string identifier, ResourceProvider provider)
    {
        if (identifier.length == 0 || provider is null ||
            (identifier in providers) !is null)
        {
            return false;
        }
        providers[identifier] = provider;
        identifiers ~= identifier;
        return true;
    }

    ResourceProvider get(string identifier)
    {
        if ((identifier in providers) is null)
        {
            return null;
        }
        return providers[identifier];
    }

    void destroy()
    {
        foreach (identifier; identifiers)
        {
            auto provider = providers[identifier];
            if (provider !is null)
            {
                provider.destroy();
            }
        }
        identifiers.length = 0;
        providers.clear();
    }
}
