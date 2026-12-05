// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.resource;

import bluelava.sulfur.native;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy, strlen;
import std.string : indexOf, startsWith;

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
    size_t byteSize;
    ubyte binarySubtype;
    string[] dependencies;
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

    /// The provider that serves the resource identifier `identifier`, with that provider's
    /// registered identifier and the resource's identifier within it, or null when no registered
    /// provider serves it. Accepts the same forms as Sulfur asset resolution: `provider://path`,
    /// `@provider:path` and `provider:path`.
    ResourceProvider resolve(string identifier, out string providerIdentifier, out ResourceId resourceId)
    {
        providerIdentifier = resolveProviderIdentifier(this, identifier);
        if (providerIdentifier is null)
        {
            return null;
        }
        resourceId = resourceIdFromIdentifier(identifier);
        return get(providerIdentifier);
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

extern(C) private struct NativeResourceOwner
{
    void* data;
    char* resolved;
    char* effective;
}

extern(C) private void releaseNativeResource(const(void)* data, void* user)
{
    NativeResourceOwner* owner = cast(NativeResourceOwner*) user;
    if (owner is null)
    {
        return;
    }
    if (owner.data !is null) free(owner.data);
    if (owner.resolved !is null) free(owner.resolved);
    if (owner.effective !is null) free(owner.effective);
    free(owner);
}

private char* nativeCopyString(string value)
{
    if (value is null) return null;
    char* copy = cast(char*) malloc(value.length + 1);
    if (copy is null) return null;
    foreach (i, ch; value) copy[i] = ch;
    copy[value.length] = 0;
    return copy;
}

private bool validResourceReference(string reference)
{
    if (reference.length == 0 || reference.startsWith("/") ||
        reference.startsWith("\\") || reference.indexOf("..") >= 0)
    {
        return false;
    }
    return true;
}

private string relativeResourceIdentifier(string source, string reference)
{
    if (!validResourceReference(reference) ||
        reference.startsWith("@") || reference.indexOf(':') >= 0)
    {
        return null;
    }

    if (source.length > 1 && source[0] == '@')
    {
        ptrdiff_t separator = source.indexOf(':');
        if (separator <= 1)
        {
            return null;
        }
        string drawer = source[1 .. separator];
        string origin = source[separator + 1 .. $];
        ptrdiff_t slash = origin.length;
        foreach (i; 0 .. origin.length)
        {
            if (origin[i] == '/' || origin[i] == '\\')
            {
                slash = i;
            }
        }
        string directory = slash < origin.length ? origin[0 .. slash + 1] : "";
        return "@" ~ drawer ~ ":" ~ directory ~ reference;
    }

    ptrdiff_t scheme = source.indexOf("://");
    if (scheme > 0)
    {
        string provider = source[0 .. scheme];
        string origin = source[scheme + 3 .. $];
        string drawerPrefix = "";
        if (origin.length > 1 && origin[0] == '@')
        {
            ptrdiff_t colon = origin.indexOf(':');
            if (colon <= 1)
            {
                return null;
            }
            drawerPrefix = origin[0 .. colon + 1];
            origin = origin[colon + 1 .. $];
        }
        ptrdiff_t slash = origin.length;
        foreach (i; 0 .. origin.length)
        {
            if (origin[i] == '/' || origin[i] == '\\')
            {
                slash = i;
            }
        }
        string directory = slash < origin.length ? origin[0 .. slash + 1] : "";
        return provider ~ "://" ~ drawerPrefix ~ directory ~ reference;
    }

    return null;
}

private ResourceProvider resolveProvider(ResourceProviderRegistry registry,
    string identifier)
{
    string providerIdentifier = resolveProviderIdentifier(registry, identifier);
    return providerIdentifier is null ? null : registry.get(providerIdentifier);
}

/// The identifier of the registered provider that serves `identifier`, or null.
private string resolveProviderIdentifier(ResourceProviderRegistry registry, string identifier)
{
    if (identifier.length > 1 && identifier[0] == '@')
    {
        ptrdiff_t separator = identifier.indexOf(':');
        if (separator > 1)
        {
            string candidate = identifier[1 .. separator];
            return registry.get(candidate) is null ? null : candidate;
        }
    }

    ptrdiff_t scheme = identifier.indexOf("://");
    if (scheme > 0)
    {
        string candidate = identifier[0 .. scheme];
        return registry.get(candidate) is null ? null : candidate;
    }

    ptrdiff_t separator = identifier.indexOf(':');
    if (separator > 0)
    {
        string candidate = identifier[0 .. separator];
        if (registry.get(candidate) !is null) return candidate;
    }

    return null;
}

private ResourceId resourceIdFromIdentifier(string identifier)
{
    ptrdiff_t scheme = identifier.indexOf("://");
    if (scheme > 0)
    {
        return ResourceId(identifier[scheme + 3 .. $]);
    }

    if (identifier.length > 1 && identifier[0] == '@')
    {
        ptrdiff_t separator = identifier.indexOf(':');
        if (separator >= 0)
        {
            return ResourceId(identifier);
        }
    }

    ptrdiff_t separator = identifier.indexOf(':');
    if (separator > 0)
    {
        return ResourceId(identifier[separator + 1 .. $]);
    }

    return ResourceId(identifier);
}

private sulfur_status fillNativeResource(ResourceProviderRegistry registry,
    string identifier, size_t maxBytes, sulfur_asset_resource* resource,
    sulfur_asset_location* location)
{
    if (!validResourceReference(identifier))
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }

    ResourceProvider provider = resolveProvider(registry, identifier);
    if (provider is null)
    {
        return SULFUR_STATUS_UNSUPPORTED;
    }

    try
    {
        ResourceId resourceId = resourceIdFromIdentifier(identifier);
        OwnedResource owned = provider.retrieve(resourceId);
        scope (exit) provider.release(resourceId);
        if (owned.bytes is null || owned.bytes.length == 0)
        {
            return SULFUR_STATUS_UNSUPPORTED;
        }
        if (owned.bytes.length > maxBytes)
        {
            return SULFUR_STATUS_INVALID_RANGE;
        }

        void* buffer = malloc(owned.bytes.length);
        if (buffer is null)
        {
            return SULFUR_STATUS_ALLOCATION_FAILED;
        }
        memcpy(buffer, owned.bytes.ptr, owned.bytes.length);

        char* resolved = nativeCopyString(identifier);
        char* effective = nativeCopyString(identifier);
        NativeResourceOwner* owner = cast(NativeResourceOwner*) malloc(NativeResourceOwner.sizeof);
        if (owner is null || resolved is null || effective is null)
        {
            free(buffer);
            if (resolved !is null) free(resolved);
            if (effective !is null) free(effective);
            if (owner !is null) free(owner);
            return SULFUR_STATUS_ALLOCATION_FAILED;
        }
        owner.data = buffer;
        owner.resolved = resolved;
        owner.effective = effective;

        resource.data = buffer;
        resource.size = owned.bytes.length;
        resource.release = &releaseNativeResource;
        resource.user = owner;
        if (location !is null)
        {
            location.resolved = resolved;
            location.effective = effective;
        }
        return SULFUR_STATUS_SUCCESS;
    }
    catch (Exception)
    {
        return SULFUR_STATUS_TRANSFER_FAILED;
    }
}

