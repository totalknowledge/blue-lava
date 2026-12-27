// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core.content_package;

import bluelava.core.configuration : ConfigurationManager;
import bluelava.core.content_verification : ContentVerificationResult,
    ContentVerificationStatus, SignedContentManifest, verifySignedContent;
import bluelava.core.context : EngineContext;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope,
    ConfigurationSettingPolicy, ContentOverridePolicy, ContentPackageKind, GameManifest,
    ManifestStatus, PackageConflict, PackageDependency, validateGameManifest;
import bluelava.core.module_descriptors : BlueLavaEngineVersion, ModuleExecutionEnvironment,
    ModuleVersion;
import bluelava.core.persistence_model : PersistedContentDependency;
import bluelava.core.prefab_model : Prefab, PrefabProvider;
import bluelava.core.resource : ResourceId, ResourceProvider, ResourceProviderRegistry;
import bluelava.core.scripting : ScriptDefinition, ScriptDefinitionProvider;
import bluelava.core.shader_model : ShaderDefinition, ShaderDefinitionProvider;
import bluelava.core.trust : ContentOrigin, ExecutableKind, NativeModuleSource;
import bluelava.core.types : PropertyValue, PropertyValueKind, validIdentifier;
import bluelava.sulfur.native : sulfur_event_type;
import std.algorithm.searching : canFind;
import std.algorithm.sorting : sort;
import std.array : join, split;
import std.conv : to;
import std.file : dirEntries, exists, isDir, SpanMode;
import std.path : baseName, buildPath;

/// Lifecycle state of a discovered content package.
enum ContentPackageState : uint
{
    discovered = 0,
    invalid = 1,
    incompatible = 2,
    missingDependencies = 3,
    conflicting = 4,
    unauthorized = 5,
    available = 6,
    activated = 7,
}

/// Policy governing how an installed expansion may be activated.
enum PackageActivationPolicy : uint
{
    automatic = 0,
    userSelected = 1,
    gameLogic = 2,
    entitlementValidated = 3,
}

/// Metadata and resolution status of one discovered content package.
struct ContentPackageRecord
{
    GameManifest manifest;
    ContentPackageState state = ContentPackageState.discovered;
    string locationPath;
    string databaseName;
    string providerIdentifier;
    bool isDevelopment = false;
    bool integrityVerified = false;
    bool hasSignedManifest = false;
    ContentVerificationStatus verificationStatus = ContentVerificationStatus.missingSignature;
    bool entitled = true;
    bool enabled = true;
    uint activationOrder = 0;
    bool requiresRestart = false;
    string[] diagnostics;
    string[] missingDependencies;
    string[] conflicts;
}

/// Persistent user/game activation preferences for expansions and mods.
struct PackageActivationPreferences
{
    string gameIdentifier;
    string[] enabledExpansions;
    string[] disabledExpansions;
    string[] enabledMods;
    string[] disabledMods;
    string[] activationOrder;
}

/// Deterministic outcome of validating and ordering a requested content package set.
struct PackageResolutionResult
{
    bool ok = false;
    string[] activationOrder;
    ContentPackageRecord[] records;
    string[] errors;
    string[] warnings;
}

/// Optional game- or host-provided entitlement validator for expansions.
/// Keeps authenticity, entitlement, installation, and activation independent.
interface PackageEntitlementValidator
{
    bool validateEntitlement(const GameManifest manifest, out string reason);
}

/// Library-neutral backend adapter used by Core to inspect and open content packages
/// without introducing a dependency on Wardrobe or any specific storage library.
interface ContentPackageBackend
{
    /// Locates the storage database directory inside `packageDirectory` (which may itself
    /// be a database directory or contain one named `<dbName>`). Returns false if absent.
    bool locateDatabase(string packageDirectory, out string databasePath, out string databaseName);

    /// Reads manifest and optional integrity metadata through an opened package provider
    /// WITHOUT executing scripts, shaders, or native modules.
    bool inspectPackage(ResourceProvider provider, out GameManifest manifest,
        out bool hasIntegrity, out SignedContentManifest integrity, out string error);

    /// Opens a read-only ResourceProvider for a validated package database.
    bool openPackageProvider(string databasePath, out ResourceProvider provider, out string error);

    /// Closes a previously opened package provider.
    void closePackageProvider(ResourceProvider provider);

    /// Reads raw bytes of one resource pointer through an opened package provider (used for
    /// integrity verification).
    bool readPackageBytes(ResourceProvider provider, string pointer, out immutable(ubyte)[] bytes,
        out string error);

    /// Reads configuration layers contributed by an opened package provider.
    bool readPackageConfigurations(ResourceProvider provider, out ConfigurationLayer[] layers,
        out string error);
}

/// Lifecycle events emitted through Sulfur's event system for content packages.
enum PackageLifecycleEventKind : uint
{
    discovered = 0,
    activated = 1,
    deactivated = 2,
    activationFailed = 3,
    restartRequired = 4,
    reloaded = 5,
}

/// Fixed-size Sulfur event payload for package lifecycle notifications.
struct PackageLifecycleEvent
{
    ulong contextIdentifier;
    PackageLifecycleEventKind kind;
    ContentPackageKind packageKind;
    ContentPackageState state;
    bool requiresRestart;
    char[128] identifierBuffer = 0;
    ushort identifierLength;

    string packageIdentifier() const
    {
        return identifierLength == 0 ? "" : identifierBuffer[0 .. identifierLength].idup;
    }

    static PackageLifecycleEvent make(ulong contextId, PackageLifecycleEventKind eventKind,
        ContentPackageKind pkgKind, ContentPackageState pkgState, bool restart, string pkgId)
    {
        PackageLifecycleEvent ev;
        ev.contextIdentifier = contextId;
        ev.kind = eventKind;
        ev.packageKind = pkgKind;
        ev.state = pkgState;
        ev.requiresRestart = restart;
        size_t len = pkgId.length < ev.identifierBuffer.length
            ? pkgId.length : ev.identifierBuffer.length;
        if (len > 0)
        {
            ev.identifierBuffer[0 .. len] = pkgId[0 .. len];
            ev.identifierLength = cast(ushort) len;
        }
        return ev;
    }
}

static immutable sulfur_event_type packageLifecycleEventType = sulfur_event_type(
    PackageLifecycleEvent.sizeof, null, null, null, null);

public string formatModuleVersion(const ModuleVersion ver)
{
    return ver.major.to!string ~ "." ~ ver.minor.to!string ~ "." ~ ver.patch.to!string;
}

private PropertyValue makeStringProp(string value)
{
    PropertyValue v;
    v.kind = PropertyValueKind.string;
    v.stringValue = value;
    return v;
}

public ContentPackageRecord clonePackageRecord(const ContentPackageRecord src)
{
    ContentPackageRecord copy = cast(ContentPackageRecord) src;
    copy.diagnostics = src.diagnostics.dup;
    copy.missingDependencies = src.missingDependencies.dup;
    copy.conflicts = src.conflicts.dup;
    return copy;
}

