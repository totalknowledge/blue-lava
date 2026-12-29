// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.resource;

import bluelava.sulfur.native;
import core.memory : GC;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy, strdup, strlen;
import std.ascii : isAlphaNum;
import std.string : icmp, indexOf, startsWith, toStringz;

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

/// Game-defined policy governing which content packages and resource categories may
/// override overridable logical resource references (`content://...` and `game://...`).
/// Explicit package-qualified references (`<packageId>://...`) are never overridden.
struct ResourceOverridePolicy
{
    bool allowOverrides = true;
    /// Empty means all categories are overridable unless listed in `protectedResources`.
    string[] allowedCategories;
    /// Exact resource paths (e.g. `@script:core-rules` or `@asset:protected`) that cannot be overridden.
    string[] protectedResources;
    /// Empty means any active package may override; non-empty restricts overrides to listed packages.
    string[] allowedPackages;

    bool isDefault() const
    {
        return allowOverrides && allowedCategories.length == 0 &&
            protectedResources.length == 0 && allowedPackages.length == 0;
    }

    bool permitsOverride(string packageIdentifier, string resourcePath) const
    {
        if (!allowOverrides)
        {
            return false;
        }
        if (allowedPackages.length != 0)
        {
            bool pkgAllowed = false;
            foreach (pkg; allowedPackages)
            {
                if (pkg == packageIdentifier)
                {
                    pkgAllowed = true;
                    break;
                }
            }
            if (!pkgAllowed)
            {
                return false;
            }
        }
        foreach (prot; protectedResources)
        {
            if (prot == resourcePath)
            {
                return false;
            }
        }
        if (allowedCategories.length != 0)
        {
            string category = resourceCategory(resourcePath);
            bool catAllowed = false;
            foreach (cat; allowedCategories)
            {
                if (cat == category)
                {
                    catAllowed = true;
                    break;
                }
            }
            if (!catAllowed)
            {
                return false;
            }
        }
        return true;
    }
}