extern(C) private sulfur_status resolveAssetResource(const(char)* path,
    size_t max_bytes, void* user, sulfur_asset_resource* resource)
{
    if (path is null || user is null || resource is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    try
    {
        size_t pathLength = strlen(path);
        string identifier = (cast(const(char)[]) path[0 .. pathLength]).idup;
        ResourceProviderRegistry registry = cast(ResourceProviderRegistry) user;
        return fillNativeResource(registry, identifier, max_bytes,
            resource, null);
    }
    catch (Exception)
    {
        return SULFUR_STATUS_TRANSFER_FAILED;
    }
}

extern(C) private sulfur_status resolveAssetRelativeResource(const(char)* source,
    const(char)* reference, size_t max_bytes, void* user,
    sulfur_asset_resource* resource, sulfur_asset_location* location)
{
    if (source is null || reference is null || user is null ||
        resource is null || location is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }

    try
    {
        size_t sourceLength = strlen(source);
        size_t referenceLength = strlen(reference);
        string sourceString = (cast(const(char)[]) source[0 .. sourceLength]).idup;
        string referenceString = (cast(const(char)[]) reference[0 .. referenceLength]).idup;
        string identifier = relativeResourceIdentifier(sourceString, referenceString);
        if (identifier is null)
        {
            location.resolved = null;
            location.effective = null;
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }

        ResourceProviderRegistry registry = cast(ResourceProviderRegistry) user;
        return fillNativeResource(registry, identifier, max_bytes,
            resource, location);
    }
    catch (Exception)
    {
        location.resolved = null;
        location.effective = null;
        return SULFUR_STATUS_TRANSFER_FAILED;
    }
}

/// Returns the canonical identifiers a resource depends on, as its provider's metadata records them.
package bool resourceDependencies(ResourceProviderRegistry registry, string identifier,
    out string[] dependencies)
{
    if (registry is null || !validResourceReference(identifier))
    {
        return false;
    }
    ResourceProvider provider = resolveProvider(registry, identifier);
    if (provider is null)
    {
        return false;
    }
    dependencies = provider.metadata(resourceIdFromIdentifier(identifier)).dependencies.dup;
    return true;
}

void* nativeAssetResolveUser(ResourceProviderRegistry registry)
{
    return cast(void*) registry;
}

sulfur_asset_resolve_fn nativeAssetResolver()
{
    return &resolveAssetResource;
}

sulfur_asset_resolve_relative_fn nativeRelativeAssetResolver()
{
    return &resolveAssetRelativeResource;
}