/// Deterministic dependency, compatibility, conflict, and cycle resolver for a candidate
/// set of content packages (base game, expansions, and mods).
public PackageResolutionResult resolveContentPackages(
    const ContentPackageRecord[] discovered,
    const string[] requestedIds,
    const string[] preferredOrder = null,
    ModuleVersion engineVersion = ModuleVersion(BlueLavaEngineVersion.major,
        BlueLavaEngineVersion.minor, BlueLavaEngineVersion.patch))
{
    PackageResolutionResult result;
    result.ok = true;

    ContentPackageRecord[string] byId;
    bool[string] duplicateIds;
    foreach (ref rec; discovered)
    {
        string id = rec.manifest.identifier;
        if (id.length == 0)
        {
            continue;
        }
        if ((id in byId) !is null)
        {
            duplicateIds[id] = true;
            result.ok = false;
            result.errors ~= "Duplicate content package identifier '" ~ id ~ "'";
            continue;
        }
        byId[id] = clonePackageRecord(rec);
    }

    // Determine requested package set.
    string[] candidateIds;
    bool[string] selectedSet;
    if (requestedIds.length != 0)
    {
        foreach (id; requestedIds)
        {
            if ((id in selectedSet) !is null) continue;
            if ((id in byId) is null)
            {
                result.ok = false;
                result.errors ~= "Requested content package '" ~ id ~ "' was not discovered";
                continue;
            }
            selectedSet[id] = true;
            candidateIds ~= id;
        }
    }
    else
    {
        foreach (ref rec; discovered)
        {
            string id = rec.manifest.identifier;
            if (id.length == 0 || !rec.enabled || (id in selectedSet) !is null) continue;
            if ((id in duplicateIds) !is null) continue;
            selectedSet[id] = true;
            candidateIds ~= id;
        }
    }

    // Locate base game package (exactly one required when activating extensions).
    string baseGameId;
    ModuleVersion baseGameVersion;
    foreach (id; candidateIds)
    {
        auto rec = byId[id];
        if (rec.manifest.packageKind == ContentPackageKind.game)
        {
            if (baseGameId.length != 0)
            {
                result.ok = false;
                result.errors ~= "Multiple base game packages requested ('" ~ baseGameId ~
                    "' and '" ~ id ~ "')";
            }
            else
            {
                baseGameId = id;
                baseGameVersion = rec.manifest.gameVersion;
            }
        }
    }

    // Validate each selected package: manifest, engine version, target game, entitlement, deps, conflicts.
    ContentPackageRecord[string] evaluated;
    foreach (id; candidateIds)
    {
        ContentPackageRecord rec = byId[id];
        rec.missingDependencies = null;
        rec.conflicts = null;

        if (rec.state == ContentPackageState.invalid)
        {
            result.ok = false;
            result.errors ~= "Package '" ~ id ~ "' has an invalid manifest";
            evaluated[id] = rec;
            continue;
        }

        ManifestStatus mStatus = validateGameManifest(rec.manifest, engineVersion);
        if (mStatus == ManifestStatus.incompatibleEngineVersion)
        {
            rec.state = ContentPackageState.incompatible;
            string msg = "Package '" ~ id ~ "' is incompatible with engine version " ~
                formatModuleVersion(engineVersion);
            rec.diagnostics ~= msg;
            result.ok = false;
            result.errors ~= msg;
            evaluated[id] = rec;
            continue;
        }
        else if (mStatus != ManifestStatus.success)
        {
            rec.state = ContentPackageState.invalid;
            string msg = "Package '" ~ id ~ "' manifest validation failed: " ~ mStatus.to!string;
            rec.diagnostics ~= msg;
            result.ok = false;
            result.errors ~= msg;
            evaluated[id] = rec;
            continue;
        }

        if (rec.manifest.packageKind != ContentPackageKind.game)
        {
            if (baseGameId.length == 0)
            {
                rec.state = ContentPackageState.missingDependencies;
                rec.missingDependencies ~= rec.manifest.targetGameIdentifier;
                string msg = "Package '" ~ id ~ "' requires base game '" ~
                    rec.manifest.targetGameIdentifier ~ "' which is not selected";
                rec.diagnostics ~= msg;
                result.ok = false;
                result.errors ~= msg;
            }
            else if (rec.manifest.targetGameIdentifier != baseGameId)
            {
                rec.state = ContentPackageState.incompatible;
                string msg = "Package '" ~ id ~ "' targets game '" ~
                    rec.manifest.targetGameIdentifier ~ "', not '" ~ baseGameId ~ "'";
                rec.diagnostics ~= msg;
                result.ok = false;
                result.errors ~= msg;
            }
            else if (rec.manifest.compatibleGameVersions.minimum.isValid() ||
                rec.manifest.compatibleGameVersions.maximum.isValid())
            {
                if (!rec.manifest.compatibleGameVersions.accepts(baseGameVersion))
                {
                    rec.state = ContentPackageState.incompatible;
                    string msg = "Package '" ~ id ~ "' is incompatible with game '" ~ baseGameId ~
                        "' version " ~ formatModuleVersion(baseGameVersion);
                    rec.diagnostics ~= msg;
                    result.ok = false;
                    result.errors ~= msg;
                }
            }
        }

        if (!rec.entitled)
        {
            rec.state = ContentPackageState.unauthorized;
            string msg = "Package '" ~ id ~ "' did not pass entitlement validation";
            rec.diagnostics ~= msg;
            result.ok = false;
            result.errors ~= msg;
        }
        else if (rec.state == ContentPackageState.unauthorized)
        {
            string msg = "Package '" ~ id ~ "' is not authorized for activation";
            result.ok = false;
            result.errors ~= msg;
        }

        // Check declared package dependencies.
        foreach (dep; rec.manifest.packageDependencies)
        {
            auto depPtr = dep.identifier in byId;
            bool isSelected = (dep.identifier in selectedSet) !is null;
            if (depPtr is null || !isSelected)
            {
                if (dep.required)
                {
                    rec.state = ContentPackageState.missingDependencies;
                    rec.missingDependencies ~= dep.identifier;
                    string msg = "Package '" ~ id ~ "' requires missing dependency '" ~
                        dep.identifier ~ "'";
                    rec.diagnostics ~= msg;
                    result.ok = false;
                    result.errors ~= msg;
                }
                else
                {
                    result.warnings ~= "Optional dependency '" ~ dep.identifier ~
                        "' for package '" ~ id ~ "' is not active";
                }
                continue;
            }
            ModuleVersion depVer = depPtr.manifest.gameVersion;
            if (dep.minimum.isValid() && depVer.isLessThan(dep.minimum))
            {
                rec.state = ContentPackageState.incompatible;
                string msg = "Package '" ~ id ~ "' requires '" ~ dep.identifier ~ "' >= " ~
                    formatModuleVersion(dep.minimum) ~ " (found " ~
                    formatModuleVersion(depVer) ~ ")";
                rec.diagnostics ~= msg;
                result.ok = false;
                result.errors ~= msg;
            }
            else if (dep.maximum.isValid() && dep.maximum.isLessThan(depVer))
            {
                rec.state = ContentPackageState.incompatible;
                string msg = "Package '" ~ id ~ "' requires '" ~ dep.identifier ~ "' <= " ~
                    formatModuleVersion(dep.maximum) ~ " (found " ~
                    formatModuleVersion(depVer) ~ ")";
                rec.diagnostics ~= msg;
                result.ok = false;
                result.errors ~= msg;
            }
        }

        evaluated[id] = rec;
    }

    // Check symmetric conflict declarations across the selected set.
    foreach (id; candidateIds)
    {
        auto rec = evaluated[id];
        foreach (conflict; rec.manifest.conflictingPackages)
        {
            if ((conflict.identifier in selectedSet) !is null)
            {
                rec.state = ContentPackageState.conflicting;
                if (!rec.conflicts.canFind(conflict.identifier))
                    rec.conflicts ~= conflict.identifier;
                string reason = conflict.reason.length != 0 ? " (" ~ conflict.reason ~ ")" : "";
                string msg = "Package '" ~ id ~ "' conflicts with '" ~ conflict.identifier ~ "'" ~ reason;
                rec.diagnostics ~= msg;
                evaluated[id] = rec;

                auto other = evaluated[conflict.identifier];
                other.state = ContentPackageState.conflicting;
                if (!other.conflicts.canFind(id))
                    other.conflicts ~= id;
                evaluated[conflict.identifier] = other;

                result.ok = false;
                result.errors ~= msg;
            }
        }
    }

    // Build dependency graph for deterministic topological sort (Kahn's algorithm).
    size_t[string] inDegree;
    string[][string] dependents;
    foreach (id; candidateIds)
    {
        inDegree[id] = 0;
        dependents[id] = null;
    }

    foreach (id; candidateIds)
    {
        auto rec = evaluated[id];
        bool[string] addedEdge;
        if (rec.manifest.packageKind != ContentPackageKind.game &&
            baseGameId.length != 0 && baseGameId != id)
        {
            dependents[baseGameId] ~= id;
            inDegree[id] += 1;
            addedEdge[baseGameId] = true;
        }
        foreach (dep; rec.manifest.packageDependencies)
        {
            if ((dep.identifier in selectedSet) !is null && (dep.identifier in addedEdge) is null)
            {
                dependents[dep.identifier] ~= id;
                inDegree[id] += 1;
                addedEdge[dep.identifier] = true;
            }
        }
    }

    // Tie-breaking comparator: kind (game < expansion < mod), then explicit preference index, then id.
    size_t prefIndex(string pkgId)
    {
        foreach (idx, p; preferredOrder)
        {
            if (p == pkgId) return idx;
        }
        return size_t.max;
    }

    bool comesBefore(string a, string b)
    {
        auto ka = evaluated[a].manifest.packageKind;
        auto kb = evaluated[b].manifest.packageKind;
        if (ka != kb) return ka < kb;
        size_t pa = prefIndex(a);
        size_t pb = prefIndex(b);
        if (pa != pb) return pa < pb;
        return a < b;
    }

    string[] ready;
    foreach (id; candidateIds)
    {
        if (inDegree[id] == 0)
        {
            ready ~= id;
        }
    }
    ready.sort!((a, b) => comesBefore(a, b));

    string[] ordered;
    while (ready.length > 0)
    {
        string current = ready[0];
        ready = ready[1 .. $];
        ordered ~= current;
        foreach (next; dependents[current])
        {
            inDegree[next] -= 1;
            if (inDegree[next] == 0)
            {
                ready ~= next;
                ready.sort!((a, b) => comesBefore(a, b));
            }
        }
    }

    if (ordered.length != candidateIds.length)
    {
        result.ok = false;
        string[] cycleMembers;
        foreach (id; candidateIds)
        {
            if (inDegree[id] > 0)
            {
                cycleMembers ~= id;
                auto rec = evaluated[id];
                rec.state = ContentPackageState.incompatible;
                rec.diagnostics ~= "Package '" ~ id ~ "' participates in a circular dependency";
                evaluated[id] = rec;
            }
        }
        cycleMembers.sort();
        result.errors ~= "Circular content package dependency detected involving: " ~
            cycleMembers.join(", ");
    }
    else if (result.ok)
    {
        result.activationOrder = ordered;
        foreach (idx, id; ordered)
        {
            auto rec = evaluated[id];
            rec.activationOrder = cast(uint) idx;
            if (rec.state == ContentPackageState.discovered)
            {
                rec.state = ContentPackageState.available;
            }
            evaluated[id] = rec;
        }
    }

    foreach (id; candidateIds)
    {
        result.records ~= evaluated[id];
    }
    return result;
}