/// Extracts the singular resource category from a pointer such as `@asset:sky` -> `"asset"`.
public string resourceCategory(string resourcePath)
{
    if (resourcePath.length > 1 && resourcePath[0] == '@')
    {
        ptrdiff_t colon = resourcePath.indexOf(':');
        if (colon > 1)
        {
            return resourcePath[1 .. colon];
        }
    }
    ptrdiff_t slash = resourcePath.indexOf('/');
    if (slash > 0)
    {
        return resourcePath[0 .. slash];
    }
    return "";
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
///
/// The registry is also a Sulfur asset provider: it registers its own URI scheme with Sulfur when
/// constructed, so Sulfur's loaders read Blue Lava resources, and resolve the references inside
/// them, through `nativeLocation` without a resolver of their own. Each registry has a distinct
/// scheme, so engine contexts never read each other's providers. `destroy` unregisters the scheme
/// before it destroys the providers.
final class ResourceProviderRegistry
{
    private ResourceProvider[string] providers;
    private string[] identifiers;
    private string[] precedenceOrder;
    private ResourceOverridePolicy activeOverridePolicy;
    private string[string] packageVersions;
    private string basePackageAlias;
    private string scheme;
    private bool registered;

    this()
    {
        import core.atomic : atomicOp;
        import std.conv : to;

        static shared ulong registryCount;
        scheme = "bluelava-resource-" ~ atomicOp!"+="(registryCount, 1).to!string;
        registered = sulfur_asset_provider_register(toStringz(scheme), &loadProviderResource,
            cast(void*) this) == SULFUR_STATUS_SUCCESS;
    }

    bool add(string identifier, ResourceProvider provider)
    {
        synchronized (this)
        {
            if (identifier.length == 0 || provider is null ||
                (identifier in providers) !is null || !validProviderIdentifier(identifier))
            {
                return false;
            }
            providers[identifier] = provider;
            identifiers ~= identifier;
            return true;
        }
    }

    ResourceProvider get(string identifier)
    {
        synchronized (this)
        {
            auto provider = identifier in providers;
            if (provider !is null)
            {
                return *provider;
            }
            if (basePackageAlias.length != 0 && identifier == basePackageAlias)
            {
                auto gameProv = "game" in providers;
                return gameProv is null ? null : *gameProv;
            }
            return null;
        }
    }

    /// Removes a registered provider by identifier, optionally destroying it.
    bool remove(string identifier, bool destroyProvider = false)
    {
        synchronized (this)
        {
            auto found = identifier in providers;
            if (found is null)
            {
                return false;
            }
            ResourceProvider removed = *found;
            providers.remove(identifier);
            packageVersions.remove(identifier);
            foreach (idx, id; identifiers)
            {
                if (id == identifier)
                {
                    identifiers = identifiers[0 .. idx] ~ identifiers[idx + 1 .. $];
                    break;
                }
            }
            foreach (idx, id; precedenceOrder)
            {
                if (id == identifier)
                {
                    precedenceOrder = precedenceOrder[0 .. idx] ~ precedenceOrder[idx + 1 .. $];
                    break;
                }
            }
            if (destroyProvider && removed !is null)
            {
                removed.destroy();
            }
            return true;
        }
    }

    /// Atomically replaces an existing provider (used for controlled database reopening
    /// during interactive development recooking without mutating an open read-only handle).
    bool replace(string identifier, ResourceProvider nextProvider, bool destroyOld = true)
    {
        synchronized (this)
        {
            if (identifier.length == 0 || nextProvider is null || !validProviderIdentifier(identifier))
            {
                return false;
            }
            ResourceProvider previous = null;
            if (auto found = identifier in providers)
            {
                previous = *found;
            }
            else
            {
                identifiers ~= identifier;
            }
            providers[identifier] = nextProvider;
            if (destroyOld && previous !is null && previous !is nextProvider)
            {
                previous.destroy();
            }
            return true;
        }
    }

    /// Records the package version string for cache/provenance reporting.
    void setPackageVersion(string identifier, string versionString)
    {
        synchronized (this)
        {
            packageVersions[identifier] = versionString;
        }
    }

    string packageVersion(string identifier)
    {
        synchronized (this)
        {
            auto found = identifier in packageVersions;
            return found is null ? "" : *found;
        }
    }

    /// Registers an unambiguous explicit package identifier alias for the `"game"` base provider
    /// (e.g. `my-game://@asset:hero` always resolves directly to the base game without overrides).
    void setBasePackageAlias(string packageIdentifier)
    {
        synchronized (this)
        {
            basePackageAlias = packageIdentifier;
        }
    }

    string basePackageIdentifier()
    {
        synchronized (this)
        {
            return basePackageAlias;
        }
    }

    /// Configures deterministic package activation order (lowest precedence first, e.g.
    /// `["game", "northern-reaches", "enhanced-weather"]`) and override policy for overridable
    /// logical references (`content://...` and `game://...`).
    void setPackagePrecedence(const string[] orderedPackageIds,
        ResourceOverridePolicy policy = ResourceOverridePolicy.init)
    {
        synchronized (this)
        {
            precedenceOrder = orderedPackageIds.dup;
            activeOverridePolicy = policy;
        }
    }

    void clearPackagePrecedence()
    {
        synchronized (this)
        {
            precedenceOrder = null;
            activeOverridePolicy = ResourceOverridePolicy.init;
        }
    }

    string[] packagePrecedence()
    {
        synchronized (this)
        {
            return precedenceOrder.dup;
        }
    }

    ResourceOverridePolicy overridePolicy()
    {
        synchronized (this)
        {
            return activeOverridePolicy;
        }
    }

    /// The provider that serves the resource identifier `identifier`, with that provider's
    /// registered identifier and the resource's identifier within it, or null when no registered
    /// provider serves it. Accepts explicit package-qualified references (`<pkg>://path`),
    /// overridable logical references (`content://path` and `game://path`), `@provider:path`,
    /// and `provider:path`.
    ResourceProvider resolve(string identifier, out string providerIdentifier, out ResourceId resourceId)
    {
        bool overridden;
        return resolveEffective(identifier, providerIdentifier, resourceId, overridden);
    }

    /// Resolves `identifier` and additionally reports whether an active expansion or mod
    /// overrode the base resource under `overridePolicy`.
    ResourceProvider resolveEffective(string identifier, out string providerIdentifier,
        out ResourceId resourceId, out bool overridden)
    {
        overridden = false;
        synchronized (this)
        {
            string requestedProvider;
            bool allowOverrideLookup = false;

            ptrdiff_t schemeIdx = identifier.indexOf("://");
            if (schemeIdx > 0)
            {
                requestedProvider = identifier[0 .. schemeIdx];
                resourceId = ResourceId(identifier[schemeIdx + 3 .. $]);
                allowOverrideLookup = (requestedProvider == "content" || requestedProvider == "game");
            }
            else
            {
                requestedProvider = resolveProviderIdentifier(this, identifier);
                if (requestedProvider is null)
                {
                    providerIdentifier = null;
                    resourceId = ResourceId.init;
                    return null;
                }
                resourceId = resourceIdFromIdentifier(identifier);
                allowOverrideLookup = (requestedProvider == "content" || requestedProvider == "game");
            }

            if (allowOverrideLookup && precedenceOrder.length != 0)
            {
                // Walk from highest-precedence active package down to base game.
                for (size_t i = precedenceOrder.length; i > 0; --i)
                {
                    string candidateId = precedenceOrder[i - 1];
                    bool isBase = (candidateId == "game" ||
                        (basePackageAlias.length != 0 && candidateId == basePackageAlias));
                    if (!isBase && !activeOverridePolicy.permitsOverride(candidateId, resourceId.value))
                    {
                        continue;
                    }
                    ResourceProvider candidate = get(candidateId);
                    if (candidate !is null && candidate.exists(resourceId))
                    {
                        providerIdentifier = candidateId;
                        overridden = !isBase;
                        return candidate;
                    }
                }
            }

            // Fallback to explicit provider or base "game" provider.
            string directId = requestedProvider == "content" ? "game" : requestedProvider;
            ResourceProvider direct = get(directId);
            if (direct is null)
            {
                providerIdentifier = null;
                return null;
            }
            providerIdentifier = directId;
            return direct;
        }
    }

    /// The Sulfur location of the resource `identifier`, which any Sulfur loader reads through
    /// this registry, or null when no registered provider serves it or the registry could not
    /// register with Sulfur. References inside the resource resolve relative to it, within the
    /// same provider and drawer.
    string nativeLocation(string identifier)
    {
        string providerIdentifier;
        ResourceId resourceId;
        if (!registered || !validResourceReference(identifier) ||
            resolve(identifier, providerIdentifier, resourceId) is null)
        {
            return null;
        }
        string path = resourceId.value;
        if (path.startsWith("@scene:"))
        {
            path = "@scene:/" ~ path["@scene:".length .. $];
        }
        return scheme ~ "://" ~ providerIdentifier ~ "/" ~ encodeLocationPath(path);
    }

    string identityOfNativeLocation(const(char)[] location, out string providerIdentifier)
    {
        string resourcePath;
        if (!splitNativeLocation(this, location, providerIdentifier, resourcePath) ||
            get(providerIdentifier) is null)
            return null;
        return providerIdentifier ~ "://" ~ resourcePath;
    }

    /// Unregisters the scheme, then destroys the providers. Sulfur refuses to unregister while a
    /// resource it loaded from this registry is still alive, such as one held by a resource cache
    /// whose teardown failed. The registry then stays registered and keeps its providers, so those
    /// resources remain valid, and destroy returns `SULFUR_STATUS_RESOURCE_BUSY`.
    sulfur_status destroy()
    {
        if (registered)
        {
            sulfur_status status = sulfur_asset_provider_unregister(toStringz(scheme));
            if (status == SULFUR_STATUS_RESOURCE_BUSY)
            {
                // Sulfur keeps `this` as the provider's user pointer outside GC-visible memory.
                GC.addRoot(cast(void*) this);
                return status;
            }
            registered = false;
        }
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
        return SULFUR_STATUS_SUCCESS;
    }
}

extern(C) private struct NativeResourceOwner
{
    void* data;
    char* location;
}

extern(C) private void releaseNativeResource(const(void)* data, void* user)
{
    NativeResourceOwner* owner = cast(NativeResourceOwner*) user;
    if (owner is null)
    {
        return;
    }
    if (owner.data !is null) free(owner.data);
    if (owner.location !is null) free(owner.location);
    free(owner);
}

package bool validResourceReference(string reference)
{
    if (reference.length == 0 || reference.indexOf('\0') >= 0 || reference.startsWith("/") ||
        reference.startsWith("\\") || reference.indexOf("..") >= 0)
    {
        return false;
    }
    return true;
}

/// Provider identifiers become the authority of Sulfur locations.
private bool validProviderIdentifier(string identifier)
{
    foreach (character; identifier)
    {
        if (!isAlphaNum(character) && character != '-' && character != '_' && character != '.')
        {
            return false;
        }
    }
    return true;
}

private bool unreservedLocationCharacter(char character)
{
    return isAlphaNum(character) || indexOf("-._~/@:!$&'()*+,;=", character) >= 0;
}

private string encodeLocationPath(string path)
{
    enum hex = "0123456789ABCDEF";
    string encoded;
    foreach (char character; path)
    {
        if (unreservedLocationCharacter(character))
        {
            encoded ~= character;
        }
        else
        {
            encoded ~= '%';
            encoded ~= hex[(cast(ubyte) character) >> 4];
            encoded ~= hex[(cast(ubyte) character) & 15];
        }
    }
    return encoded;
}

/// Decodes a location path; null when it holds an invalid escape.
private string decodeLocationPath(const(char)[] path)
{
    static int digit(char character)
    {
        if (character >= '0' && character <= '9') return character - '0';
        if (character >= 'a' && character <= 'f') return character - 'a' + 10;
        if (character >= 'A' && character <= 'F') return character - 'A' + 10;
        return -1;
    }

    char[] decoded;
    for (size_t index = 0; index < path.length; ++index)
    {
        if (path[index] != '%')
        {
            decoded ~= path[index];
            continue;
        }
        if (index + 2 >= path.length || digit(path[index + 1]) < 0 || digit(path[index + 2]) < 0)
        {
            return null;
        }
        decoded ~= cast(char) (digit(path[index + 1]) * 16 + digit(path[index + 2]));
        index += 2;
    }
    return decoded.idup;
}

/// A location of this registry split into its provider and resource identifiers.
private bool splitNativeLocation(ResourceProviderRegistry registry, const(char)[] location,
    out string providerIdentifier, out string resourcePath)
{
    string prefix = registry.scheme ~ "://";
    if (location.length <= prefix.length || icmp(location[0 .. prefix.length], prefix) != 0)
    {
        return false;
    }
    const(char)[] rest = location[prefix.length .. $];
    ptrdiff_t slash = rest.indexOf('/');
    if (slash <= 0)
    {
        return false;
    }
    providerIdentifier = rest[0 .. slash].idup;
    resourcePath = decodeLocationPath(rest[slash + 1 .. $]);
    if (resourcePath.startsWith("@scene:/"))
    {
        resourcePath = "@scene:" ~ resourcePath["@scene:/".length .. $];
    }
    return resourcePath.length != 0;
}

/// The `@drawer:` prefix of a resource path, or empty.
private string drawerPrefix(string resourcePath)
{
    if (resourcePath.length > 1 && resourcePath[0] == '@')
    {
        ptrdiff_t colon = resourcePath.indexOf(':');
        if (colon > 1)
        {
            return resourcePath[0 .. colon + 1];
        }
    }
    return "";
}

/// Sulfur's provider callback. `reference` is a canonical location of this registry; `source`
/// is the location of the document that refers to it, or null for a direct load. A document
/// reaches only resources of its own provider and drawer, and never another registry's.
extern(C) private sulfur_status loadProviderResource(const(char)* source, const(char)* reference,
    size_t maxBytes, void* user, sulfur_asset_resource* resource, sulfur_asset_location* location)
{
    import core.thread : thread_attachThis, thread_detachThis, Thread;

    if (reference is null || user is null || resource is null || location is null)
    {
        return SULFUR_STATUS_INVALID_ARGUMENT;
    }
    // Sulfur may read from a thread of its own.
    bool attached = Thread.getThis() is null;
    if (attached)
    {
        thread_attachThis();
    }
    scope (exit)
    {
        if (attached)
        {
            thread_detachThis();
        }
    }
    try
    {
        auto registry = cast(ResourceProviderRegistry) user;
        string providerIdentifier, resourcePath;
        if (!splitNativeLocation(registry, reference[0 .. strlen(reference)], providerIdentifier, resourcePath))
        {
            return SULFUR_STATUS_INVALID_ARGUMENT;
        }
        if (source !is null)
        {
            string sourceProvider, sourcePath;
            if (!splitNativeLocation(registry, source[0 .. strlen(source)], sourceProvider, sourcePath) ||
                sourceProvider != providerIdentifier || drawerPrefix(sourcePath) != drawerPrefix(resourcePath))
            {
                return SULFUR_STATUS_UNSUPPORTED;
            }
        }
        ResourceProvider provider = registry.get(providerIdentifier);
        if (provider is null)
        {
            return SULFUR_STATUS_UNSUPPORTED;
        }
        synchronized (registry)
        {
            return fillNativeResource(provider, ResourceId(resourcePath), reference, maxBytes, resource, location);
        }
    }
    catch (Exception)
    {
        return SULFUR_STATUS_TRANSFER_FAILED;
    }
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

private sulfur_status fillNativeResource(ResourceProvider provider, ResourceId resourceId,
    const(char)* location, size_t maxBytes, sulfur_asset_resource* resource,
    sulfur_asset_location* resolvedLocation)
{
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
    char* locationCopy = strdup(location);
    NativeResourceOwner* owner = cast(NativeResourceOwner*) malloc(NativeResourceOwner.sizeof);
    if (buffer is null || locationCopy is null || owner is null)
    {
        free(buffer);
        free(locationCopy);
        free(owner);
        return SULFUR_STATUS_ALLOCATION_FAILED;
    }
    memcpy(buffer, owned.bytes.ptr, owned.bytes.length);
    owner.data = buffer;
    owner.location = locationCopy;

    resource.data = buffer;
    resource.size = owned.bytes.length;
    resource.release = &releaseNativeResource;
    resource.user = owner;
    resolvedLocation.resolved = locationCopy;
    resolvedLocation.effective = locationCopy;
    return SULFUR_STATUS_SUCCESS;
}

/// Returns the canonical identifiers a resource depends on, as its provider's metadata records them.
package bool resourceDependencies(ResourceProviderRegistry registry, string identifier,
    out string[] dependencies)
{
    if (registry is null || !validResourceReference(identifier))
    {
        return false;
    }
    string providerId;
    ResourceId resId;
    ResourceProvider provider = registry.resolve(identifier, providerId, resId);
    if (provider is null)
    {
        return false;
    }
    dependencies = provider.metadata(resId).dependencies.dup;
    return true;
}