/// Multi-package PrefabProvider that resolves prefabs across active packages in precedence
/// order while respecting `ContentOverridePolicy` and explicit package-qualified names.
final class LayeredPrefabProvider : PrefabProvider
{
    private PrefabProvider[string] providersByPackage;
    private string[] precedence;
    private string basePackageId;
    private ContentOverridePolicy policy;

    void configure(const string[] activeOrder, PrefabProvider[string] providers,
        string basePackageIdentifier, ContentOverridePolicy overridePolicy)
    {
        precedence = activeOrder.dup;
        providersByPackage = providers;
        basePackageId = basePackageIdentifier;
        policy = overridePolicy;
    }

    bool prefabExists(string identifier)
    {
        string winningPkg;
        string localId;
        return resolveTarget(identifier, winningPkg, localId) !is null;
    }

    bool loadPrefab(string identifier, out Prefab prefab, out string error)
    {
        string winningPkg;
        string localId;
        PrefabProvider target = resolveTarget(identifier, winningPkg, localId);
        if (target is null)
        {
            error = "Prefab '" ~ identifier ~ "' was not found in any active content package";
            return false;
        }
        return target.loadPrefab(localId, prefab, error);
    }

    /// Returns which package supplies `identifier` under the current precedence and policy.
    string resolvingPackage(string identifier)
    {
        string winningPkg;
        string localId;
        return resolveTarget(identifier, winningPkg, localId) is null ? null : winningPkg;
    }

    private PrefabProvider resolveTarget(string identifier, out string winningPkg, out string localId)
    {
        import std.string : indexOf;
        ptrdiff_t schemeIdx = identifier.indexOf("://");
        if (schemeIdx > 0)
        {
            string pkg = identifier[0 .. schemeIdx];
            string rest = identifier[schemeIdx + 3 .. $];
            if (rest.length > 8 && rest[0 .. 8] == "@prefab:")
                rest = rest[8 .. $];
            localId = rest;
            if (pkg != "content" && pkg != "game")
            {
                if (auto p = pkg in providersByPackage)
                {
                    if ((*p).prefabExists(localId))
                    {
                        winningPkg = pkg;
                        return *p;
                    }
                }
                return null;
            }
        }
        else
        {
            localId = (identifier.length > 8 && identifier[0 .. 8] == "@prefab:")
                ? identifier[8 .. $] : identifier;
        }

        string canonicalPointer = "@prefab:" ~ localId;
        for (size_t i = precedence.length; i > 0; --i)
        {
            string pkg = precedence[i - 1];
            bool isBase = (pkg == "game" || (basePackageId.length != 0 && pkg == basePackageId));
            if (!isBase && !policy.permitsOverride(pkg, canonicalPointer))
            {
                continue;
            }
            if (auto p = pkg in providersByPackage)
            {
                if ((*p).prefabExists(localId))
                {
                    winningPkg = pkg;
                    return *p;
                }
            }
        }
        return null;
    }
}

/// Multi-package ScriptDefinitionProvider resolving scripts across active packages while
/// exposing the actual supplying package for `ContentTrust` enforcement.
final class LayeredScriptDefinitionProvider : ScriptDefinitionProvider
{
    private ScriptDefinitionProvider[string] providersByPackage;
    private string[] precedence;
    private string basePackageId;
    private ContentOverridePolicy policy;

    void configure(const string[] activeOrder, ScriptDefinitionProvider[string] providers,
        string basePackageIdentifier, ContentOverridePolicy overridePolicy)
    {
        precedence = activeOrder.dup;
        providersByPackage = providers;
        basePackageId = basePackageIdentifier;
        policy = overridePolicy;
    }

    bool loadScriptDefinition(string identifier, out ScriptDefinition definition, out string error)
    {
        string ignoredPkg;
        return loadScriptDefinitionWithOrigin(identifier, definition, ignoredPkg, error);
    }

    bool loadScriptDefinitionWithOrigin(string identifier, out ScriptDefinition definition,
        out string supplyingPackage, out string error)
    {
        import std.string : indexOf;
        string localId = identifier;
        ptrdiff_t schemeIdx = identifier.indexOf("://");
        if (schemeIdx > 0)
        {
            string pkg = identifier[0 .. schemeIdx];
            string rest = identifier[schemeIdx + 3 .. $];
            if (rest.length > 8 && rest[0 .. 8] == "@script:")
                rest = rest[8 .. $];
            localId = rest;
            if (pkg != "content" && pkg != "game")
            {
                if (auto p = pkg in providersByPackage)
                {
                    if ((*p).loadScriptDefinition(localId, definition, error))
                    {
                        supplyingPackage = pkg;
                        return true;
                    }
                }
                error = "Script definition '" ~ identifier ~ "' not found in package '" ~ pkg ~ "'";
                return false;
            }
        }
        else if (localId.length > 8 && localId[0 .. 8] == "@script:")
        {
            localId = localId[8 .. $];
        }

        string canonicalPointer = "@script:" ~ localId;
        for (size_t i = precedence.length; i > 0; --i)
        {
            string pkg = precedence[i - 1];
            bool isBase = (pkg == "game" || (basePackageId.length != 0 && pkg == basePackageId));
            if (!isBase && !policy.permitsOverride(pkg, canonicalPointer))
            {
                continue;
            }
            if (auto p = pkg in providersByPackage)
            {
                string loadErr;
                if ((*p).loadScriptDefinition(localId, definition, loadErr))
                {
                    supplyingPackage = pkg;
                    error = null;
                    return true;
                }
            }
        }
        error = "Script definition '" ~ identifier ~ "' not found in any active package";
        return false;
    }
}

/// Multi-package ShaderDefinitionProvider resolving shader definitions across active packages.
final class LayeredShaderDefinitionProvider : ShaderDefinitionProvider
{
    private ShaderDefinitionProvider[string] providersByPackage;
    private string[] precedence;
    private string basePackageId;
    private ContentOverridePolicy policy;

    void configure(const string[] activeOrder, ShaderDefinitionProvider[string] providers,
        string basePackageIdentifier, ContentOverridePolicy overridePolicy)
    {
        precedence = activeOrder.dup;
        providersByPackage = providers;
        basePackageId = basePackageIdentifier;
        policy = overridePolicy;
    }

    bool shaderExists(string identifier)
    {
        ShaderDefinition unused;
        string ignoredErr;
        return loadShaderDefinition(identifier, unused, ignoredErr);
    }

    bool loadShaderDefinition(string identifier, out ShaderDefinition definition, out string error)
    {
        string ignoredPkg;
        return loadShaderDefinitionWithOrigin(identifier, definition, ignoredPkg, error);
    }

    bool loadShaderDefinitionWithOrigin(string identifier, out ShaderDefinition definition,
        out string supplyingPackage, out string error)
    {
        import std.string : indexOf;
        string localId = identifier;
        ptrdiff_t schemeIdx = identifier.indexOf("://");
        if (schemeIdx > 0)
        {
            string pkg = identifier[0 .. schemeIdx];
            string rest = identifier[schemeIdx + 3 .. $];
            if (rest.length > 8 && rest[0 .. 8] == "@shader:")
                rest = rest[8 .. $];
            localId = rest;
            if (pkg != "content" && pkg != "game")
            {
                if (auto p = pkg in providersByPackage)
                {
                    if ((*p).loadShaderDefinition(localId, definition, error))
                    {
                        supplyingPackage = pkg;
                        return true;
                    }
                }
                error = "Shader definition '" ~ identifier ~ "' not found in package '" ~ pkg ~ "'";
                return false;
            }
        }
        else if (localId.length > 8 && localId[0 .. 8] == "@shader:")
        {
            localId = localId[8 .. $];
        }

        string canonicalPointer = "@shader:" ~ localId;
        for (size_t i = precedence.length; i > 0; --i)
        {
            string pkg = precedence[i - 1];
            bool isBase = (pkg == "game" || (basePackageId.length != 0 && pkg == basePackageId));
            if (!isBase && !policy.permitsOverride(pkg, canonicalPointer))
            {
                continue;
            }
            if (auto p = pkg in providersByPackage)
            {
                string loadErr;
                if ((*p).loadShaderDefinition(localId, definition, loadErr))
                {
                    supplyingPackage = pkg;
                    error = null;
                    return true;
                }
            }
        }
        error = "Shader definition '" ~ identifier ~ "' not found in any active package";
        return false;
    }
}

/// Core content package coordinator owned by one `EngineContext`.
/// Separates discovery, integrity/authorization verification, dependency resolution,
/// activation, resource override precedence, and preference persistence.
final class ContentPackageManager
{
    private EngineContext engine;
    private ContentPackageRecord[string] discoveredMap;
    private string[] discoveredOrder;
    private string[] activeOrder;
    private ResourceProvider[string] activeProviders;
    private ContentPackageBackend activeBackend;
    private ubyte[32][] publisherKeys;
    private bool devTrustEnabled = false;
    private PackageEntitlementValidator entitlementValidator;
    private PackageActivationPreferences prefs;
    private LayeredPrefabProvider layeredPrefabs;
    private LayeredScriptDefinitionProvider layeredScripts;
    private LayeredShaderDefinitionProvider layeredShaders;
    private bool lifecycleEventRegistered;
    private bool destroyed;

    package this(EngineContext owner)
    {
        engine = owner;
        layeredPrefabs = new LayeredPrefabProvider();
        layeredScripts = new LayeredScriptDefinitionProvider();
        layeredShaders = new LayeredShaderDefinitionProvider();
        lifecycleEventRegistered = engine !is null;
    }

    /// Registers an Ed25519 publisher public key used to verify official expansions and signed mods.
    void addPublisherPublicKey(ubyte[32] publicKey)
    {
        publisherKeys ~= publicKey;
    }

    /// Explicitly enables or disables development trust for packages discovered from
    /// development cooking outputs. Never applies to production packages (`!isDevelopment`).
    void setDevelopmentTrustEnabled(bool enabled)
    {
        devTrustEnabled = enabled;
    }

    bool developmentTrustEnabled() const
    {
        return devTrustEnabled;
    }

    void setEntitlementValidator(PackageEntitlementValidator validator)
    {
        entitlementValidator = validator;
    }

    void setPreferences(PackageActivationPreferences preferences)
    {
        prefs = preferences;
    }

    const(PackageActivationPreferences) preferences() const
    {
        return prefs;
    }

    /// Registers user-preference setting policies for package activation persistence.
    static void registerPreferenceSettings(ConfigurationManager configuration)
    {
        if (configuration is null) return;
        foreach (key; [
            "package.enabled_expansions",
            "package.disabled_expansions",
            "package.enabled_mods",
            "package.disabled_mods",
            "package.activation_order",
        ])
        {
            ConfigurationSettingPolicy pol;
            pol.identifier = key;
            pol.displayName = key;
            pol.description = "User preference list for content package activation";
            pol.valueKind = PropertyValueKind.string;
            pol.hasDefault = true;
            pol.defaultValue = makeStringProp("");
            pol.overridableScopes = [
                ConfigurationScope.userPreferences,
                ConfigurationScope.deployment,
                ConfigurationScope.runtimeState,
            ];
            configuration.registerEngineDefault(pol);
        }
    }

    /// Persists the current activation preferences into the engine's `userPreferences`
    /// configuration layer (which hosts store in the writable user preferences database).
    ManifestStatus savePreferencesToConfiguration()
    {
        if (engine is null || engine.isDestroyed())
        {
            return ManifestStatus.invalidMetadata;
        }
        ConfigurationLayer layer;
        layer.scopeLevel = ConfigurationScope.userPreferences;
        layer.sourceIdentifier = "package-preferences";
        layer.entries = [
            ConfigurationEntry("package.enabled_expansions",
                makeStringProp(prefs.enabledExpansions.join(","))),
            ConfigurationEntry("package.disabled_expansions",
                makeStringProp(prefs.disabledExpansions.join(","))),
            ConfigurationEntry("package.enabled_mods",
                makeStringProp(prefs.enabledMods.join(","))),
            ConfigurationEntry("package.disabled_mods",
                makeStringProp(prefs.disabledMods.join(","))),
            ConfigurationEntry("package.activation_order",
                makeStringProp(prefs.activationOrder.join(","))),
        ];
        return engine.configuration().applyLayer(layer, engine.modules().actualExecutionEnvironment());
    }

    /// Restores activation preferences from the engine's resolved configuration settings.
    void loadPreferencesFromConfiguration()
    {
        if (engine is null || engine.isDestroyed()) return;
        static string[] parseCsv(string raw)
        {
            string[] items;
            foreach (part; raw.split(","))
            {
                if (part.length != 0) items ~= part;
            }
            return items;
        }
        PropertyValue val;
        if (engine.configuration().get("package.enabled_expansions", val) &&
            val.kind == PropertyValueKind.string)
            prefs.enabledExpansions = parseCsv(val.stringValue);
        if (engine.configuration().get("package.disabled_expansions", val) &&
            val.kind == PropertyValueKind.string)
            prefs.disabledExpansions = parseCsv(val.stringValue);
        if (engine.configuration().get("package.enabled_mods", val) &&
            val.kind == PropertyValueKind.string)
            prefs.enabledMods = parseCsv(val.stringValue);
        if (engine.configuration().get("package.disabled_mods", val) &&
            val.kind == PropertyValueKind.string)
            prefs.disabledMods = parseCsv(val.stringValue);
        if (engine.configuration().get("package.activation_order", val) &&
            val.kind == PropertyValueKind.string)
            prefs.activationOrder = parseCsv(val.stringValue);
    }

    /// Directly registers an already-constructed package record (useful for isolated tests
    /// and in-memory backends).
    bool registerDiscoveredPackage(ContentPackageRecord record)
    {
        if (record.manifest.identifier.length == 0)
        {
            return false;
        }
        string id = record.manifest.identifier;
        if ((id in discoveredMap) is null)
        {
            discoveredOrder ~= id;
        }
        discoveredMap[id] = record;
        emitEvent(PackageLifecycleEventKind.discovered, record.manifest.packageKind,
            record.state, false, id);
        return true;
    }

    /// Inspects one package directory without executing any scripts, shaders, or native modules.
    bool discoverPackage(string packageDir, ContentPackageKind expectedKind,
        ContentPackageBackend backend, bool isDevelopment, out ContentPackageRecord record)
    {
        record = ContentPackageRecord.init;
        record.locationPath = packageDir;
        record.isDevelopment = isDevelopment;
        if (backend is null || packageDir.length == 0 || !exists(packageDir) || !isDir(packageDir))
        {
            record.state = ContentPackageState.invalid;
            record.diagnostics ~= "Package directory does not exist: " ~ packageDir;
            return false;
        }

        string dbPath;
        string dbName;
        if (!backend.locateDatabase(packageDir, dbPath, dbName))
        {
            record.state = ContentPackageState.invalid;
            record.diagnostics ~= "No Wardrobe content database found in '" ~ packageDir ~ "'";
            return false;
        }
        record.locationPath = dbPath;
        record.databaseName = dbName;

        GameManifest manifest;
        bool hasIntegrity;
        SignedContentManifest integrity;
        string inspectErr;
        // Opening a package is expensive, so inspection and verification share one provider.
        ResourceProvider reader;
        const opened = backend.openPackageProvider(dbPath, reader, inspectErr) && reader !is null;
        scope (exit) if (reader !is null) backend.closePackageProvider(reader);
        if (!opened || !backend.inspectPackage(reader, manifest, hasIntegrity, integrity, inspectErr))
        {
            record.state = ContentPackageState.invalid;
            record.diagnostics ~= "Failed to inspect package at '" ~ dbPath ~ "': " ~ inspectErr;
            return false;
        }

        // Default package kind to expectedKind if a legacy manifest omitted packageKind.
        if (expectedKind != ContentPackageKind.game && manifest.packageKind == ContentPackageKind.game)
        {
            manifest.packageKind = expectedKind;
        }

        record.manifest = manifest;
        record.hasSignedManifest = hasIntegrity;
        record.providerIdentifier = manifest.packageKind == ContentPackageKind.game
            ? "game" : manifest.identifier;

        ManifestStatus mStatus = validateGameManifest(manifest);
        if (mStatus != ManifestStatus.success)
        {
            record.state = mStatus == ManifestStatus.incompatibleEngineVersion
                ? ContentPackageState.incompatible : ContentPackageState.invalid;
            record.diagnostics ~= "Invalid package manifest: " ~ mStatus.to!string;
        }
        else
        {
            record.state = ContentPackageState.available;
        }

        // Verify cryptographic integrity & digests against actual content (never trust a read-only open!).
        verifyPackageIntegrity(record, hasIntegrity, integrity, backend, reader);

        // Optional entitlement validation for expansions (separate from authenticity).
        if (manifest.packageKind == ContentPackageKind.expansion && entitlementValidator !is null)
        {
            string entReason;
            if (!entitlementValidator.validateEntitlement(manifest, entReason))
            {
                record.entitled = false;
                record.state = ContentPackageState.unauthorized;
                record.diagnostics ~= entReason.length != 0
                    ? entReason : "Expansion entitlement validation failed";
            }
        }

        // Apply user enabled/disabled preferences.
        if (manifest.packageKind == ContentPackageKind.expansion)
        {
            if (prefs.disabledExpansions.canFind(manifest.identifier))
            {
                record.enabled = false;
            }
            else if (prefs.enabledExpansions.canFind(manifest.identifier))
            {
                record.enabled = true;
            }
            else
            {
                record.enabled = manifest.autoActivate;
            }
        }
        else if (manifest.packageKind == ContentPackageKind.mod)
        {
            if (prefs.disabledMods.canFind(manifest.identifier))
            {
                record.enabled = false;
            }
            else if (prefs.enabledMods.canFind(manifest.identifier))
            {
                record.enabled = true;
            }
            else
            {
                // Mods stay discovered/available unless explicitly enabled or requested.
                record.enabled = false;
            }
        }

        registerDiscoveredPackage(record);
        return true;
    }

    /// Scans a directory containing package subdirectories (e.g. `content/expansion/` or `mod/`),
    /// handling malformed packages and unrelated files without preventing discovery of valid packages.
    size_t discoverDirectory(string rootDir, ContentPackageKind kind,
        ContentPackageBackend backend, bool isDevelopment = false)
    {
        if (backend is null || rootDir.length == 0 || !exists(rootDir) || !isDir(rootDir))
        {
            return 0;
        }
        size_t discoveredCount = 0;

        // For `content/game/`, the directory itself may directly hold `<gameDbName>/` or `.catalog.drw`.
        if (kind == ContentPackageKind.game)
        {
            ContentPackageRecord directRec;
            if (discoverPackage(rootDir, kind, backend, isDevelopment, directRec))
            {
                return 1;
            }
        }

        string[] subdirs;
        try
        {
            foreach (entry; dirEntries(rootDir, SpanMode.shallow))
            {
                if (entry.isDir)
                {
                    string name = baseName(entry.name);
                    if (name.length > 0 && name[0] != '.')
                    {
                        subdirs ~= entry.name;
                    }
                }
            }
        }
        catch (Exception)
        {
            return 0;
        }
        subdirs.sort();

        foreach (subdir; subdirs)
        {
            ContentPackageRecord rec;
            if (discoverPackage(subdir, kind, backend, isDevelopment, rec))
            {
                ++discoveredCount;
            }
        }
        return discoveredCount;
    }

    /// Scans the standard Blue Lava content layout (`content/game/`, `content/expansion/`, `mod/`,
    /// plus any extra user mod directories). Works identically for development `build/` outputs
    /// and production bundled distributions.
    size_t discoverBundledLayout(string contentRoot, string modRoot,
        ContentPackageBackend backend, bool isDevelopment = false,
        const string[] extraModDirs = null)
    {
        size_t total = 0;
        if (contentRoot.length != 0)
        {
            total += discoverDirectory(buildPath(contentRoot, "game"),
                ContentPackageKind.game, backend, isDevelopment);
            total += discoverDirectory(buildPath(contentRoot, "expansion"),
                ContentPackageKind.expansion, backend, isDevelopment);
        }
        if (modRoot.length != 0)
        {
            total += discoverDirectory(modRoot, ContentPackageKind.mod, backend, isDevelopment);
        }
        foreach (extra; extraModDirs)
        {
            total += discoverDirectory(extra, ContentPackageKind.mod, backend, isDevelopment);
        }
        return total;
    }

    /// Resolves a candidate package set without mutating runtime state.
    PackageResolutionResult resolveRequested(const string[] requestedIds = null) const
    {
        ContentPackageRecord[] all = discoveredPackages();
        return resolveContentPackages(all, requestedIds, prefs.activationOrder);
    }

    /// Validates, resolves, authorizes, and activates the requested package set.
    /// Never partially activates an invalid or conflicting set.
    bool activatePackages(const string[] requestedIds, ContentPackageBackend backend,
        out PackageResolutionResult result)
    {
        activeBackend = backend;
        result = resolveRequested(requestedIds);
        if (!result.ok)
        {
            foreach (ref rec; result.records)
            {
                if (auto existing = rec.manifest.identifier in discoveredMap)
                {
                    existing.state = rec.state;
                    existing.diagnostics = rec.diagnostics;
                    existing.missingDependencies = rec.missingDependencies;
                    existing.conflicts = rec.conflicts;
                }
                if (rec.state != ContentPackageState.available &&
                    rec.state != ContentPackageState.activated)
                {
                    emitEvent(PackageLifecycleEventKind.activationFailed,
                        rec.manifest.packageKind, rec.state, false, rec.manifest.identifier);
                }
            }
            return false;
        }

        // Open all required providers before mutating EngineContext registries so any
        // I/O failure rolls back cleanly without partial activation.
        ResourceProvider[string] stagedProviders;
        scope (failure)
        {
            foreach (pkgId, prov; stagedProviders)
            {
                if (backend !is null && prov !is null)
                {
                    backend.closePackageProvider(prov);
                }
            }
        }

        foreach (pkgId; result.activationOrder)
        {
            if ((pkgId in activeProviders) !is null)
            {
                stagedProviders[pkgId] = activeProviders[pkgId];
                continue;
            }
            auto rec = discoveredMap[pkgId];
            if (backend is null)
            {
                result.ok = false;
                result.errors ~= "No ContentPackageBackend available to open package '" ~ pkgId ~ "'";
                return false;
            }
            ResourceProvider opened;
            string openErr;
            if (!backend.openPackageProvider(rec.locationPath, opened, openErr) || opened is null)
            {
                result.ok = false;
                result.errors ~= "Failed to open package '" ~ pkgId ~ "': " ~ openErr;
                foreach (openedId, prov; stagedProviders)
                {
                    if ((openedId in activeProviders) is null)
                    {
                        backend.closePackageProvider(prov);
                    }
                }
                return false;
            }
            stagedProviders[pkgId] = opened;
        }

        // Commit activation into EngineContext registries in deterministic activation order.
        string baseGameId;
        ContentOverridePolicy baseOverridePolicy;
        string[] registryPrecedence;
        PersistedContentDependency[] contentDeps;
        PrefabProvider[string] prefabProvs;
        ScriptDefinitionProvider[string] scriptProvs;
        ShaderDefinitionProvider[string] shaderProvs;

        foreach (idx, pkgId; result.activationOrder)
        {
            auto rec = discoveredMap[pkgId];
            ResourceProvider prov = stagedProviders[pkgId];
            string regId = rec.manifest.packageKind == ContentPackageKind.game ? "game" : pkgId;

            if (rec.manifest.packageKind == ContentPackageKind.game)
            {
                baseGameId = pkgId;
                baseOverridePolicy = rec.manifest.overridePolicy;
                engine.resources().setBasePackageAlias(pkgId);
            }

            if (engine.resources().get(regId) is null)
            {
                engine.resources().add(regId, prov);
            }
            else if (engine.resources().get(regId) !is prov)
            {
                engine.resources().replace(regId, prov, false);
            }
            engine.resources().setPackageVersion(regId, formatModuleVersion(rec.manifest.gameVersion));
            registryPrecedence ~= regId;

            // Record exact ContentOrigin for execution trust enforcement.
            NativeModuleSource originSource = NativeModuleSource.installedGame;
            final switch (rec.manifest.packageKind)
            {
                case ContentPackageKind.game:
                    originSource = NativeModuleSource.installedGame;
                    break;
                case ContentPackageKind.expansion:
                    originSource = NativeModuleSource.officialExpansion;
                    break;
                case ContentPackageKind.mod:
                    originSource = NativeModuleSource.communityModification;
                    break;
            }
            bool effectiveVerified = rec.integrityVerified ||
                (rec.isDevelopment && devTrustEnabled && rec.manifest.packageKind != ContentPackageKind.mod);
            engine.contentTrust().recordProviderOrigin(regId,
                ContentOrigin(originSource, pkgId, effectiveVerified));
            if (rec.manifest.packageKind == ContentPackageKind.game)
            {
                engine.contentTrust().recordProviderOrigin(pkgId,
                    ContentOrigin(originSource, pkgId, effectiveVerified));
            }

            // Collect layered definition providers for multi-package prefab/script/shader overrides.
            if (auto pf = cast(PrefabProvider) prov)
                prefabProvs[regId] = pf;
            if (auto sp = cast(ScriptDefinitionProvider) prov)
                scriptProvs[regId] = sp;
            if (auto shp = cast(ShaderDefinitionProvider) prov)
                shaderProvs[regId] = shp;

            // Apply authorized configuration contributions (strict scope enforcement!).
            if (rec.manifest.packageKind != ContentPackageKind.game && backend !is null)
            {
                ConfigurationLayer[] pkgLayers;
                string cfgErr;
                if (backend.readPackageConfigurations(prov, pkgLayers, cfgErr))
                {
                    ConfigurationScope permittedScope =
                        rec.manifest.packageKind == ContentPackageKind.expansion
                            ? ConfigurationScope.officialContent
                            : ConfigurationScope.modification;
                    foreach (layer; pkgLayers)
                    {
                        if (layer.scopeLevel != permittedScope)
                        {
                            result.warnings ~= "Rejected unauthorized configuration layer '" ~
                                layer.sourceIdentifier ~ "' from package '" ~ pkgId ~
                                "' (scope " ~ layer.scopeLevel.to!string ~ " not permitted)";
                            continue;
                        }
                        ManifestStatus applySt = engine.configuration().applyLayer(
                            layer, engine.modules().actualExecutionEnvironment());
                        if (applySt != ManifestStatus.success)
                        {
                            result.warnings ~= "Configuration layer '" ~ layer.sourceIdentifier ~
                                "' from package '" ~ pkgId ~ "' was rejected: " ~ applySt.to!string ~
                                ": " ~ engine.configuration().rejectionReason();
                        }
                    }
                }
            }

            activeProviders[pkgId] = prov;
            rec.state = ContentPackageState.activated;
            rec.activationOrder = cast(uint) idx;
            rec.providerIdentifier = regId;
            discoveredMap[pkgId] = rec;

            string depKind = "game";
            final switch (rec.manifest.packageKind)
            {
                case ContentPackageKind.game: depKind = "game"; break;
                case ContentPackageKind.expansion: depKind = "expansion"; break;
                case ContentPackageKind.mod: depKind = "mod"; break;
            }
            contentDeps ~= PersistedContentDependency(
                pkgId, depKind, rec.manifest.gameVersion, true);

            emitEvent(PackageLifecycleEventKind.activated, rec.manifest.packageKind,
                rec.state, false, pkgId);
        }

        activeOrder = result.activationOrder.dup;
        engine.resources().setPackagePrecedence(registryPrecedence, baseOverridePolicy);
        layeredPrefabs.configure(registryPrecedence, prefabProvs, baseGameId, baseOverridePolicy);
        layeredScripts.configure(registryPrecedence, scriptProvs, baseGameId, baseOverridePolicy);
        layeredShaders.configure(registryPrecedence, shaderProvs, baseGameId, baseOverridePolicy);

        // Update persistence manager with active content package dependencies and activation order.
        engine.persistence().setInstalledContentDependencies(contentDeps);
        engine.persistence().setInstalledPackageActivationOrder(activeOrder);

        return true;
    }

    /// Requests activation of a single discovered package at runtime. Reports `requiresRestart`
    /// when the package declares startup domains, required modules, or gameplay scripts that
    /// cannot be safely hot-activated mid-session.
    bool requestActivate(string packageId, ContentPackageBackend backend,
        out string error, out bool requiresRestart)
    {
        requiresRestart = false;
        auto recPtr = packageId in discoveredMap;
        if (recPtr is null)
        {
            error = "Package '" ~ packageId ~ "' is not discovered";
            return false;
        }
        if (activeOrder.canFind(packageId))
        {
            error = null;
            return true;
        }

        // Update preferences so activation persists across restarts.
        if (recPtr.manifest.packageKind == ContentPackageKind.expansion)
        {
            if (!prefs.enabledExpansions.canFind(packageId))
                prefs.enabledExpansions ~= packageId;
            prefs.disabledExpansions = removeString(prefs.disabledExpansions, packageId);
        }
        else if (recPtr.manifest.packageKind == ContentPackageKind.mod)
        {
            if (!prefs.enabledMods.canFind(packageId))
                prefs.enabledMods ~= packageId;
            prefs.disabledMods = removeString(prefs.disabledMods, packageId);
        }

        // Check whether runtime hot-activation is safe or requires a restart.
        if (recPtr.manifest.startupDomains.length != 0 ||
            recPtr.manifest.requiredModules.length != 0 ||
            recPtr.manifest.scripts.length != 0)
        {
            requiresRestart = true;
            recPtr.requiresRestart = true;
            emitEvent(PackageLifecycleEventKind.restartRequired, recPtr.manifest.packageKind,
                recPtr.state, true, packageId);
            error = null;
            return true;
        }

        string[] nextRequested = activeOrder.dup ~ packageId;
        PackageResolutionResult res;
        if (!activatePackages(nextRequested, backend !is null ? backend : activeBackend, res))
        {
            error = res.errors.length != 0 ? res.errors.join("; ") : "Package activation failed";
            return false;
        }
        error = null;
        return true;
    }

    /// Requests deactivation of an active expansion or mod. Base game cannot be deactivated.
    /// Reports `requiresRestart` when deactivation affects modules/domains/scripts.
    bool requestDeactivate(string packageId, out string error, out bool requiresRestart)
    {
        requiresRestart = false;
        auto recPtr = packageId in discoveredMap;
        if (recPtr is null)
        {
            error = "Package '" ~ packageId ~ "' is not discovered";
            return false;
        }
        if (recPtr.manifest.packageKind == ContentPackageKind.game)
        {
            error = "Cannot deactivate the base game package '" ~ packageId ~ "'";
            return false;
        }

        if (recPtr.manifest.packageKind == ContentPackageKind.expansion)
        {
            prefs.enabledExpansions = removeString(prefs.enabledExpansions, packageId);
            if (!prefs.disabledExpansions.canFind(packageId))
                prefs.disabledExpansions ~= packageId;
        }
        else if (recPtr.manifest.packageKind == ContentPackageKind.mod)
        {
            prefs.enabledMods = removeString(prefs.enabledMods, packageId);
            if (!prefs.disabledMods.canFind(packageId))
                prefs.disabledMods ~= packageId;
        }

        if (!activeOrder.canFind(packageId))
        {
            error = null;
            return true;
        }

        // Check if another active package depends on this one.
        foreach (otherId; activeOrder)
        {
            if (otherId == packageId) continue;
            auto other = discoveredMap[otherId];
            foreach (dep; other.manifest.packageDependencies)
            {
                if (dep.required && dep.identifier == packageId)
                {
                    error = "Cannot deactivate '" ~ packageId ~ "' while active package '" ~
                        otherId ~ "' depends on it";
                    return false;
                }
            }
        }

        if (recPtr.manifest.startupDomains.length != 0 ||
            recPtr.manifest.requiredModules.length != 0 ||
            recPtr.manifest.scripts.length != 0)
        {
            requiresRestart = true;
            recPtr.requiresRestart = true;
            emitEvent(PackageLifecycleEventKind.restartRequired, recPtr.manifest.packageKind,
                recPtr.state, true, packageId);
            error = null;
            return true;
        }

        // Safe runtime deactivation: remove provider, refresh precedence, and invalidate cache.
        string regId = recPtr.providerIdentifier;
        engine.resources().remove(regId, false);
        if (auto provPtr = packageId in activeProviders)
        {
            if (activeBackend !is null)
            {
                activeBackend.closePackageProvider(*provPtr);
            }
            activeProviders.remove(packageId);
        }
        activeOrder = removeString(activeOrder, packageId);
        recPtr.state = ContentPackageState.available;

        // Re-apply precedence stack for remaining active packages.
        string[] remainingPrecedence;
        PersistedContentDependency[] contentDeps;
        ContentOverridePolicy basePolicy;
        string baseGameId;
        PrefabProvider[string] prefabProvs;
        ScriptDefinitionProvider[string] scriptProvs;
        ShaderDefinitionProvider[string] shaderProvs;

        foreach (id; activeOrder)
        {
            auto r = discoveredMap[id];
            string rReg = r.manifest.packageKind == ContentPackageKind.game ? "game" : id;
            remainingPrecedence ~= rReg;
            if (r.manifest.packageKind == ContentPackageKind.game)
            {
                baseGameId = id;
                basePolicy = r.manifest.overridePolicy;
            }
            if (auto p = id in activeProviders)
            {
                if (auto pf = cast(PrefabProvider) *p) prefabProvs[rReg] = pf;
                if (auto sp = cast(ScriptDefinitionProvider) *p) scriptProvs[rReg] = sp;
                if (auto shp = cast(ShaderDefinitionProvider) *p) shaderProvs[rReg] = shp;
            }
            string dKind = r.manifest.packageKind == ContentPackageKind.game ? "game"
                : (r.manifest.packageKind == ContentPackageKind.expansion ? "expansion" : "mod");
            contentDeps ~= PersistedContentDependency(id, dKind, r.manifest.gameVersion, true);
        }
        engine.resources().setPackagePrecedence(remainingPrecedence, basePolicy);
        layeredPrefabs.configure(remainingPrecedence, prefabProvs, baseGameId, basePolicy);
        layeredScripts.configure(remainingPrecedence, scriptProvs, baseGameId, basePolicy);
        layeredShaders.configure(remainingPrecedence, shaderProvs, baseGameId, basePolicy);
        engine.persistence().setInstalledContentDependencies(contentDeps);
        engine.persistence().setInstalledPackageActivationOrder(activeOrder);

        emitEvent(PackageLifecycleEventKind.deactivated, recPtr.manifest.packageKind,
            recPtr.state, false, packageId);
        error = null;
        return true;
    }

    /// Updates preferred package activation order and validates it against dependencies.
    bool setActivationOrder(const string[] order, out string error)
    {
        prefs.activationOrder = order.dup;
        if (activeOrder.length > 0)
        {
            PackageResolutionResult res = resolveContentPackages(
                discoveredPackages(), activeOrder, prefs.activationOrder);
            if (!res.ok)
            {
                error = res.errors.join("; ");
                return false;
            }
            activeOrder = res.activationOrder.dup;
            string[] regPrec;
            ContentOverridePolicy basePolicy;
            string baseGameId;
            PrefabProvider[string] prefabProvs;
            ScriptDefinitionProvider[string] scriptProvs;
            ShaderDefinitionProvider[string] shaderProvs;
            foreach (id; activeOrder)
            {
                auto r = discoveredMap[id];
                string rReg = r.manifest.packageKind == ContentPackageKind.game ? "game" : id;
                regPrec ~= rReg;
                if (r.manifest.packageKind == ContentPackageKind.game)
                {
                    baseGameId = id;
                    basePolicy = r.manifest.overridePolicy;
                }
                if (auto p = id in activeProviders)
                {
                    if (auto pf = cast(PrefabProvider) *p) prefabProvs[rReg] = pf;
                    if (auto sp = cast(ScriptDefinitionProvider) *p) scriptProvs[rReg] = sp;
                    if (auto shp = cast(ShaderDefinitionProvider) *p) shaderProvs[rReg] = shp;
                }
            }
            engine.resources().setPackagePrecedence(regPrec, basePolicy);
            layeredPrefabs.configure(regPrec, prefabProvs, baseGameId, basePolicy);
            layeredScripts.configure(regPrec, scriptProvs, baseGameId, basePolicy);
            layeredShaders.configure(regPrec, shaderProvs, baseGameId, basePolicy);
            engine.persistence().setInstalledPackageActivationOrder(activeOrder);
        }
        error = null;
        return true;
    }

    /// Controlled development reload: swaps an active package's read-only ResourceProvider
    /// with a freshly reopened provider and invalidates affected ResourceCache entries.
    bool reloadPackageProvider(string packageId, ResourceProvider nextProvider,
        const string[] changedPointers, out string error, out bool requiresRestart)
    {
        requiresRestart = false;
        auto recPtr = packageId in discoveredMap;
        if (recPtr is null || nextProvider is null)
        {
            error = "Cannot reload unknown or null package provider '" ~ packageId ~ "'";
            return false;
        }
        string regId = recPtr.providerIdentifier.length != 0 ? recPtr.providerIdentifier : packageId;
        engine.resources().replace(regId, nextProvider, true);
        activeProviders[packageId] = nextProvider;

        // Refresh layered definition providers so they reference the newly reopened provider
        // rather than the destroyed previous handle.
        string[] regPrec;
        ContentOverridePolicy basePolicy;
        string baseGameId;
        PrefabProvider[string] prefabProvs;
        ScriptDefinitionProvider[string] scriptProvs;
        ShaderDefinitionProvider[string] shaderProvs;
        foreach (id; activeOrder)
        {
            auto r = discoveredMap[id];
            string rReg = r.manifest.packageKind == ContentPackageKind.game ? "game" : id;
            regPrec ~= rReg;
            if (r.manifest.packageKind == ContentPackageKind.game)
            {
                baseGameId = id;
                basePolicy = r.manifest.overridePolicy;
            }
            if (auto p = id in activeProviders)
            {
                if (auto pf = cast(PrefabProvider) *p)
                    prefabProvs[rReg] = pf;
                if (auto sp = cast(ScriptDefinitionProvider) *p)
                    scriptProvs[rReg] = sp;
                if (auto shp = cast(ShaderDefinitionProvider) *p)
                    shaderProvs[rReg] = shp;
            }
        }
        layeredPrefabs.configure(regPrec, prefabProvs, baseGameId, basePolicy);
        layeredScripts.configure(regPrec, scriptProvs, baseGameId, basePolicy);
        layeredShaders.configure(regPrec, shaderProvs, baseGameId, basePolicy);

        // Invalidate affected entries in ResourceCache under all addressing aliases.
        if (engine !is null && engine.resourceCache() !is null)
        {
            foreach (ptr; changedPointers)
            {
                engine.resourceCache().invalidate(ptr);
                engine.resourceCache().invalidate(regId ~ "://" ~ ptr);
                engine.resourceCache().invalidate(packageId ~ "://" ~ ptr);
                engine.resourceCache().invalidate("content://" ~ ptr);
                engine.resourceCache().invalidate("game://" ~ ptr);
                if (ptr.length > 8 && (ptr[0 .. 8] == "@prefab:" || ptr[0 .. 8] == "@shader:"))
                {
                    string shortId = ptr[8 .. $];
                    engine.resourceCache().invalidate(shortId);
                    engine.resourceCache().invalidate(regId ~ "://" ~ shortId);
                    engine.resourceCache().invalidate(packageId ~ "://" ~ shortId);
                    engine.resourceCache().invalidate("content://" ~ shortId);
                    engine.resourceCache().invalidate("game://" ~ shortId);
                }
                // Manifest, native module, or domain changes require a controlled restart.
                if ((ptr.length >= 9 && ptr[0 .. 9] == "@manifest") ||
                    (ptr.length >= 7 && ptr[0 .. 7] == "@module") ||
                    (ptr.length >= 7 && ptr[0 .. 7] == "@domain"))
                {
                    requiresRestart = true;
                }
            }
            engine.resourceCache().collect();
        }

        emitEvent(requiresRestart ? PackageLifecycleEventKind.restartRequired
            : PackageLifecycleEventKind.reloaded, recPtr.manifest.packageKind,
            recPtr.state, requiresRestart, packageId);
        error = null;
        return true;
    }

    LayeredPrefabProvider prefabProvider() { return layeredPrefabs; }
    LayeredScriptDefinitionProvider scriptDefinitionProvider() { return layeredScripts; }
    LayeredShaderDefinitionProvider shaderDefinitionProvider() { return layeredShaders; }

    ContentPackageRecord[] discoveredPackages() const
    {
        ContentPackageRecord[] list;
        list.reserve(discoveredOrder.length);
        foreach (id; discoveredOrder)
        {
            if (auto found = id in discoveredMap)
            {
                list ~= clonePackageRecord(*found);
            }
        }
        return list;
    }

    string[] activePackageOrder() const
    {
        return activeOrder.dup;
    }

    ContentPackageRecord[] activePackages() const
    {
        ContentPackageRecord[] list;
        foreach (id; activeOrder)
        {
            if (auto found = id in discoveredMap)
            {
                list ~= clonePackageRecord(*found);
            }
        }
        return list;
    }

    bool lookupPackage(string identifier, out ContentPackageRecord record) const
    {
        if (auto found = identifier in discoveredMap)
        {
            record = clonePackageRecord(*found);
            return true;
        }
        return false;
    }

    bool isPackageActive(string identifier) const
    {
        return activeOrder.canFind(identifier);
    }

    ResourceProvider activeProvider(string packageId)
    {
        auto found = packageId in activeProviders;
        return found is null ? null : *found;
    }

    /// Closes active package databases while leaving those packages marked active.
    /// Windows cannot rename a cooked database directory while a provider still holds its files.
    bool releaseActiveProvidersForReplacement(out string error)
    {
        if (destroyed)
        {
            error = "Content package manager is destroyed";
            return false;
        }
        foreach (packageId; activeOrder)
        {
            auto recPtr = packageId in discoveredMap;
            if (recPtr is null)
            {
                continue;
            }
            string regId = recPtr.providerIdentifier.length != 0
                ? recPtr.providerIdentifier
                : (recPtr.manifest.packageKind == ContentPackageKind.game ? "game" : packageId);
            if (engine !is null)
            {
                engine.resources().remove(regId, false);
            }
            if (auto provPtr = packageId in activeProviders)
            {
                if (activeBackend !is null)
                {
                    activeBackend.closePackageProvider(*provPtr);
                }
                else
                {
                    (*provPtr).destroy();
                }
                activeProviders.remove(packageId);
            }
        }
        refreshLayeredProviders();
        error = null;
        return true;
    }

    /// Reopens active packages whose providers were released for a cooked database replacement.
    bool restoreReleasedProviders(ContentPackageBackend backend, out string error)
    {
        if (backend is null)
        {
            backend = activeBackend;
        }
        if (backend is null)
        {
            error = "No ContentPackageBackend available to reopen active packages";
            return false;
        }
        activeBackend = backend;
        foreach (packageId; activeOrder)
        {
            if ((packageId in activeProviders) !is null)
            {
                continue;
            }
            auto recPtr = packageId in discoveredMap;
            if (recPtr is null)
            {
                error = "Cannot reopen unknown active package '" ~ packageId ~ "'";
                return false;
            }
            ResourceProvider opened;
            string openErr;
            if (!backend.openPackageProvider(recPtr.locationPath, opened, openErr) || opened is null)
            {
                error = "Failed to reopen package '" ~ packageId ~ "': " ~ openErr;
                refreshLayeredProviders();
                return false;
            }
            string regId = recPtr.providerIdentifier.length != 0
                ? recPtr.providerIdentifier
                : (recPtr.manifest.packageKind == ContentPackageKind.game ? "game" : packageId);
            if (engine.resources().get(regId) is null)
            {
                if (!engine.resources().add(regId, opened))
                {
                    backend.closePackageProvider(opened);
                    error = "Failed to register reopened package '" ~ packageId ~ "'";
                    refreshLayeredProviders();
                    return false;
                }
            }
            else
            {
                engine.resources().replace(regId, opened, true);
            }
            activeProviders[packageId] = opened;
        }
        refreshLayeredProviders();
        error = null;
        return true;
    }

    private void refreshLayeredProviders()
    {
        string[] regPrec;
        ContentOverridePolicy basePolicy;
        string baseGameId;
        PrefabProvider[string] prefabProvs;
        ScriptDefinitionProvider[string] scriptProvs;
        ShaderDefinitionProvider[string] shaderProvs;
        foreach (id; activeOrder)
        {
            auto found = id in discoveredMap;
            if (found is null)
            {
                continue;
            }
            auto r = *found;
            string rReg = r.manifest.packageKind == ContentPackageKind.game ? "game" : id;
            regPrec ~= rReg;
            if (r.manifest.packageKind == ContentPackageKind.game)
            {
                baseGameId = id;
                basePolicy = r.manifest.overridePolicy;
            }
            if (auto p = id in activeProviders)
            {
                if (auto pf = cast(PrefabProvider) *p)
                {
                    prefabProvs[rReg] = pf;
                }
                if (auto sp = cast(ScriptDefinitionProvider) *p)
                {
                    scriptProvs[rReg] = sp;
                }
                if (auto shp = cast(ShaderDefinitionProvider) *p)
                {
                    shaderProvs[rReg] = shp;
                }
            }
        }
        if (engine !is null)
        {
            engine.resources().setPackagePrecedence(regPrec, basePolicy);
        }
        layeredPrefabs.configure(regPrec, prefabProvs, baseGameId, basePolicy);
        layeredScripts.configure(regPrec, scriptProvs, baseGameId, basePolicy);
        layeredShaders.configure(regPrec, shaderProvs, baseGameId, basePolicy);
    }

    void destroy()
    {
        if (destroyed) return;
        destroyed = true;
        activeProviders.clear();
        activeOrder = null;
        discoveredMap.clear();
        discoveredOrder = null;
    }

    private void verifyPackageIntegrity(ref ContentPackageRecord rec,
        bool hasIntegrity, const SignedContentManifest integrity,
        ContentPackageBackend backend, ResourceProvider reader)
    {
        if (!hasIntegrity)
        {
            rec.verificationStatus = ContentVerificationStatus.missingSignature;
            rec.integrityVerified = false;
            if (rec.manifest.packageKind == ContentPackageKind.expansion &&
                !(rec.isDevelopment && devTrustEnabled) &&
                (rec.manifest.signatureMetadata.required || publisherKeys.length > 0))
            {
                rec.state = ContentPackageState.unauthorized;
                rec.diagnostics ~= "Official expansion '" ~ rec.manifest.identifier ~
                    "' is missing required integrity manifest/signature";
            }
            return;
        }

        // Verify SHA-256 content digests even when unsigned, and verify Ed25519 signature
        // against configured publisher keys when present!
        if (integrity.signature.length > 0)
        {
            if (publisherKeys.length == 0)
            {
                rec.verificationStatus = ContentVerificationStatus.verificationUnavailable;
                rec.integrityVerified = false;
                if (rec.manifest.packageKind == ContentPackageKind.expansion &&
                    !(rec.isDevelopment && devTrustEnabled))
                {
                    rec.state = ContentPackageState.unauthorized;
                    rec.diagnostics ~= "No publisher public key configured to verify signed expansion '" ~
                        rec.manifest.identifier ~ "'";
                }
                return;
            }

            ContentVerificationResult lastRes;
            bool matched = false;
            foreach (pubKey; publisherKeys)
            {
                lastRes = verifySignedContent(integrity, pubKey[],
                    (string pointer) {
                        immutable(ubyte)[] data;
                        string readErr;
                        if (!backend.readPackageBytes(reader, pointer, data, readErr))
                            return cast(const(ubyte)[]) null;
                        return cast(const(ubyte)[]) data;
                    });
                if (lastRes.isVerified())
                {
                    matched = true;
                    break;
                }
                if (lastRes.status == ContentVerificationStatus.digestMismatch ||
                    lastRes.status == ContentVerificationStatus.missingContent)
                {
                    break;
                }
            }
            rec.verificationStatus = lastRes.status;
            rec.integrityVerified = matched;
            if (!matched)
            {
                rec.state = ContentPackageState.unauthorized;
                rec.diagnostics ~= lastRes.reason.length != 0
                    ? lastRes.reason : "Package integrity verification failed";
            }
        }
        else
        {
            // Unsigned integrity manifest: verify every listed content digest against actual bytes
            // so tampered unsigned mods/dev packages are still caught!
            import bluelava.sulfur.native : sulfur_sha256_digest, sulfur_sha256_single,
                SULFUR_STATUS_SUCCESS;
            bool digestsOk = true;
            foreach (d; integrity.digests)
            {
                immutable(ubyte)[] data;
                string readErr;
                if (!backend.readPackageBytes(reader, d.pointer, data, readErr))
                {
                    rec.verificationStatus = ContentVerificationStatus.missingContent;
                    rec.state = ContentPackageState.invalid;
                    rec.diagnostics ~= "Missing resource '" ~ d.pointer ~ "' listed in integrity manifest";
                    digestsOk = false;
                    break;
                }
                sulfur_sha256_digest computed;
                if (sulfur_sha256_single(data.ptr, data.length, &computed) != SULFUR_STATUS_SUCCESS ||
                    computed.bytes != d.sha256)
                {
                    rec.verificationStatus = ContentVerificationStatus.digestMismatch;
                    rec.state = ContentPackageState.invalid;
                    rec.diagnostics ~= "Digest mismatch for resource '" ~ d.pointer ~ "'";
                    digestsOk = false;
                    break;
                }
            }
            if (digestsOk)
            {
                rec.verificationStatus = ContentVerificationStatus.missingSignature;
                rec.integrityVerified = false;
                if (rec.manifest.packageKind == ContentPackageKind.expansion &&
                    !(rec.isDevelopment && devTrustEnabled) &&
                    (rec.manifest.signatureMetadata.required || publisherKeys.length > 0))
                {
                    rec.state = ContentPackageState.unauthorized;
                    rec.diagnostics ~= "Official expansion '" ~ rec.manifest.identifier ~
                        "' is unsigned and cannot be trusted as first-party content";
                }
            }
        }
    }

    private void emitEvent(PackageLifecycleEventKind kind, ContentPackageKind pkgKind,
        ContentPackageState state, bool restart, string pkgId)
    {
        if (!lifecycleEventRegistered || engine is null || engine.isDestroyed())
            return;
        auto payload = PackageLifecycleEvent.make(engine.id(), kind, pkgKind, state, restart, pkgId);
        engine.emitEvent(&packageLifecycleEventType, &payload);
    }

    private static string[] removeString(const string[] items, string target)
    {
        string[] result;
        foreach (item; items)
        {
            if (item != target) result ~= item;
        }
        return result;
    }
}
